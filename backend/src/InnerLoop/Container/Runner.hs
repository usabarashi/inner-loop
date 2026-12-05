{-# LANGUAGE OverloadedStrings #-}

module InnerLoop.Container.Runner
  ( nspawnSpawn
  , nspawnStop
  ) where

import Control.Concurrent (threadDelay)
import qualified Data.Text as T
import InnerLoop.Container
import InnerLoop.Container.Client (sendContainerRequest)
import InnerLoop.Runner (RunnerSpawn, RunnerStop, RunnerTarget (..), RunnerTargetBackend (..))
import InnerLoop.Types (TaskId, mkTaskId, taskIdText)
import System.Exit (ExitCode (..))

nspawnSpawn :: FilePath -> RunnerSpawn
nspawnSpawn socket tid _workspace _spec = do
  response <- sendContainerRequest socket (StartContainer tid)
  pure $ case response of
    Left err -> Left err
    Right (ContainerStarted containerId) ->
      Right (Nothing, Nothing, RunnerTarget (T.unpack (taskIdText tid)) (waitFor socket tid) (ContainerProcess containerId))
    Right (ContainerFailed code) -> Left code
    Right _ -> Left "unexpected start response"

nspawnStop :: FilePath -> RunnerStop
nspawnStop socket _ target = do
  case mkTaskId (T.pack (runnerTargetId target)) of
    Left err -> ioError (userError (show err))
    Right tid -> do
      _ <- sendContainerRequest socket (StopContainer tid)
      pure ()

waitFor :: FilePath -> TaskId -> IO ExitCode
waitFor socket tid = go
  where
    go = do
      response <- sendContainerRequest socket (WaitContainer tid)
      case response of
        Right (ContainerExited code signal) -> pure (exitFor code signal)
        _ -> threadDelay 100000 >> go

exitFor :: Int -> Maybe Int -> ExitCode
exitFor code Nothing = ExitFailure code
exitFor _ (Just signal) = ExitFailure (128 + signal)
