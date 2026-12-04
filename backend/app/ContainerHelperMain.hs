{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Exception (IOException, catch)
import Foreign.C.Types (CUInt)
import InnerLoop.Container.Helper
import InnerLoop.Container.Nspawn
import System.Environment (getEnv, lookupEnv)
import System.Exit (exitFailure)
import System.FilePath (isAbsolute)
import System.IO (hPutStrLn, stderr)

main :: IO ()
main = do
  socketPath <- readPathEnv "INNER_LOOP_HELPER_SOCKET"
  allowedUid <- readIdEnv "INNER_LOOP_HELPER_UID"
  allowedGid <- readIdEnv "INNER_LOOP_HELPER_GID"
  workspaceRoot <- readPathEnv "INNER_LOOP_HELPER_WORKSPACE_ROOT"
  rootfs <- readPathEnv "INNER_LOOP_HELPER_ROOTFS"
  piPath <- readPathEnv "INNER_LOOP_HELPER_PI"
  model <- readStringEnv "INNER_LOOP_HELPER_MODEL"
  store <- readPathEnv "INNER_LOOP_HELPER_STORE"
  timeoutSeconds <- readTimeoutEnv "INNER_LOOP_HELPER_TIMEOUT_SECONDS"
  actions <-
    nspawnActions
      NspawnConfig
        { nspawnExecutable = "systemd-nspawn"
        , nspawnRootfs = rootfs
        , nspawnWorkspaceRoot = workspaceRoot
        , nspawnPiPath = piPath
        , nspawnModel = model
        , nspawnStore = store
        , nspawnBeforeSpawn = Nothing
        , nspawnAfterSpawn = Nothing
        , nspawnTerminate = Nothing
        }
  serveContainerHelper
    HelperConfig
      { helperSocketPath = socketPath
      , helperAllowedUid = allowedUid
      , helperSocketOwner = Just (0, fromIntegral allowedGid)
      , helperRequireProtectedDirectory = True
      , helperMaxConnections = 16
      , helperRequestTimeoutMicros = timeoutSeconds * 1000000
      , helperActions = actions
      }

readStringEnv :: String -> IO String
readStringEnv name =
  getEnv name `catch` \(err :: IOException) -> die (name <> ": " <> show err)

readPathEnv :: String -> IO String
readPathEnv name = do
  value <- readStringEnv name
  if null value
    then die (name <> ": must not be empty")
    else if not (isAbsolute value)
      then die (name <> ": must be an absolute path")
      else pure value

readIdEnv :: String -> IO CUInt
readIdEnv name = do
  raw <- readStringEnv name
  either (\message -> die (name <> ": " <> message)) pure (parseId raw)

readTimeoutEnv :: String -> IO Int
readTimeoutEnv name = do
  raw <- lookupEnv name
  case raw of
    Nothing -> pure 30
    Just value -> either (\message -> die (name <> ": " <> message)) pure (parseTimeout value)

die :: String -> IO a
die message = hPutStrLn stderr message >> exitFailure
