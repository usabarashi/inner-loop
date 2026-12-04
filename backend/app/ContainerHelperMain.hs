{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Exception (IOException, catch)
import Foreign.C.Types (CUInt)
import InnerLoop.Container.Helper
import InnerLoop.Container.Nspawn
import System.Environment (getEnv, lookupEnv)
import System.Exit (exitFailure)
import System.IO (hPutStrLn, stderr)

main :: IO ()
main = do
  socketPath <- readPathEnv "INNER_LOOP_HELPER_SOCKET"
  allowedUid <- readIdEnv "INNER_LOOP_HELPER_UID"
  allowedGid <- readIdEnv "INNER_LOOP_HELPER_GID"
  workspaceRoot <- readPathEnv "INNER_LOOP_HELPER_WORKSPACE_ROOT"
  rootfs <- readPathEnv "INNER_LOOP_HELPER_ROOTFS"
  piPath <- readPathEnv "INNER_LOOP_HELPER_PI"
  model <- readModelEnv "INNER_LOOP_HELPER_MODEL"
  store <- readPathEnv "INNER_LOOP_HELPER_STORE"
  runtimeRoot <- readPathEnv "INNER_LOOP_HELPER_RUNTIME_ROOT"
  timeoutSeconds <- readTimeoutEnv "INNER_LOOP_HELPER_TIMEOUT_SECONDS"
  actions <-
    nspawnActions
      NspawnConfig
        { nspawnExecutable = "systemd-nspawn"
        , nspawnRootfs = rootfs
        , nspawnWorkspaceRoot = workspaceRoot
        , nspawnPiPath = piPath
        , nspawnModel = model
        , nspawnUser = "1000"
        , nspawnStore = store
        , nspawnRuntimeRoot = runtimeRoot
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

readModelEnv :: String -> IO String
readModelEnv name = do
  value <- readStringEnv name
  either (\message -> die (name <> ": " <> message)) pure (parseHelperModel value)

readPathEnv :: String -> IO String
readPathEnv name = do
  value <- readStringEnv name
  either (\message -> die (name <> ": " <> message)) pure (parsePath value)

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
