{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Concurrent.STM (newTVarIO)
import qualified Data.ByteString as BS
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import InnerLoop.API (ApiConfig (..), apiApp, newAppEnv)
import InnerLoop.Runner (defaultRunnerConfig, newRunner)
import InnerLoop.Store (emptyStore)
import Network.Wai.Handler.Warp (defaultSettings, runSettings, setHost, setPort)
import System.Environment (lookupEnv)
import Text.Read (readMaybe)

main :: IO ()
main = do
  workspace <- requireWorkspace
  port <- maybe 8080 parsePort <$> lookupEnv "INNER_LOOP_PORT"
  extraHosts <- parseAllowedHosts <$> lookupEnv "INNER_LOOP_ALLOWED_HOSTS"
  store <- newTVarIO emptyStore
  runner <- newRunner (defaultRunnerConfig "pi" workspace) store
  env <- newAppEnv store runner workspace (ApiConfig port extraHosts)
  runSettings (setHost "127.0.0.1" (setPort port defaultSettings)) (apiApp env)

requireWorkspace :: IO FilePath
requireWorkspace = do
  value <- lookupEnv "INNER_LOOP_WORKSPACE"
  case value of
    Just workspace | not (null workspace) -> pure workspace
    _ -> ioError (userError "INNER_LOOP_WORKSPACE is required")

parsePort :: String -> Int
parsePort value =
  case readMaybe value of
    Just port -> port
    Nothing -> error ("invalid INNER_LOOP_PORT: " <> value)

parseAllowedHosts :: Maybe String -> [BS.ByteString]
parseAllowedHosts Nothing = []
parseAllowedHosts (Just value) =
  map (TE.encodeUtf8 . T.strip) (T.splitOn "," (T.pack value))
