{-# LANGUAGE OverloadedStrings #-}

module InnerLoop.Container.Nspawn
  ( NspawnConfig (..)
  , nspawnActions
  ) where

import Control.Concurrent.MVar (MVar, modifyMVar, modifyMVar_, newMVar, readMVar)
import Control.Exception (IOException, catch, try)
import Data.List (isPrefixOf)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import qualified Data.Text as T
import InnerLoop.Container.Helper (HelperActions (..))
import InnerLoop.Types (TaskId, taskIdText)
import System.Directory (canonicalizePath, doesDirectoryExist)
import System.Exit (ExitCode (..))
import System.FilePath ((</>), makeRelative, splitDirectories)
import System.IO (Handle)
import System.Posix.Signals (sigKILL, sigTERM, signalProcess)
import System.Process
import System.Timeout (timeout)

data NspawnConfig = NspawnConfig
  { nspawnExecutable :: FilePath
  , nspawnRootfs :: FilePath
  , nspawnWorkspaceRoot :: FilePath
  , nspawnPiPath :: FilePath
  , nspawnModel :: String
  , nspawnStore :: FilePath
  }

data RunningContainer = RunningContainer
  { containerProcess :: ProcessHandle
  , containerWait :: IO ExitCode
  }

nspawnActions :: NspawnConfig -> IO HelperActions
nspawnActions config = do
  containers <- newMVar Map.empty
  pure
    HelperActions
      { helperStart = startContainer config containers
      , helperWait = waitContainer containers
      , helperStop = stopContainer containers
      , helperDestroy = destroyContainer containers
      }

startContainer :: NspawnConfig -> MVar (Map String RunningContainer) -> TaskId -> IO (Either String String)
startContainer config containers tid = do
  workspace <- workspacePath tid
  case workspace of
    Left message -> pure (Left message)
    Right directory -> do
      environment <- minimalEnvironment
      let containerId = T.unpack (taskIdText tid)
          args =
            [ "--quiet"
            , "--directory"
            , nspawnRootfs config
            , "--read-only"
            , "--private-network"
            , "--tmpfs"
            , "/tmp"
            , "--tmpfs"
            , "/run"
            , "--bind-ro"
            , nspawnStore config <> ":/nix/store"
            , "--bind"
            , directory <> ":/workspace"
            , "--chdir"
            , "/workspace"
            , "--"
            , nspawnPiPath config
            , "--mode"
            , "json"
            , "--model"
            , nspawnModel config
            ]
          process =
            (proc (nspawnExecutable config) args)
              { cwd = Just directory
              , std_in = NoStream
              , std_out = NoStream
              , std_err = NoStream
              , create_group = True
              , env = Just environment
              }
      spawned <- try (createProcess process) :: IO (Either IOException (Maybe Handle, Maybe Handle, Maybe Handle, ProcessHandle))
      case spawned of
        Left err -> pure (Left (show err))
        Right (_, _, _, handle) -> do
          wait <- memoizeWait (waitForProcess handle)
          duplicate <- modifyMVar containers $ \current ->
            if Map.member containerId current
              then pure (current, True)
              else pure (Map.insert containerId (RunningContainer handle wait) current, False)
          if duplicate
            then terminateGroup handle >> pure (Left "already_started")
            else pure (Right containerId)
  where
    workspacePath tid' = do
      let path = nspawnWorkspaceRoot config </> T.unpack (taskIdText tid')
      exists <- doesDirectoryExist path
      if not exists
        then pure (Left "workspace_missing")
        else do
          canonicalRoot <- canonicalizePath (nspawnWorkspaceRoot config)
          canonicalWorkspace <- canonicalizePath path
          if not (canonicalRoot `isPrefixOf` canonicalWorkspace) || not (validRelative canonicalRoot canonicalWorkspace)
            then pure (Left "invalid_workspace")
            else pure (Right canonicalWorkspace)
    validRelative root workspace =
      let relative = makeRelative root workspace
       in null relative || (not (".." `elem` splitDirectories relative) && not ("/" `isPrefixOf` relative))

waitContainer :: MVar (Map String RunningContainer) -> String -> IO (Either String (Int, Maybe Int))
waitContainer containers containerId = do
  current <- readMVar containers
  case Map.lookup containerId current of
    Nothing -> pure (Left "not_found")
    Just container -> do
      result <- try (containerWait container)
      pure $ case result of
        Left (_ :: IOException) -> Left "wait_failed"
        Right ExitSuccess -> Right (0, Nothing)
        Right (ExitFailure code) -> Right (code, Nothing)

stopContainer :: MVar (Map String RunningContainer) -> String -> IO (Either String ())
stopContainer containers containerId = do
  current <- readMVar containers
  case Map.lookup containerId current of
    Nothing -> pure (Left "not_found")
    Just container -> do
      terminateGroup (containerProcess container)
      pure (Right ())

destroyContainer :: MVar (Map String RunningContainer) -> String -> IO (Either String ())
destroyContainer containers containerId = do
  current <- readMVar containers
  case Map.lookup containerId current of
    Nothing -> pure (Left "not_found")
    Just container -> do
      terminateGroup (containerProcess container)
      _ <- timeout 2000000 (containerWait container)
      modifyMVar_ containers (pure . Map.delete containerId)
      pure (Right ())

terminateGroup :: ProcessHandle -> IO ()
terminateGroup handle = do
  pid <- getPid handle
  case pid of
    Nothing -> terminateProcess handle `catch` ignore
    Just value -> do
      signalProcess sigTERM (negate value) `catch` ignore
      exited <- timeout 2000000 (waitForProcess handle)
      case exited of
        Nothing -> signalProcess sigKILL (negate value) `catch` ignore
        Just _ -> pure ()
  where
    ignore (_ :: IOException) = pure ()

memoizeWait :: IO ExitCode -> IO (IO ExitCode)
memoizeWait action = do
  cached <- newMVar Nothing
  pure $
    modifyMVar cached $ \value -> case value of
      Just exitCode -> pure (value, exitCode)
      Nothing -> do
        exitCode <- action
        pure (Just exitCode, exitCode)

minimalEnvironment :: IO [(String, String)]
minimalEnvironment = pure [("PATH", "/run/current-system/sw/bin:/usr/bin:/bin")]
