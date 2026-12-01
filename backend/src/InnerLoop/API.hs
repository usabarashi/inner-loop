{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}
{-# LANGUAGE TypeOperators #-}

module InnerLoop.API
  ( API
  , ApiConfig (..)
  , AppEnv (..)
  , newAppEnv
  , apiApp
  , StartTaskRequest (..)
  , StartTaskResponse (..)
  , CancelTaskResponse (..)
  , LogsResponse (..)
  , Health (..)
  , ErrorResponse (..)
  ) where

import Control.Concurrent.STM (TVar, atomically, modifyTVar', readTVar, writeTVar)
import Control.Monad (when)
import Control.Monad.IO.Class (liftIO)
import Data.Aeson (FromJSON (..), ToJSON (..), encode, object, withObject, (.:), (.:?), (.=))
import qualified Data.ByteString as BS
import Data.IORef (IORef, atomicModifyIORef', newIORef)
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time.Clock (getCurrentTime)
import Data.Time.Clock.POSIX (getPOSIXTime)
import InnerLoop.Runner
import InnerLoop.StateMachine (TaskEvent (..))
import InnerLoop.Store
import InnerLoop.Types
import Network.HTTP.Types (Status, hContentType, hHost, status400, status404, status409, status500, statusCode, statusMessage)
import Network.Wai (Request (..), responseLBS)
import Servant

type API =
  "healthz" :> Get '[JSON] Health
    :<|> "v1" :> "tasks" :> ReqBody '[JSON] StartTaskRequest :> Header "X-Inner-Loop-Client" Text :> Verb 'POST 202 '[JSON] StartTaskResponse
    :<|> "v1" :> "tasks" :> Capture "task_id" Text :> Get '[JSON] TaskStatus
    :<|> "v1" :> "tasks" :> Capture "task_id" Text :> "cancel" :> Verb 'POST 202 '[JSON] CancelTaskResponse
    :<|> "v1" :> "tasks" :> Capture "task_id" Text :> "logs" :> QueryParam "since" Int :> QueryParam "limit" Int :> Get '[JSON] LogsResponse

data StartTaskRequest = StartTaskRequest
  { startPrompt :: Text
  , startRepository :: Maybe Text
  , startModel :: Maybe Text
  , startResources :: Maybe Resources
  }
  deriving stock (Eq, Show)

instance FromJSON StartTaskRequest where
  parseJSON = withObject "StartTaskRequest" $ \objectValue ->
    StartTaskRequest
      <$> objectValue .: "prompt"
      <*> objectValue .:? "repository"
      <*> objectValue .:? "model"
      <*> objectValue .:? "resources"

newtype StartTaskResponse = StartTaskResponse
  { startedTaskId :: TaskId
  }
  deriving stock (Eq, Show)

instance ToJSON StartTaskResponse where
  toJSON response = object ["task_id" .= startedTaskId response]

instance FromJSON StartTaskResponse where
  parseJSON = withObject "StartTaskResponse" $ \objectValue ->
    StartTaskResponse <$> objectValue .: "task_id"

data CancelTaskResponse = CancelTaskResponse
  { cancelledTaskId :: TaskId
  , cancelledAttemptId :: AttemptId
  , cancelledState :: TaskState
  }
  deriving stock (Eq, Show)

instance ToJSON CancelTaskResponse where
  toJSON response =
    object
      [ "task_id" .= cancelledTaskId response
      , "attempt_id" .= cancelledAttemptId response
      , "state" .= cancelledState response
      ]

data LogsResponse = LogsResponse
  { logsEntries :: [LogEntry]
  , logsNextCursor :: Maybe Int
  }
  deriving stock (Eq, Show)

instance ToJSON LogsResponse where
  toJSON response =
    object
      [ "entries" .= logsEntries response
      , "next_cursor" .= logsNextCursor response
      ]

instance FromJSON LogsResponse where
  parseJSON = withObject "LogsResponse" $ \objectValue ->
    LogsResponse
      <$> objectValue .: "entries"
      <*> objectValue .:? "next_cursor"

newtype Health = Health
  { healthStatus :: Text
  }
  deriving stock (Eq, Show)

instance ToJSON Health where
  toJSON health = object ["status" .= healthStatus health]

instance FromJSON Health where
  parseJSON = withObject "Health" $ \objectValue ->
    Health <$> objectValue .: "status"

data ErrorResponse = ErrorResponse
  { errorCode :: Text
  , errorMessage :: Text
  }
  deriving stock (Eq, Show)

instance ToJSON ErrorResponse where
  toJSON response =
    object
      [ "error" .= object ["code" .= errorCode response, "message" .= errorMessage response, "details" .= object []]
      ]

instance FromJSON ErrorResponse where
  parseJSON = withObject "ErrorResponse" $ \objectValue -> do
    errorObject <- objectValue .: "error"
    ErrorResponse
      <$> errorObject .: "code"
      <*> errorObject .: "message"

data ApiConfig = ApiConfig
  { apiPort :: Int
  , apiAllowedHosts :: [BS.ByteString]
  }
  deriving stock (Eq, Show)

data AppEnv = AppEnv
  { envStore :: TVar Store
  , envRunner :: Runner
  , envWorkspaceRoot :: FilePath
  , envApiConfig :: ApiConfig
  , envIdCounter :: IORef Int
  }

newAppEnv :: TVar Store -> Runner -> FilePath -> ApiConfig -> IO AppEnv
newAppEnv store runner workspaceRoot config =
  AppEnv store runner workspaceRoot config <$> newIORef 0

apiApp :: AppEnv -> Application
apiApp env = hostGuard env (serve (Proxy @API) (apiServer env))

hostGuard :: AppEnv -> Application -> Application
hostGuard env app requestValue sendResponse
  | allowedHost (envApiConfig env) (lookup hHost (requestHeaders requestValue)) = app requestValue sendResponse
  | otherwise =
      sendResponse $
        responseLBS
          status400
          [(hContentType, "application/json")]
          (encode (ErrorResponse "invalid_host" "invalid Host header"))

allowedHost :: ApiConfig -> Maybe BS.ByteString -> Bool
allowedHost config host =
  case host of
    Nothing -> False
    Just value -> T.toLower (TE.decodeUtf8 value) `elem` configured
  where
    port = T.pack (show (apiPort config))
    configured =
      [ "127.0.0.1:" <> port
      , "localhost:" <> port
      , "[::1]:" <> port
      ]
        <> map (T.toLower . TE.decodeUtf8) (apiAllowedHosts config)

apiServer :: AppEnv -> Server API
apiServer env =
  healthHandler
    :<|> startHandler env
    :<|> statusHandler env
    :<|> cancelHandler env
    :<|> logsHandler env

healthHandler :: Handler Health
healthHandler = pure (Health "ok")

startHandler :: AppEnv -> StartTaskRequest -> Maybe Text -> Handler StartTaskResponse
startHandler env request clientHeader = do
  client <-
    case mkClientLabel (maybe "unknown" id clientHeader) of
      Left _ -> throwApiError status400 "invalid_request" "invalid client label"
      Right label -> pure label
  when (T.null (T.strip (startPrompt request))) $
    throwApiError status400 "invalid_request" "prompt must not be empty"

  now <- liftIO getCurrentTime
  (tid, aid) <- liftIO (newIds env)
  let spec =
        TaskSpec
          { taskPrompt = startPrompt request
          , taskRepository = startRepository request
          , taskModel = startModel request
          , taskResources = startResources request
          }
      task = newTask tid aid client now spec
  inserted <-
    liftIO $
      atomically $ do
        store <- readTVar (envStore env)
        case insertTask task store of
          Left err -> pure (Left err)
          Right newStore -> writeTVar (envStore env) newStore >> pure (Right ())
  case inserted of
    Left _ -> throwApiError status500 "internal_error" "internal server error"
    Right () -> pure ()

  launched <- liftIO $ launchTask (envRunner env) tid aid (envWorkspaceRoot env) spec
  case launched of
    Right () -> pure (StartTaskResponse tid)
    Left _ -> do
      failedAt <- liftIO getCurrentTime
      liftIO $
        atomically $
          modifyTVar' (envStore env) $ \store ->
            either (const store) id (applyTaskEvent failedAt tid (Fail StartupError) store)
      throwApiError status500 "internal_error" "internal server error"

statusHandler :: AppEnv -> Text -> Handler TaskStatus
statusHandler env rawTaskId = do
  tid <- parseTaskId rawTaskId
  task <- liftIO $ atomically $ getTask tid <$> readTVar (envStore env)
  case task of
    Left _ -> throwApiError status404 "task_not_found" "task not found"
    Right taskValue -> do
      logs <- liftIO $ atomically $ logsFor tid <$> readTVar (envStore env)
      case logs of
        Left _ -> throwApiError status500 "internal_error" "internal server error"
        Right entries -> pure (taskStatus taskValue (recentLogs entries))

cancelHandler :: AppEnv -> Text -> Handler CancelTaskResponse
cancelHandler env rawTaskId = do
  tid <- parseTaskId rawTaskId
  result <- liftIO $ cancelTask (envRunner env) tid
  case result of
    Left (RunnerTaskNotFound _) -> throwApiError status404 "task_not_found" "task not found"
    Left (RunnerStoreFailure (StoreTaskNotFound _)) -> throwApiError status404 "task_not_found" "task not found"
    Left (RunnerTaskNotCancellable _) -> throwApiError status409 "task_not_cancellable" "task is not cancellable"
    Left _ -> throwApiError status500 "internal_error" "internal server error"
    Right () -> do
      task <- liftIO $ atomically $ getTask tid <$> readTVar (envStore env)
      case task of
        Left _ -> throwApiError status500 "internal_error" "internal server error"
        Right taskValue -> pure (CancelTaskResponse tid (attemptId (currentAttempt taskValue)) (attemptState (currentAttempt taskValue)))

logsHandler :: AppEnv -> Text -> Maybe Int -> Maybe Int -> Handler LogsResponse
logsHandler env rawTaskId since limit = do
  tid <- parseTaskId rawTaskId
  entries <- liftIO $ atomically $ logsSince tid since <$> readTVar (envStore env)
  case entries of
    Left (StoreTaskNotFound _) -> throwApiError status404 "task_not_found" "task not found"
    Left _ -> throwApiError status500 "internal_error" "internal server error"
    Right values -> do
      let capped = max 0 (min 1000 (maybe 100 id limit))
          page = take capped values
          cursor = if length values > capped then logSeq <$> lastMay page else Nothing
      pure (LogsResponse page cursor)

parseTaskId :: Text -> Handler TaskId
parseTaskId raw =
  case mkTaskId raw of
    Left _ -> throwApiError status400 "invalid_request" "invalid task_id"
    Right tid -> pure tid

newIds :: AppEnv -> IO (TaskId, AttemptId)
newIds env = do
  counter <- atomicModifyIORef' (envIdCounter env) $ \value -> (value + 1, value + 1)
  timestamp <- floor . (* 1000000) <$> getPOSIXTime :: IO Integer
  let suffix = show timestamp <> "-" <> show counter
  case (mkTaskId ("task-" <> T.pack suffix), mkAttemptId ("attempt-" <> T.pack suffix)) of
    (Right tid, Right aid) -> pure (tid, aid)
    _ -> ioError (userError "generated invalid task identifier")

recentLogs :: [LogEntry] -> [LogEntry]
recentLogs entries = drop (max 0 (length entries - 50)) entries

lastMay :: [a] -> Maybe a
lastMay [] = Nothing
lastMay values = Just (last values)

throwApiError :: Status -> Text -> Text -> Handler a
throwApiError status code message =
  throwError
    err400
      { errHTTPCode = statusCode status
      , errReasonPhrase = T.unpack (TE.decodeUtf8 (statusMessage status))
      , errBody = encode (ErrorResponse code message)
      , errHeaders = [(hContentType, "application/json")]
      }
