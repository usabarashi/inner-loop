{-# LANGUAGE OverloadedStrings #-}

module InnerLoop.Container
  ( ContainerRequest (..)
  , ContainerResponse (..)
  , encodeContainerRequest
  , decodeContainerRequest
  , encodeContainerResponse
  , decodeContainerResponse
  , validContainerId
  , validSignal
  ) where

import Data.Aeson (Value, object, withObject, (.:), (.:?), (.=))
import Data.Aeson.Key (toText)
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser, parseEither)
import Control.Monad (unless)
import Data.Text (Text)
import InnerLoop.Types (TaskId)

data ContainerRequest
  = StartContainer TaskId
  | WaitContainer TaskId
  | StopContainer TaskId
  | DestroyContainer TaskId
  deriving (Eq, Show)

data ContainerResponse
  = ContainerStarted String
  | ContainerExited Int (Maybe Int)
  | ContainerStopped
  | ContainerDestroyed
  | ContainerFailed String
  deriving (Eq, Show)

encodeContainerRequest :: ContainerRequest -> Value
encodeContainerRequest request =
  case request of
    StartContainer tid -> object ["op" .= ("start" :: Text), "task_id" .= tid]
    WaitContainer tid -> object ["op" .= ("wait" :: Text), "task_id" .= tid]
    StopContainer tid -> object ["op" .= ("stop" :: Text), "task_id" .= tid]
    DestroyContainer tid -> object ["op" .= ("destroy" :: Text), "task_id" .= tid]

decodeContainerRequest :: Value -> Either String ContainerRequest
decodeContainerRequest = parseEither parse
  where
    parse = withObject "ContainerRequest" $ \value -> do
      onlyKeys "request" ["op", "task_id"] value
      operation <- value .: "op" :: Parser Text
      tid <- value .: "task_id"
      case operation of
        "start" -> pure (StartContainer tid)
        "wait" -> pure (WaitContainer tid)
        "stop" -> pure (StopContainer tid)
        "destroy" -> pure (DestroyContainer tid)
        _ -> fail "unknown container operation"

onlyKeys :: String -> [Text] -> KM.KeyMap Value -> Parser ()
onlyKeys label allowed value =
  unless (all (\key -> toText key `elem` allowed) (KM.keys value)) (fail ("unexpected container " <> label <> " field"))

encodeContainerResponse :: ContainerResponse -> Either String Value
encodeContainerResponse response =
  case response of
    ContainerStarted containerId -> do
      validContainerId containerId
      Right (object ["op" .= ("started" :: Text), "container_id" .= containerId])
    ContainerExited code signal -> do
      mapM_ validSignal signal
      Right (object ["op" .= ("exited" :: Text), "exit_code" .= code, "exit_signal" .= signal])
    ContainerStopped -> Right (object ["op" .= ("stopped" :: Text)])
    ContainerDestroyed -> Right (object ["op" .= ("destroyed" :: Text)])
    ContainerFailed message -> do
      validMessage message
      Right (object ["op" .= ("failed" :: Text), "message" .= message])

validContainerId :: String -> Either String ()
validContainerId value
  | not (null value) && length value <= 128 && all valid value = Right ()
  | otherwise = Left "invalid container id"
  where
    valid c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.'

validMessage :: String -> Either String ()
validMessage value
  | not (null value) && length value <= 64 && all valid value = Right ()
  | otherwise = Left "invalid container message"
  where
    valid c = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-'

validSignal :: Int -> Either String ()
validSignal signal
  | signal >= 1 && signal <= 64 = Right ()
  | otherwise = Left "invalid exit signal"

decodeContainerResponse :: Value -> Either String ContainerResponse
decodeContainerResponse = parseEither parse
  where
    parse = withObject "ContainerResponse" $ \value -> do
      operation <- value .: "op" :: Parser Text
      case operation of
        "started" -> do
          onlyKeys "response" ["op", "container_id"] value
          containerId <- value .: "container_id"
          either fail pure (validContainerId containerId)
          pure (ContainerStarted containerId)
        "exited" -> do
          onlyKeys "response" ["op", "exit_code", "exit_signal"] value
          code <- value .: "exit_code"
          signal <- value .:? "exit_signal"
          either fail pure (mapM_ validSignal signal)
          pure (ContainerExited code signal)
        "stopped" -> onlyKeys "response" ["op"] value >> pure ContainerStopped
        "destroyed" -> onlyKeys "response" ["op"] value >> pure ContainerDestroyed
        "failed" -> do
          onlyKeys "response" ["op", "message"] value
          message <- value .: "message"
          either fail pure (validMessage message)
          pure (ContainerFailed message)
        _ -> fail "unknown container response"
