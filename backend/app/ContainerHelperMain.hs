{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Exception (IOException, catch)
import Foreign.C.Types (CUInt)
import InnerLoop.Container.Helper
import InnerLoop.Container.Nspawn
import System.Environment (getEnv)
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
  model <- readStringEnv "INNER_LOOP_HELPER_MODEL"
  store <- readPathEnv "INNER_LOOP_HELPER_STORE"
  timeoutSeconds <- readPositiveEnv "INNER_LOOP_HELPER_TIMEOUT_SECONDS" 30 3600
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
  if null value then die (name <> ": must not be empty") else pure value

readIdEnv :: String -> IO CUInt
readIdEnv name = do
  raw <- readStringEnv name
  either (\message -> die (name <> ": " <> message)) pure (parseId raw)

readPositiveEnv :: String -> Int -> Int -> IO Int
readPositiveEnv name fallback limit = do
  raw <- getEnv name `catch` \(_ :: IOException) -> pure ""
  if null raw
    then pure fallback
    else case reads raw of
      [(value, "")] | value >= 1 && value <= limit -> pure value
      _ -> die (name <> ": must be between 1 and " <> show limit)

die :: String -> IO a
die message = hPutStrLn stderr message >> exitFailure
