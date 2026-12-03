module InnerLoop.Config
  ( isLoopbackHost
  , parseModel
  , parsePort
  , parsePositiveIntBounded
  ) where

import Text.Read (readMaybe)

isLoopbackHost :: String -> Bool
isLoopbackHost host = host `elem` ["127.0.0.1", "localhost", "::1", "[::1]"]

parsePositiveIntBounded :: String -> Int -> String -> Either String Int
parsePositiveIntBounded name limit raw =
  case readMaybe raw of
    Just value
      | value > 0 && value <= limit -> Right value
      | otherwise -> Left (name <> " must be between 1 and " <> show limit)
    Nothing -> Left (name <> " must be a positive integer")

parsePort :: String -> Either String Int
parsePort = parsePositiveIntBounded "INNER_LOOP_PORT" 65535

parseModel :: String -> Maybe String -> Either String String
parseModel fallback Nothing = Right fallback
parseModel _ (Just "") = Left "INNER_LOOP_MODEL must not be empty"
parseModel _ (Just model) = Right model
