{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import InnerLoop.Container.Helper
import InnerLoop.Container.Nspawn
import System.Environment (getEnv)
import System.Exit (exitFailure)
import System.IO (hPutStrLn, stderr)
import Text.Read (readMaybe)

main :: IO ()
main = do
  socketPath <- getEnv "INNER_LOOP_HELPER_SOCKET"
  allowedUid <- readEnv "INNER_LOOP_HELPER_UID"
  workspaceRoot <- getEnv "INNER_LOOP_HELPER_WORKSPACE_ROOT"
  rootfs <- getEnv "INNER_LOOP_HELPER_ROOTFS"
  piPath <- getEnv "INNER_LOOP_HELPER_PI"
  model <- getEnv "INNER_LOOP_HELPER_MODEL"
  store <- getEnv "INNER_LOOP_HELPER_STORE"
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
      , helperSocketOwner = Nothing
      , helperRequireProtectedDirectory = True
      , helperMaxConnections = 16
      , helperRequestTimeoutMicros = 30000000
      , helperActions = actions
      }

readEnv :: Read a => String -> IO a
readEnv name = do
  raw <- getEnv name
  case readMaybe raw of
    Just value -> pure value
    Nothing -> hPutStrLn stderr (name <> " is invalid") >> exitFailure
