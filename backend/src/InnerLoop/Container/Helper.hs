{-# LANGUAGE OverloadedStrings #-}

module InnerLoop.Container.Helper
  ( HelperActions (..)
  , HelperConfig (..)
  , handleContainerRequest
  , serveContainerHelper
  ) where

import Control.Concurrent (forkFinally)
import Control.Concurrent.MVar (MVar, modifyMVar, newMVar, readMVar)
import Control.Concurrent.QSem (newQSem, signalQSem, waitQSem)
import Control.Exception (IOException, SomeException, bracket, catch, finally, mask, throwIO, try)
import Control.Monad (forever, void, when)
import Data.Aeson (eitherDecodeStrict', encode)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as BL
import qualified Data.ByteString.Char8 as BS8
import Data.Bits ((.&.))
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Foreign.C.Types (CUInt)
import InnerLoop.Container
import InnerLoop.Types (TaskId)
import Network.Socket
import qualified Network.Socket.ByteString as NSB
import System.Directory (removeFile)
import System.FilePath (takeDirectory)
import System.Posix.Files (fileMode, fileOwner, getFileStatus, setFileMode, setOwnerAndGroup)
import System.Posix.Types (CGid, CUid)
import System.IO.Error (isDoesNotExistError)
import System.Timeout (timeout)

data HelperActions = HelperActions
  { helperStart :: TaskId -> IO (Either String String)
  , helperWait :: String -> IO (Either String (Int, Maybe Int))
  , helperStop :: String -> IO (Either String ())
  , helperDestroy :: String -> IO (Either String ())
  }

data HelperConfig = HelperConfig
  { helperSocketPath :: FilePath
  , helperAllowedUid :: CUInt
  , helperSocketOwner :: Maybe (CUid, CGid)
  , helperRequireProtectedDirectory :: Bool
  , helperMaxConnections :: Int
  , helperRequestTimeoutMicros :: Int
  , helperActions :: HelperActions
  }

handleContainerRequest :: MVar (Map TaskId (Maybe String)) -> HelperActions -> ContainerRequest -> IO ContainerResponse
handleContainerRequest containers actions request =
  case request of
    StartContainer tid -> mask $ \restore -> do
      reserved <- modifyMVar containers $ \current ->
        case Map.lookup tid current of
          Just Nothing -> pure (current, Left "not_ready")
          Just (Just _) -> pure (current, Left "already_started")
          Nothing -> pure (Map.insert tid Nothing current, Right ())
      case reserved of
        Left code -> pure (ContainerFailed code)
        Right () -> do
          result <- restore (helperStart actions tid) `catch` \(err :: SomeException) -> throwIO err
          case result of
            Left _ -> finishStart tid Nothing (ContainerFailed "start_failed")
            Right containerId ->
              case validContainerId containerId of
                Left _ -> finishStart tid Nothing (ContainerFailed "start_failed")
                Right () -> do
                  published <- modifyMVar containers $ \latest ->
                    case Map.lookup tid latest of
                      Just Nothing -> pure (Map.insert tid (Just containerId) latest, True)
                      _ -> pure (latest, False)
                  if published
                    then pure (ContainerStarted containerId)
                    else do
                      void (helperDestroy actions containerId)
                      pure (ContainerFailed "already_started")
    WaitContainer tid -> withContainer tid $ \containerId -> do
      result <- helperWait actions containerId
      pure $ case result of
        Left _ -> ContainerFailed "wait_failed"
        Right (code, signal) -> case mapM_ validSignal signal of
          Left _ -> ContainerFailed "wait_failed"
          Right () -> ContainerExited code signal
    StopContainer tid -> withContainer tid $ \containerId -> do
      result <- helperStop actions containerId
      pure $ case result of
        Left _ -> ContainerFailed "stop_failed"
        Right () -> ContainerStopped
    DestroyContainer tid -> do
      current <- readMVar containers
      case Map.lookup tid current of
        Nothing -> pure (ContainerFailed "not_found")
        Just Nothing -> pure (ContainerFailed "not_ready")
        Just (Just containerId) -> do
          result <- helperDestroy actions containerId
          case result of
            Left _ -> pure (ContainerFailed "destroy_failed")
            Right () -> do
              void $ modifyMVar containers $ \latest ->
                case Map.lookup tid latest of
                  Just (Just currentId) | currentId == containerId -> pure (Map.delete tid latest, ())
                  _ -> pure (latest, ())
              pure ContainerDestroyed
  where
    withContainer tid action = do
      current <- readMVar containers
      case Map.lookup tid current of
        Nothing -> pure (ContainerFailed "not_found")
        Just Nothing -> pure (ContainerFailed "not_ready")
        Just (Just containerId) -> action containerId

    finishStart tid reservation response = do
      void $ modifyMVar containers $ \latest ->
        case Map.lookup tid latest of
          Just current | current == reservation -> pure (Map.delete tid latest, ())
          _ -> pure (latest, ())
      pure response

serveContainerHelper :: HelperConfig -> IO ()
serveContainerHelper config = do
  removeSocket (helperSocketPath config)
  bracket (socket AF_UNIX Stream defaultProtocol) close $ \listener -> do
    bind listener (SockAddrUnix (helperSocketPath config))
    protectSocketPath config
    listen listener (max 1 (helperMaxConnections config))
    containers <- newMVar Map.empty
    slots <- newQSem (max 1 (helperMaxConnections config))
    forever $ do
      waitQSem slots
      accepted <- try (accept listener) :: IO (Either IOException (Socket, SockAddr))
      case accepted of
        Left err -> signalQSem slots >> throwIO err
        Right (connection, _) ->
          void $
            forkFinally
              (serveConnection config containers connection)
              (const (close connection `finally` signalQSem slots))

serveConnection :: HelperConfig -> MVar (Map TaskId (Maybe String)) -> Socket -> IO ()
serveConnection config containers connection = do
  peer <- getPeerCredential connection
  case peer of
    (_, Just uid, _) | uid == helperAllowedUid config -> do
      line <- timeout (helperRequestTimeoutMicros config) (readLine connection)
      case line of
        Nothing -> pure ()
        Just Nothing -> pure ()
        Just (Just bytes) -> do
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

protectSocketPath :: HelperConfig -> IO ()
protectSocketPath config = do
  case helperSocketOwner config of
    Nothing -> pure ()
    Just (uid, gid) -> setOwnerAndGroup (helperSocketPath config) uid gid
  setFileMode (helperSocketPath config) 0o660
  when (helperRequireProtectedDirectory config) $ do
    status <- getFileStatus (takeDirectory (helperSocketPath config))
    when (fileOwner status /= 0 || fileMode status .&. 0o022 /= 0) $
      ioError (userError "container helper socket directory is not root-owned and protected")

removeSocket :: FilePath -> IO ()
removeSocket path =
  removeFile path `catch` \(err :: IOException) -> if isDoesNotExistError err then pure () else ioError err
