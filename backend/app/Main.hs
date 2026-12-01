{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Concurrent.STM (newTVarIO)
import InnerLoop.API (apiApp, newAppEnv)
import InnerLoop.Runner (defaultRunnerConfig, newRunner)
import InnerLoop.Store (emptyStore)
import Network.Wai.Handler.Warp (defaultSettings, runSettings, setHost, setPort)
import System.Environment (lookupEnv)
import Text.Read (readMaybe)

main :: IO ()
main = do
  workspace <- maybe "." id <$> lookupEnv "INNER_LOOP_WORKSPACE"
  port <- maybe 8080 parsePort <$> lookupEnv "INNER_LOOP_PORT"
  store <- newTVarIO emptyStore
  runner <- newRunner (defaultRunnerConfig "pi" workspace) store
  env <- newAppEnv store runner workspace
  runSettings (setHost "127.0.0.1" (setPort port defaultSettings)) (apiApp env)

parsePort :: String -> Int
parsePort value =
  case readMaybe value of
    Just port -> port
    Nothing -> error ("invalid INNER_LOOP_PORT: " <> value)
