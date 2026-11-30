{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Monad (forM_)
import Data.Aeson (eitherDecode, encode)
import Data.Either (isLeft)
import Data.Time.Calendar (fromGregorian)
import Data.Time.Clock (UTCTime (..))
import InnerLoop.StateMachine
import InnerLoop.Store
import InnerLoop.Types
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

main :: IO ()
main = hspec $ do
  describe "state machine" $ do
    it "starts queued" $
      initialState `shouldBe` Queued

    forM_ validTransitions $ \(from, event, to) ->
      it (show from <> " + " <> show event <> " -> " <> show to) $
        transition from event `shouldBe` Right to

    forM_ terminalStates $ \state ->
      it ("rejects events from terminal " <> show state) $
        transition state Dispatch `shouldBe` Left (TerminalState state)

    forM_ invalidTransitions $ \(from, event) ->
      it (show from <> " + " <> show event <> " is invalid") $
        transition from event `shouldBe` Left (InvalidTransition from event)

    it "round-trips every state through JSON" $
      forM_ ([minBound .. maxBound] :: [TaskState]) $ \state ->
        eitherDecode (encode state) `shouldBe` Right state

    it "rejects an unknown persisted state" $
      (eitherDecode "\"unknown\"" :: Either String TaskState) `shouldSatisfy` isLeft

  describe "types" $ do
    it "rejects unsafe task IDs" $
      mkTaskId "../escape" `shouldSatisfy` isLeft

    it "rejects dot and dot-dot IDs for tasks and attempts" $ do
      mkTaskId "." `shouldSatisfy` isLeft
      mkTaskId ".." `shouldSatisfy` isLeft
      mkAttemptId "." `shouldSatisfy` isLeft
      mkAttemptId ".." `shouldSatisfy` isLeft
      (eitherDecode "\".\"" :: Either String TaskId) `shouldSatisfy` isLeft
      (eitherDecode "\"..\"" :: Either String TaskId) `shouldSatisfy` isLeft
      (eitherDecode "\".\"" :: Either String AttemptId) `shouldSatisfy` isLeft
      (eitherDecode "\"..\"" :: Either String AttemptId) `shouldSatisfy` isLeft

    it "rejects empty client labels" $
      mkClientLabel "" `shouldSatisfy` isLeft

    it "rejects non-ASCII IDs" $ do
      mkTaskId "タスク" `shouldSatisfy` isLeft
      mkAttemptId "試行" `shouldSatisfy` isLeft

    it "rejects IDs with a leading hyphen or dot" $ do
      mkTaskId "-task" `shouldSatisfy` isLeft
      mkTaskId ".task" `shouldSatisfy` isLeft
      mkAttemptId "-attempt" `shouldSatisfy` isLeft
      mkAttemptId ".attempt" `shouldSatisfy` isLeft

  describe "store" $ do
    it "inserts and reads a task" $
      case insertTask sampleTask emptyStore of
        Left err -> expectationFailure (show err)
        Right store -> getTask sampleTaskId store `shouldBe` Right sampleTask

    it "rejects duplicate task IDs" $
      case insertTask sampleTask emptyStore of
        Left err -> expectationFailure (show err)
        Right store -> insertTask sampleTask store `shouldBe` Left (StoreTaskAlreadyExists sampleTaskId)

    it "appends logs in sequence and filters by cursor" $
      case appendTwoLogs of
        Left err -> expectationFailure (show err)
        Right (first, second, store) -> do
          logSeq first `shouldBe` 1
          logSeq second `shouldBe` 2
          logsSince sampleTaskId Nothing store `shouldBe` Right [first, second]
          logsSince sampleTaskId (Just 1) store `shouldBe` Right [second]

    it "updates the current attempt state and timestamps" $
      case updateToSucceeded of
        Left err -> expectationFailure (show err)
        Right store -> do
          let task = rightOrFail (getTask sampleTaskId store)
              attempt = currentAttempt task
          attemptState attempt `shouldBe` Succeeded
          attemptStartedAt attempt `shouldBe` Just t0
          attemptFinishedAt attempt `shouldBe` Just t2

    it "rejects a transition from a terminal state" $
      case updateToSucceeded of
        Left err -> expectationFailure (show err)
        Right store ->
          applyTaskEvent t2 sampleTaskId Dispatch store
            `shouldBe` Left (StoreTransitionError (TerminalState Succeeded))

    it "resumes a terminal task with a new queued attempt" $
      case updateToSucceeded >>= resumeTask t2 sampleTaskId sampleAttemptId2 of
        Left err -> expectationFailure (show err)
        Right store -> do
          let task = rightOrFail (getTask sampleTaskId store)
              attempt = currentAttempt task
          attemptId attempt `shouldBe` sampleAttemptId2
          attemptState attempt `shouldBe` Queued
          attemptStartedAt attempt `shouldBe` Nothing
          attemptFinishedAt attempt `shouldBe` Nothing
          case findAttempt sampleAttemptId task of
            Nothing -> expectationFailure "old attempt missing after resume"
            Just oldAttempt -> attemptState oldAttempt `shouldBe` Succeeded

    it "rejects resume from a non-terminal attempt" $
      case
        insertTask sampleTask emptyStore
          >>= applyTaskEvent t0 sampleTaskId Dispatch
          >>= resumeTask t1 sampleTaskId sampleAttemptId2
      of
        Left (StoreResumeNotTerminal Starting) -> pure ()
        other -> expectationFailure (show other)

    it "rejects metadata updates on a terminal attempt" $
      case updateToSucceeded of
        Left err -> expectationFailure (show err)
        Right store -> do
          setAttemptStep t2 sampleTaskId (Just "late") store
            `shouldBe` Left (StoreTerminalAttempt Succeeded)
          setAttemptExitCode t2 sampleTaskId (Just 1) store
            `shouldBe` Left (StoreTerminalAttempt Succeeded)
          setChangedFiles t2 sampleTaskId ["late"] store
            `shouldBe` Left (StoreTerminalAttempt Succeeded)

    it "returns an error for an unknown task" $
      getTask sampleTaskId emptyStore `shouldBe` Left (StoreTaskNotFound sampleTaskId)

    it "continues log sequence after loading persisted logs" $
      withSystemTempDirectory "inner-loop" $ \directory -> do
        let path = taskLogPath directory sampleTaskId
            first = LogEntry 1 t0 AgentStream InfoLevel "first"
            second = LogEntry 2 t1 RunnerStream InfoLevel "second"
        mapM_ (appendLogEntry path) [first, second]
        appendFile path "{\"seq\":3"
        case insertTask sampleTask emptyStore of
          Left err -> expectationFailure (show err)
          Right store -> do
            loaded <- loadTaskLogs directory sampleTaskId store
            case loaded of
              Left err -> expectationFailure (show err)
              Right loadedStore ->
                case appendLogMessage sampleTaskId t2 AgentStream InfoLevel "third" loadedStore of
                  Left err -> expectationFailure (show err)
                  Right (third, finalStore) -> do
                    logSeq third `shouldBe` 3
                    logsSince sampleTaskId (Just 2) finalStore `shouldBe` Right [third]
                    appendLogEntry path third
                    readLogEntries path `shouldReturn` Right [first, second, third]

    it "round-trips JSONL log entries" $
      withSystemTempDirectory "inner-loop" $ \directory -> do
        let path = taskLogPath directory sampleTaskId
            entries =
              [ LogEntry 1 t0 AgentStream InfoLevel "first"
              , LogEntry 2 t1 RunnerStream ErrorLevel "second"
              ]
        mapM_ (appendLogEntry path) entries
        readLogEntries path `shouldReturn` Right entries

    it "ignores a truncated final JSONL record" $
      withSystemTempDirectory "inner-loop" $ \directory -> do
        let path = taskLogPath directory sampleTaskId
            entries =
              [ LogEntry 1 t0 AgentStream InfoLevel "first"
              , LogEntry 2 t1 RunnerStream InfoLevel "second"
              ]
        mapM_ (appendLogEntry path) entries
        appendFile path "{\"seq\":3"
        readLogEntries path `shouldReturn` Right entries

    it "rejects malformed JSONL" $
      withSystemTempDirectory "inner-loop" $ \directory -> do
        let path = taskLogPath directory sampleTaskId
        appendLogEntry path (LogEntry 1 t0 AgentStream InfoLevel "valid")
        appendFile path "{not json}\n"
        entries <- readLogEntries path
        entries `shouldSatisfy` isLeft

validTransitions :: [(TaskState, TaskEvent, TaskState)]
validTransitions =
  [ (Queued, Dispatch, Starting)
  , (Queued, RequestCancel, Cancelling)
  , (Queued, Fail AgentError, Failed)
  , (Starting, AgentReady, Running)
  , (Starting, RequestCancel, Cancelling)
  , (Starting, Fail AgentError, Failed)
  , (Starting, HostRestart, Interrupted)
  , (Running, Complete, Succeeded)
  , (Running, RequestCancel, Cancelling)
  , (Running, Fail AgentError, Failed)
  , (Cancelling, Fail TeardownError, Failed)
  , (Running, HostRestart, Interrupted)
  , (Cancelling, RequestCancel, Cancelling)
  , (Cancelling, TeardownComplete, Cancelled)
  , (Cancelling, HostRestart, Interrupted)
  ]

terminalStates :: [TaskState]
terminalStates = [Succeeded, Failed, Cancelled, Interrupted]

invalidTransitions :: [(TaskState, TaskEvent)]
invalidTransitions =
  [ (Queued, AgentReady)
  , (Queued, Complete)
  , (Queued, TeardownComplete)
  , (Queued, HostRestart)
  , (Starting, Dispatch)
  , (Starting, Complete)
  , (Starting, TeardownComplete)
  , (Running, Dispatch)
  , (Running, AgentReady)
  , (Running, TeardownComplete)
  , (Cancelling, Dispatch)
  , (Cancelling, AgentReady)
  , (Cancelling, Complete)
  ]

sampleTaskId :: TaskId
sampleTaskId = rightOrFail (mkTaskId "task-1")

sampleAttemptId :: AttemptId
sampleAttemptId = rightOrFail (mkAttemptId "attempt-1")

sampleAttemptId2 :: AttemptId
sampleAttemptId2 = rightOrFail (mkAttemptId "attempt-2")

sampleClient :: ClientLabel
sampleClient = rightOrFail (mkClientLabel "test")

sampleTask :: Task
sampleTask = newTask sampleTaskId sampleAttemptId sampleClient t0 (TaskSpec "fix the tests" Nothing Nothing Nothing)

appendTwoLogs :: Either StoreError (LogEntry, LogEntry, Store)
appendTwoLogs = do
  store1 <- insertTask sampleTask emptyStore
  (first, store2) <- appendLogMessage sampleTaskId t0 AgentStream InfoLevel "first" store1
  (second, store3) <- appendLogMessage sampleTaskId t1 RunnerStream WarnLevel "second" store2
  pure (first, second, store3)

updateToSucceeded :: Either StoreError Store
updateToSucceeded = do
  store1 <- insertTask sampleTask emptyStore
  store2 <- applyTaskEvent t0 sampleTaskId Dispatch store1
  store3 <- applyTaskEvent t1 sampleTaskId AgentReady store2
  applyTaskEvent t2 sampleTaskId Complete store3

t0 :: UTCTime
t0 = UTCTime (fromGregorian 2026 12 10) 0

t1 :: UTCTime
t1 = UTCTime (fromGregorian 2026 12 10) 1

t2 :: UTCTime
t2 = UTCTime (fromGregorian 2026 12 10) 2

rightOrFail :: Show e => Either e a -> a
rightOrFail = either (error . show) id
