{-# LANGUAGE OverloadedStrings #-}

module InnerLoop.Container
  ( ContainerRequest (..)
  , ContainerResponse (..)
  , encodeContainerRequest
  , decodeContainerRequest
  , encodeContainerResponse
  , decodeContainerResponse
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
      onlyKeys ["op", "task_id"] value
      operation <- value .: "op" :: Parser Text
      tid <- value .: "task_id"
      case operation of
        "start" -> pure (StartContainer tid)
        "wait" -> pure (WaitContainer tid)
        "stop" -> pure (StopContainer tid)
        "destroy" -> pure (DestroyContainer tid)
        _ -> fail "unknown container operation"

onlyKeys :: [Text] -> KM.KeyMap Value -> Parser ()
onlyKeys allowed value =
  unless (all (\key -> toText key `elem` allowed) (KM.keys value)) (fail "unexpected container request field")

encodeContainerResponse :: ContainerResponse -> Either String Value
encodeContainerResponse response =
  case response of
    ContainerStarted containerId -> Right (object ["op" .= ("started" :: Text), "container_id" .= containerId])
    ContainerExited code signal -> do
      mapM_ validSignal signal
      Right (object ["op" .= ("exited" :: Text), "exit_code" .= code, "exit_signal" .= signal])
    ContainerStopped -> Right (object ["op" .= ("stopped" :: Text)])
    ContainerDestroyed -> Right (object ["op" .= ("destroyed" :: Text)])
    ContainerFailed message -> Right (object ["op" .= ("failed" :: Text), "message" .= message])

validSignal :: Int -> Either String ()
validSignal signal
  | signal >= 1 && signal <= 64 = Right ()
  | otherwise = Left "invalid exit signal"

decodeContainerResponse :: Value -> Either String ContainerResponse
decodeContainerResponse = parseEither parse
  where
    parse = withObject "ContainerResponse" $ \value -> do
      operation <- value .: "op" :: Parser Text
      onlyKeys (responseKeys operation) value
      case operation of
        "started" -> ContainerStarted <$> value .: "container_id"
        "exited" -> do
          code <- value .: "exit_code"
          signal <- value .:? "exit_signal"
          either fail pure (mapM_ validSignal signal)
          pure (ContainerExited code signal)
        "stopped" -> pure ContainerStopped
        "destroyed" -> pure ContainerDestroyed
        "failed" -> ContainerFailed <$> value .: "message"
        _ -> fail "unknown container response"

responseKeys :: Text -> [Text]
responseKeys operation =
  case operation of
    "started" -> ["op", "container_id"]
    "exited" -> ["op", "exit_code", "exit_signal"]
    "stopped" -> ["op"]
    "destroyed" -> ["op"]
    "failed" -> ["op", "message"]
    _ -> []
