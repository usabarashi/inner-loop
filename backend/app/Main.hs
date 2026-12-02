{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Concurrent.STM (newTVarIO)
import Control.Monad (void)
import qualified Data.ByteString as BS
import Data.String (fromString)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import InnerLoop.API (ApiConfig (..), AppEnv, apiApp, newAppEnv, shutdownApp)
import InnerLoop.Runner (RunnerConfig (..), defaultPiModel, defaultRunnerConfig, localSpawn, newRunner, piArguments)
import InnerLoop.Store (emptyStore)
import Network.Wai.Handler.Warp (defaultSettings, runSettings, setHost, setPort)
import System.Directory (doesDirectoryExist)
import System.Environment (lookupEnv)
import System.Exit (ExitCode (ExitSuccess))
import System.IO (hPutStrLn, stderr)
import System.Posix.Process (exitImmediately)
import System.Posix.Signals (Handler (Catch), installHandler, sigINT, sigTERM)
import Text.Read (readMaybe)

main :: IO ()
main = do
  workspace <- requireWorkspace
  port <- maybe 8080 parsePort <$> lookupEnv "INNER_LOOP_PORT"
  host <- maybe "127.0.0.1" id <$> lookupEnv "INNER_LOOP_HOST"
  warnIfNonLoopback host
  extraHosts <- parseAllowedHosts <$> lookupEnv "INNER_LOOP_ALLOWED_HOSTS"
  piPath <- maybe "pi" id <$> lookupEnv "INNER_LOOP_PI_PATH"
  logRoot <- maybe "var/inner-loop" id <$> lookupEnv "INNER_LOOP_LOG_ROOT"
  model <- lookupModel
  maxConcurrency <- readPositiveIntBounded "INNER_LOOP_MAX_CONCURRENCY" 2 64
  timeoutSeconds <- readPositiveInt "INNER_LOOP_TIMEOUT_SECONDS" 1800
  store <- newTVarIO emptyStore
  let runnerConfig =
        (defaultRunnerConfig piPath workspace)
          { runnerSpawn = localSpawn piPath (piArguments model)
          , runnerMaxConcurrency = maxConcurrency
          , runnerDefaultTimeoutSeconds = timeoutSeconds
          , runnerLogRoot = logRoot
          }
  runner <- newRunner runnerConfig store
  env <- newAppEnv store runner workspace (ApiConfig port extraHosts)
  installShutdown env
  runSettings (setHost (fromString host) (setPort port defaultSettings)) (apiApp env)

requireWorkspace :: IO FilePath
requireWorkspace = do
  value <- lookupEnv "INNER_LOOP_WORKSPACE"
  case value of
    Just workspace | not (null workspace) -> do
      exists <- doesDirectoryExist workspace
      if exists
        then pure workspace
        else ioError (userError ("INNER_LOOP_WORKSPACE is not a directory: " <> workspace))
    _ -> ioError (userError "INNER_LOOP_WORKSPACE is required")

installShutdown :: AppEnv -> IO ()
installShutdown env = do
  let shutdown = shutdownApp env >> exitImmediately ExitSuccess
  void $ installHandler sigTERM (Catch shutdown) Nothing
  void $ installHandler sigINT (Catch shutdown) Nothing

warnIfNonLoopback :: String -> IO ()
warnIfNonLoopback host =
  if host `elem` ["127.0.0.1", "localhost", "::1", "[::1]"]
    then pure ()
    else hPutStrLn stderr "warning: INNER_LOOP_HOST is non-loopback; Host allowlisting is not authentication."

lookupModel :: IO String
lookupModel = do
  value <- lookupEnv "INNER_LOOP_MODEL"
  case value of
    Nothing -> pure defaultPiModel
    Just model | not (null model) -> pure model
    Just _ -> ioError (userError "INNER_LOOP_MODEL must not be empty")

parsePort :: String -> Int
parsePort value =
  case readMaybe value of
    Just port -> port
    Nothing -> error ("invalid INNER_LOOP_PORT: " <> value)

readPositiveIntBounded :: String -> Int -> Int -> IO Int
readPositiveIntBounded name fallback limit = do
  value <- readPositiveInt name fallback
  if value <= limit
    then pure value
    else ioError (userError (name <> " must be at most " <> show limit))

readPositiveInt :: String -> Int -> IO Int
readPositiveInt name fallback = do
  value <- lookupEnv name
  case value of
    Nothing -> pure fallback
    Just raw ->
      case readMaybe raw of
        Just parsed | parsed > 0 -> pure parsed
        _ -> ioError (userError (name <> " must be a positive integer"))

parseAllowedHosts :: Maybe String -> [BS.ByteString]
parseAllowedHosts Nothing = []
parseAllowedHosts (Just value) =
  filter (not . BS.null) (map (TE.encodeUtf8 . T.strip) (T.splitOn "," (T.pack value)))
