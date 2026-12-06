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
import System.IO (IOMode (ReadMode), openFile)

nspawnSpawn :: FilePath -> RunnerSpawn
nspawnSpawn socket tid _workspace _spec = do
  response <- sendContainerRequest socket (StartContainer tid)
  case response of
    Left err -> pure (Left err)
    Right (ContainerStarted containerId) -> do
      outHandle <- openFile "/dev/null" ReadMode
      errHandle <- openFile "/dev/null" ReadMode
      pure (Right (Just outHandle, Just errHandle, RunnerTarget (T.unpack (taskIdText tid)) (waitFor socket tid) (ContainerProcess containerId)))
    Right (ContainerFailed code) -> pure (Left code)
    Right _ -> pure (Left "unexpected start response")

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
        Right (ContainerFailed "not_found") -> pure (ExitFailure 125)
        Right (ContainerFailed "exit_status_unavailable") -> pure (ExitFailure 125)
        _ -> threadDelay 100000 >> go

exitFor :: Int -> Maybe Int -> ExitCode
exitFor 0 Nothing = ExitSuccess
exitFor code Nothing = ExitFailure code
exitFor _ (Just signal) = ExitFailure (128 + signal)
