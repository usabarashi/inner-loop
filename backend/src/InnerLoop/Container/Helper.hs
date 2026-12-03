{-# LANGUAGE OverloadedStrings #-}

module InnerLoop.Container.Helper
  ( HelperActions (..)
  , HelperConfig (..)
  , handleContainerRequest
  , serveContainerHelper
  ) where

import Control.Concurrent (forkFinally)
import Control.Concurrent.MVar (MVar, modifyMVar, newMVar, readMVar)
import Control.Exception (bracket, catch)
import Control.Monad (forever)
import Data.Aeson (eitherDecodeStrict', encode)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as BL
import qualified Data.ByteString.Char8 as BS8
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import InnerLoop.Container
import InnerLoop.Types (TaskId)
import Network.Socket
import qualified Network.Socket.ByteString as NSB
import System.Directory (removeFile)
import Foreign.C.Types (CUInt)

data HelperActions = HelperActions
  { helperStart :: TaskId -> IO (Either String String)
  , helperWait :: String -> IO (Either String (Int, Maybe Int))
  , helperStop :: String -> IO (Either String ())
  , helperDestroy :: String -> IO (Either String ())
  }

data HelperConfig = HelperConfig
  { helperSocketPath :: FilePath
  , helperAllowedUid :: CUInt
  , helperActions :: HelperActions
  }

handleContainerRequest :: MVar (Map TaskId String) -> HelperActions -> ContainerRequest -> IO ContainerResponse
handleContainerRequest containers actions request =
  case request of
    StartContainer tid -> modifyMVar containers $ \current ->
      case Map.lookup tid current of
        Just _ -> pure (current, ContainerFailed "already_started")
        Nothing -> do
          result <- helperStart actions tid
          pure $ case result of
            Left _ -> (current, ContainerFailed "start_failed")
            Right containerId -> (Map.insert tid containerId current, ContainerStarted containerId)
    WaitContainer tid -> withContainer tid $ \containerId -> do
      result <- helperWait actions containerId
      pure $ case result of
        Left _ -> ContainerFailed "wait_failed"
        Right (code, signal) -> ContainerExited code signal
    StopContainer tid -> withContainer tid $ \containerId -> do
      result <- helperStop actions containerId
      pure $ case result of
        Left _ -> ContainerFailed "stop_failed"
        Right () -> ContainerStopped
    DestroyContainer tid -> modifyMVar containers $ \current ->
      case Map.lookup tid current of
        Nothing -> pure (current, ContainerFailed "not_found")
        Just containerId -> do
          result <- helperDestroy actions containerId
          pure $ case result of
            Left _ -> (current, ContainerFailed "destroy_failed")
            Right () -> (Map.delete tid current, ContainerDestroyed)
  where
    withContainer tid action = do
      current <- readMVar containers
      case Map.lookup tid current of
        Nothing -> pure (ContainerFailed "not_found")
        Just containerId -> action containerId

serveContainerHelper :: HelperConfig -> IO ()
serveContainerHelper config = do
  removeSocket (helperSocketPath config)
  bracket (socket AF_UNIX Stream defaultProtocol) close $ \listener -> do
    bind listener (SockAddrUnix (helperSocketPath config))
    listen listener 16
    containers <- newMVar Map.empty
    forever $ do
      (connection, _) <- accept listener
      forkFinally
        (serveConnection config containers connection)
        (const (close connection))

serveConnection :: HelperConfig -> MVar (Map TaskId String) -> Socket -> IO ()
serveConnection config containers connection = do
  peer <- getPeerCredential connection
  case peer of
    (_, Just uid, _) | uid == helperAllowedUid config -> do
      line <- readLine connection
      case line of
        Nothing -> pure ()
        Just bytes -> do
          response <- case eitherDecodeStrict' bytes of
            Left _ -> pure (ContainerFailed "invalid_request")
            Right value ->
              case decodeContainerRequest value of
                Left _ -> pure (ContainerFailed "invalid_request")
                Right request -> handleContainerRequest containers (helperActions config) request
          NSB.sendAll connection (encodeResponseLine response)
    _ -> pure ()

readLine :: Socket -> IO (Maybe BS.ByteString)
readLine connection = go BS.empty
  where
    go accumulated = do
      chunk <- NSB.recv connection 4096
      if BS.null chunk
        then pure Nothing
        else
          let (line, rest) = BS.break (== 10) (accumulated <> chunk)
           in if BS.length line > 65536
                then pure Nothing
                else if BS.null rest then go line else pure (Just line)

encodeResponseLine :: ContainerResponse -> BS.ByteString
encodeResponseLine response =
  case encodeContainerResponse response of
    Left _ -> BS8.pack "{\"op\":\"failed\",\"message\":\"encode_failed\"}\n"
    Right value -> BL.toStrict (encode value) <> "\n"

removeSocket :: FilePath -> IO ()
removeSocket path =
  removeFile path `catch` \(_ :: IOError) -> pure ()
