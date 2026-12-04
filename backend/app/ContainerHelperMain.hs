{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import InnerLoop.Container.Helper
import InnerLoop.Container.Nspawn
import System.Environment (getEnv)
import System.Exit (exitFailure)
import System.IO (hPutStrLn, stderr)
import Foreign.C.Types (CUInt)

main :: IO ()
main = do
  socketPath <- getEnv "INNER_LOOP_HELPER_SOCKET"
  allowedUid <- readUidEnv "INNER_LOOP_HELPER_UID"
  allowedGid <- readUidEnv "INNER_LOOP_HELPER_GID"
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
      , helperSocketOwner = Just (0, fromIntegral allowedGid)
      , helperRequireProtectedDirectory = True
      , helperMaxConnections = 16
      , helperRequestTimeoutMicros = 30000000
      , helperActions = actions
      }

readUidEnv :: String -> IO CUInt
readUidEnv name = do
  raw <- getEnv name
  either (\message -> hPutStrLn stderr (name <> ": " <> message) >> exitFailure) pure (parseUid raw)
