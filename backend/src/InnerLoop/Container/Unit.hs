{-# LANGUAGE OverloadedStrings #-}

module InnerLoop.Container.Unit
  ( unitRunnerArgs
  , parseUnitShow
  , readUnitSnapshot
  , stopUnit
  , waitUnitExit
  ) where

import Data.List (find, isSuffixOf, stripPrefix)
import Data.Maybe (mapMaybe)
import Text.Read (readMaybe)
import System.Exit (ExitCode (..))
import Control.Concurrent (threadDelay)
import System.Process (readProcessWithExitCode)
import InnerLoop.Container.State (UnitSnapshot (..))

unitRunnerArgs :: String -> Integer -> [String] -> [String]
unitRunnerArgs unit generation command =
  [ "systemd-run"
  , "--quiet"
  , "--unit=" <> unit
  , "--property=Environment=INNER_LOOP_GENERATION=" <> show generation
  , "--"
  ]
  ++ command

waitUnitExit :: String -> IO ExitCode
waitUnitExit unit = go (50 :: Int)
  where
    go 0 = pure (ExitFailure 124)
    go remaining = do
      snapshot <- readUnitSnapshot unit
      case snapshot of
        Right value | not (unitActive value) -> do
          pure $ case unitExitStatus value of
            Just 0 -> ExitSuccess
            Just code -> ExitFailure code
            Nothing -> ExitFailure 125
        _ -> threadDelay 100000 >> go (remaining - 1)

stopUnit :: String -> IO (Either String ())
stopUnit unit = do
  go [".scope", ".service", ""]
  where
    go [] = pure (Left "unit stop failed")
    go (suffix : rest) = do
      (code, _, _) <- readProcessWithExitCode "timeout" ["10", "systemctl", "stop", unit <> suffix] ""
      case code of
        ExitSuccess -> do
          stopped <- waitInactive (unit <> suffix) (20 :: Int)
          if stopped then pure (Right ()) else go rest
        ExitFailure _ -> go rest

readUnitSnapshot :: String -> IO (Either String UnitSnapshot)
readUnitSnapshot unit = do
  go ["", ".scope", ".service"]
  where
    go [] = pure (Left "unit snapshot unavailable")
    go (suffix : rest) = do
      (code, output, err) <- readProcessWithExitCode "timeout" ["1", "systemctl", "show", "--no-pager", unit <> suffix] ""
      case code of
        ExitSuccess -> do
          case parseUnitShow output of
            Right value -> pure (Right value)
            Left _ -> go rest
        ExitFailure _ -> go rest

waitInactive :: String -> Int -> IO Bool
waitInactive _ 0 = pure False
waitInactive unit remaining = do
  (code, _, _) <- readProcessWithExitCode "timeout" ["1", "systemctl", "is-active", "--quiet", unit] ""
  case code of
    ExitSuccess -> threadDelay 100000 >> waitInactive unit (remaining - 1)
    ExitFailure _ -> pure True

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
      , unitExitStatus = lookup "ExecMainStatus" fields >>= readMaybe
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
