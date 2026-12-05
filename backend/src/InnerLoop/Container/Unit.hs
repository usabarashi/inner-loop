{-# LANGUAGE OverloadedStrings #-}

module InnerLoop.Container.Unit
  ( unitRunnerArgs
  , parseUnitShow
  , readUnitSnapshot
  , stopUnit
  ) where

import Data.List (find, isSuffixOf, stripPrefix)
import Data.Maybe (mapMaybe)
import System.Exit (ExitCode (..))
import System.Process (readProcessWithExitCode)
import System.Timeout (timeout)
import InnerLoop.Container.State (UnitSnapshot (..))

unitRunnerArgs :: String -> Integer -> [String] -> [String]
unitRunnerArgs unit generation command =
  [ "systemd-run"
  , "--quiet"
  , "--scope"
  , "--collect"
  , "--unit=" <> unit
  , "--property=Environment=INNER_LOOP_GENERATION=" <> show generation
  , "--"
  ]
  ++ command

stopUnit :: String -> IO (Either String ())
stopUnit unit = do
  result <- timeout 5000000 (readProcessWithExitCode "systemctl" ["stop", scopeUnit unit] "")
  pure $ case result of
    Nothing -> Left "systemctl stop timed out"
    Just (ExitSuccess, _, _) -> Right ()
    Just (ExitFailure _, _, err) -> Left err

readUnitSnapshot :: String -> IO (Either String UnitSnapshot)
readUnitSnapshot unit = do
  result <- timeout 2000000 (readProcessWithExitCode "systemctl" ["show", "--no-pager", scopeUnit unit] "")
  pure $ case result of
    Nothing -> Left "systemctl show timed out"
    Just (ExitSuccess, output, _) -> parseUnitShow output
    Just (ExitFailure _, _, err) -> Left err

scopeUnit :: String -> String
scopeUnit unit
  | ".scope" `isSuffixOf` unit = unit
  | otherwise = unit <> ".scope"

parseUnitShow :: String -> Either String UnitSnapshot
parseUnitShow output = do
  generation <- maybe (Left "missing INNER_LOOP_GENERATION") Right (generationValue fields)
  invocation <- maybe (Left "missing InvocationID") Right (lookup "InvocationID" fields)
  activeState <- maybe (Left "missing ActiveState") Right (lookup "ActiveState" fields)
  pure
    UnitSnapshot
      { unitGeneration = generation
      , unitInvocation = invocation
      , unitActive = activeState == "active"
      }
  where
    fields = mapMaybe splitField (lines output)
    splitField line = do
      (key, value) <- splitAtEq line
      pure (key, value)
    splitAtEq line =
      case break (== '=') line of
        (key, '=' : value) -> Just (key, value)
        _ -> Nothing
    generationValue values = do
      environment <- lookup "Environment" values
      generation <- findGeneration (words environment)
      either (const Nothing) (Just . read) (parseInteger generation)
    findGeneration entries = do
      entry <- find ("INNER_LOOP_GENERATION=" `prefixOf`) entries
      stripPrefix "INNER_LOOP_GENERATION=" entry
    prefixOf prefix value = prefix == take (length prefix) value
    parseInteger value
      | not (null value) && all (`elem` ['0' .. '9']) value = Right value
      | otherwise = Left "invalid generation"
