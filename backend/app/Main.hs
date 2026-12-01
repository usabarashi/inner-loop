{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Concurrent.STM (newTVarIO)
import Control.Monad (void)
import qualified Data.ByteString as BS
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import InnerLoop.API (ApiConfig (..), apiApp, newAppEnv)
import InnerLoop.Runner (Runner, RunnerConfig (..), cancelAllTasks, defaultRunnerConfig, newRunner)
import InnerLoop.Store (emptyStore)
import Network.Wai.Handler.Warp (defaultSettings, runSettings, setHost, setPort)
import System.Environment (lookupEnv)
import System.Exit (ExitCode (ExitSuccess))
import System.Posix.Process (exitImmediately)
import System.Posix.Signals (Handler (Catch), installHandler, sigINT, sigTERM)
import Text.Read (readMaybe)

main :: IO ()
main = do
  workspace <- requireWorkspace
  port <- maybe 8080 parsePort <$> lookupEnv "INNER_LOOP_PORT"
  extraHosts <- parseAllowedHosts <$> lookupEnv "INNER_LOOP_ALLOWED_HOSTS"
  piPath <- maybe "pi" id <$> lookupEnv "INNER_LOOP_PI_PATH"
  logRoot <- maybe "var/inner-loop" id <$> lookupEnv "INNER_LOOP_LOG_ROOT"
  store <- newTVarIO emptyStore
  let runnerConfig = (defaultRunnerConfig piPath workspace) {runnerLogRoot = logRoot}
  runner <- newRunner runnerConfig store
  installShutdown runner
  env <- newAppEnv store runner workspace (ApiConfig port extraHosts)
  runSettings (setHost "127.0.0.1" (setPort port defaultSettings)) (apiApp env)

requireWorkspace :: IO FilePath
requireWorkspace = do
  value <- lookupEnv "INNER_LOOP_WORKSPACE"
  case value of
    Just workspace | not (null workspace) -> pure workspace
    _ -> ioError (userError "INNER_LOOP_WORKSPACE is required")

installShutdown :: Runner -> IO ()
installShutdown runner = do
  let shutdown = cancelAllTasks runner >> exitImmediately ExitSuccess
  void $ installHandler sigTERM (Catch shutdown) Nothing
  void $ installHandler sigINT (Catch shutdown) Nothing

parsePort :: String -> Int
parsePort value =
  case readMaybe value of
    Just port -> port
    Nothing -> error ("invalid INNER_LOOP_PORT: " <> value)

parseAllowedHosts :: Maybe String -> [BS.ByteString]
parseAllowedHosts Nothing = []
parseAllowedHosts (Just value) =
  map (TE.encodeUtf8 . T.strip) (T.splitOn "," (T.pack value))
