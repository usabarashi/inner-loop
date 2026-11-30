{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE OverloadedStrings #-}

module InnerLoop.Store
  ( Store
  , emptyStore
  , StoreError (..)
  , storeErrorText
  , insertTask
  , getTask
  , getTasks
  , appendLogMessage
  , logsSince
  , logsFor
  , applyTaskEvent
  , resumeTask
  , setAttemptStep
  , setAttemptExitCode
  , setChangedFiles
  , taskLogPath
  , appendLogEntry
  , readLogEntries
  ) where

import Data.Aeson (eitherDecodeStrict', encode)
import qualified Data.ByteString.Lazy as BL
import qualified Data.ByteString.Lazy.Char8 as BL8
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.List.NonEmpty as NE
import qualified Data.Map.Strict as Map
import Data.Sequence (Seq, (|>))
import qualified Data.Sequence as Seq
import Data.Text (Text)
import qualified Data.Text as T
import Data.Time.Clock (UTCTime)
import InnerLoop.StateMachine (TaskEvent (..), TransitionError, transition)
import InnerLoop.Types
import System.Directory (createDirectoryIfMissing, doesFileExist)
import System.FilePath ((</>), takeDirectory)

data Store = Store
  { storeTasks :: Map.Map TaskId Task
  , storeLogs :: Map.Map TaskId (Seq LogEntry)
  }
  deriving stock (Eq, Show)

emptyStore :: Store
emptyStore = Store Map.empty Map.empty

data StoreError
  = StoreTaskNotFound TaskId
  | StoreTaskAlreadyExists TaskId
  | StoreTransitionError TransitionError
  | StoreResumeNotTerminal TaskState
  | StoreAttemptAlreadyExists AttemptId
  | StoreLogParseError FilePath Int String
  deriving stock (Eq, Show)

storeErrorText :: StoreError -> Text
storeErrorText err = case err of
  StoreTaskNotFound tid -> "task not found: " <> taskIdText tid
  StoreTaskAlreadyExists tid -> "task already exists: " <> taskIdText tid
  StoreTransitionError transitionError -> "invalid transition: " <> T.pack (show transitionError)
  StoreResumeNotTerminal taskState -> "cannot resume from state: " <> stateToText taskState
  StoreAttemptAlreadyExists aid -> "attempt already exists: " <> attemptIdText aid
  StoreLogParseError path lineNo message ->
    "cannot parse " <> T.pack path <> ":" <> T.pack (show lineNo) <> ": " <> T.pack message

insertTask :: Task -> Store -> Either StoreError Store
insertTask task store
  | Map.member (taskId task) (storeTasks store) =
      Left (StoreTaskAlreadyExists (taskId task))
  | otherwise =
      Right store {storeTasks = Map.insert (taskId task) task (storeTasks store)}

getTask :: TaskId -> Store -> Either StoreError Task
getTask tid store =
  maybe (Left (StoreTaskNotFound tid)) Right (Map.lookup tid (storeTasks store))

getTasks :: Store -> [Task]
getTasks = Map.elems . storeTasks

appendLogMessage :: TaskId -> UTCTime -> LogStream -> LogLevel -> Text -> Store -> Either StoreError (LogEntry, Store)
appendLogMessage tid timestamp stream level message store = do
  _ <- getTask tid store
  let logs = Map.findWithDefault Seq.empty tid (storeLogs store)
      nextSeq =
        if Seq.null logs
          then 1
          else logSeq (Seq.index logs (Seq.length logs - 1)) + 1
      entry = LogEntry nextSeq timestamp stream level message
  pure (entry, store {storeLogs = Map.insert tid (logs |> entry) (storeLogs store)})

logsFor :: TaskId -> Store -> Either StoreError [LogEntry]
logsFor tid store = do
  _ <- getTask tid store
  pure (maybe [] toList (Map.lookup tid (storeLogs store)))

logsSince :: TaskId -> Maybe Int -> Store -> Either StoreError [LogEntry]
logsSince tid since store = do
  entries <- logsFor tid store
  pure $ case since of
    Nothing -> entries
    Just cursor -> filter ((> cursor) . logSeq) entries

applyTaskEvent :: UTCTime -> TaskId -> TaskEvent -> Store -> Either StoreError Store
applyTaskEvent now tid event store = do
  task <- getTask tid store
  case transition (attemptState (currentAttempt task)) event of
    Left transitionError -> Left (StoreTransitionError transitionError)
    Right newState -> updateAttemptStateUnchecked now tid newState (eventReason event) store

updateCurrentAttempt :: UTCTime -> TaskId -> (Attempt -> Attempt) -> Store -> Either StoreError Store
updateCurrentAttempt now tid updateFn store = do
  task <- getTask tid store
  let attempts =
        updateLast
          (\attempt -> let updated = updateFn attempt in updated {attemptUpdatedAt = now})
          (taskAttempts task)
  pure store {storeTasks = Map.insert tid (task {taskAttempts = attempts}) (storeTasks store)}

updateAttemptStateUnchecked :: UTCTime -> TaskId -> TaskState -> Maybe Text -> Store -> Either StoreError Store
updateAttemptStateUnchecked now tid newState reason =
  updateCurrentAttempt now tid $ \attempt ->
    attempt
      { attemptState = newState
      , attemptStartedAt = startedAt attempt
      , attemptFinishedAt = finishedAt attempt
      , attemptReason = maybe (attemptReason attempt) Just reason
      }
  where
    startedAt attempt = case attemptStartedAt attempt of
      Just timestamp -> Just timestamp
      Nothing
        | newState == Starting || newState == Running -> Just now
        | otherwise -> Nothing
    finishedAt attempt
      | isTerminal newState = maybe (Just now) Just (attemptFinishedAt attempt)
      | otherwise = attemptFinishedAt attempt

eventReason :: TaskEvent -> Maybe Text
eventReason event = case event of
  Fail reason -> Just reason
  _ -> Nothing

resumeTask :: UTCTime -> TaskId -> AttemptId -> Store -> Either StoreError Store
resumeTask now tid newAttemptId store = do
  task <- getTask tid store
  let current = currentAttempt task
  if not (isTerminal (attemptState current))
    then Left (StoreResumeNotTerminal (attemptState current))
    else
      if any ((== newAttemptId) . attemptId) (NE.toList (taskAttempts task))
        then Left (StoreAttemptAlreadyExists newAttemptId)
        else
          let attempt =
                Attempt
                  { attemptId = newAttemptId
                  , attemptState = Queued
                  , attemptStep = Nothing
                  , attemptCreatedAt = now
                  , attemptUpdatedAt = now
                  , attemptStartedAt = Nothing
                  , attemptFinishedAt = Nothing
                  , attemptReason = Nothing
                  , attemptExitCode = Nothing
                  , attemptChangedFiles = []
                  }
              attempts = taskAttempts task <> (attempt :| [])
          in pure store {storeTasks = Map.insert tid (task {taskAttempts = attempts}) (storeTasks store)}

setAttemptStep :: UTCTime -> TaskId -> Maybe Text -> Store -> Either StoreError Store
setAttemptStep now tid step =
  updateCurrentAttempt now tid $ \attempt -> attempt {attemptStep = step}

setAttemptExitCode :: UTCTime -> TaskId -> Maybe Int -> Store -> Either StoreError Store
setAttemptExitCode now tid exitCode =
  updateCurrentAttempt now tid $ \attempt -> attempt {attemptExitCode = exitCode}

setChangedFiles :: UTCTime -> TaskId -> [Text] -> Store -> Either StoreError Store
setChangedFiles now tid files =
  updateCurrentAttempt now tid $ \attempt -> attempt {attemptChangedFiles = files}

taskLogPath :: FilePath -> TaskId -> FilePath
taskLogPath root tid = root </> "tasks" </> T.unpack (taskIdText tid) </> "events.jsonl"

appendLogEntry :: FilePath -> LogEntry -> IO ()
appendLogEntry path entry = do
  createDirectoryIfMissing True (takeDirectory path)
  BL.appendFile path (encode entry <> "\n")

readLogEntries :: FilePath -> IO (Either StoreError [LogEntry])
readLogEntries path = do
  exists <- doesFileExist path
  if not exists
    then pure (Right [])
    else do
      content <- BL.readFile path
      let linesToParse = filter (not . BL.null) (BL8.lines content)
      pure (traverse parseLine (zip [1 ..] linesToParse))
  where
    parseLine (lineNo, line) =
      case eitherDecodeStrict' (BL.toStrict line) of
        Left message -> Left (StoreLogParseError path lineNo message)
        Right entry -> Right entry

updateLast :: (a -> a) -> NonEmpty a -> NonEmpty a
updateLast updateFn (x :| []) = updateFn x :| []
updateLast updateFn (x :| (y : ys)) = x :| toList (updateLast updateFn (y :| ys))
