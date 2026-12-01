{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}
{-# LANGUAGE TypeOperators #-}

module InnerLoop.API
  ( API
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
import Data.IORef (IORef, atomicModifyIORef', newIORef)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Time.Clock (getCurrentTime)
import Data.Time.Clock.POSIX (getPOSIXTime)
import InnerLoop.Runner
import InnerLoop.StateMachine (TaskEvent (..))
import InnerLoop.Store
import InnerLoop.Types
import Network.HTTP.Types (hContentType)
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
  { errorCode :: Int
  , errorMessage :: Text
  }
  deriving stock (Eq, Show)

instance ToJSON ErrorResponse where
  toJSON response =
    object
      [ "error" .= object ["code" .= errorCode response, "message" .= errorMessage response]
      ]

data AppEnv = AppEnv
  { envStore :: TVar Store
  , envRunner :: Runner
  , envWorkspaceRoot :: FilePath
  , envIdCounter :: IORef Int
  }

newAppEnv :: TVar Store -> Runner -> FilePath -> IO AppEnv
newAppEnv store runner workspaceRoot =
  AppEnv store runner workspaceRoot <$> newIORef 0

apiApp :: AppEnv -> Application
apiApp env = serve (Proxy @API) (apiServer env)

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
      Left err -> throwApiError 400 (taskErrorText err)
      Right label -> pure label
  when (T.null (T.strip (startPrompt request))) $
    throwApiError 400 "prompt must not be empty"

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
    Left err -> throwApiError 500 (storeErrorText err)
    Right () -> pure ()

  launched <- liftIO $ launchTask (envRunner env) tid aid (envWorkspaceRoot env) spec
  case launched of
    Right () -> pure (StartTaskResponse tid)
    Left err -> do
      failedAt <- liftIO getCurrentTime
      liftIO $
        atomically $
          modifyTVar' (envStore env) $ \store ->
            either (const store) id (applyTaskEvent failedAt tid (Fail StartupError) store)
      throwApiError 500 (runnerErrorText err)

statusHandler :: AppEnv -> Text -> Handler TaskStatus
statusHandler env rawTaskId = do
  tid <- parseTaskId rawTaskId
  task <- liftIO $ atomically $ getTask tid <$> readTVar (envStore env)
  case task of
    Left _ -> throwApiError 404 "task not found"
    Right taskValue -> do
      logs <- liftIO $ atomically $ logsFor tid <$> readTVar (envStore env)
      case logs of
        Left err -> throwApiError 500 (storeErrorText err)
        Right entries -> pure (taskStatus taskValue (recentLogs entries))

cancelHandler :: AppEnv -> Text -> Handler CancelTaskResponse
cancelHandler env rawTaskId = do
  tid <- parseTaskId rawTaskId
  result <- liftIO $ cancelTask (envRunner env) tid
  case result of
    Left (RunnerTaskNotFound _) -> throwApiError 404 "task not found"
    Left (RunnerTaskNotCancellable _) -> throwApiError 409 "task is not cancellable"
    Left err -> throwApiError 500 (runnerErrorText err)
    Right () -> do
      task <- liftIO $ atomically $ getTask tid <$> readTVar (envStore env)
      case task of
        Left err -> throwApiError 500 (storeErrorText err)
        Right taskValue -> pure (CancelTaskResponse tid (attemptId (currentAttempt taskValue)) (attemptState (currentAttempt taskValue)))

logsHandler :: AppEnv -> Text -> Maybe Int -> Maybe Int -> Handler LogsResponse
logsHandler env rawTaskId since limit = do
  tid <- parseTaskId rawTaskId
  entries <- liftIO $ atomically $ logsSince tid since <$> readTVar (envStore env)
  case entries of
    Left (StoreTaskNotFound _) -> throwApiError 404 "task not found"
    Left err -> throwApiError 500 (storeErrorText err)
    Right values -> do
      let capped = max 0 (min 1000 (maybe 100 id limit))
          page = take capped values
          cursor = if length values > capped then logSeq <$> lastMay page else Nothing
      pure (LogsResponse page cursor)

parseTaskId :: Text -> Handler TaskId
parseTaskId raw =
  case mkTaskId raw of
    Left err -> throwApiError 400 (taskErrorText err)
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

throwApiError :: Int -> Text -> Handler a
throwApiError status message =
  throwError
    err400
      { errHTTPCode = status
      , errBody = encode (ErrorResponse status message)
      , errHeaders = [(hContentType, "application/json")]
      }
