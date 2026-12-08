{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE OverloadedStrings #-}

module InnerLoop.Persistence
  ( Persistence
  , PersistenceError (..)
  , persistenceErrorText
  , openPersistence
  , closePersistence
  , loadPersistedStore
  , persistTask
  , withMetadata
  , deletePersistedTask
  , setBeforePublishFailure
  , setAfterCommitFailure
  , startupBlockers
  ) where

import Control.Concurrent.MVar (MVar, newMVar, withMVar)
import Control.Concurrent.STM (TVar, atomically, modifyTVar', newTVarIO, readTVarIO, writeTVar)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Control.Exception (SomeAsyncException, SomeException, fromException, mask, onException, throwIO, try)
import Control.Monad (void, when)
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy as BL
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.List.NonEmpty as NE
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime, defaultTimeLocale, formatTime, parseTimeM)
import InnerLoop.Store
import InnerLoop.Types
import qualified Database.SQLite.Simple as SQLite
import Database.SQLite.Simple.FromRow (FromRow (..), field)
import Database.SQLite.Simple.ToField (ToField (..))
import System.Directory (createDirectoryIfMissing)
import System.FilePath (takeDirectory)

data Persistence = Persistence
  { persistenceConnection :: SQLite.Connection
  , persistenceLock :: MVar ()
  , persistenceBroken :: TVar Bool
  , persistenceBeforePublish :: IORef Bool
  , persistenceAfterCommitFailure :: IORef Bool
  }

data PersistenceError
  = PersistenceOpenError String
  | PersistenceQueryError String
  | PersistenceDecodeError String
  deriving stock (Eq, Show)

persistenceErrorText :: PersistenceError -> Text
persistenceErrorText err = case err of
  PersistenceOpenError message -> "cannot open database: " <> T.pack message
  PersistenceQueryError message -> "database error: " <> T.pack message
  PersistenceDecodeError message -> "invalid persisted metadata: " <> T.pack message

openPersistence :: FilePath -> IO (Either PersistenceError Persistence)
openPersistence path = do
  result <- try $ do
    createDirectoryIfMissing True (takeDirectory path)
    connection <- SQLite.open path
    SQLite.execute_ connection "PRAGMA foreign_keys = ON"
    ensureSchema connection
    lock <- newMVar ()
    broken <- newTVarIO False
    beforePublish <- newIORef False
    afterCommitFailure <- newIORef False
    pure (Persistence connection lock broken beforePublish afterCommitFailure)
  pure $ case result of
    Left exception -> Left (PersistenceOpenError (show (exception :: SomeException)))
    Right value -> Right value

closePersistence :: Persistence -> IO ()
closePersistence = SQLite.close . persistenceConnection

ensureSchema :: SQLite.Connection -> IO ()
ensureSchema connection =
  withTransactionSafe connection $ do
    SQLite.execute_
      connection
      "CREATE TABLE IF NOT EXISTS schema_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)"
    SQLite.execute_
      connection
      "CREATE TABLE IF NOT EXISTS tasks (\
      \ task_id TEXT PRIMARY KEY,\
      \ prompt TEXT NOT NULL,\
      \ repository_id TEXT,\
      \ model TEXT,\
      \ resources_json TEXT,\
      \ client_label TEXT NOT NULL,\
      \ created_at TEXT NOT NULL\
      \)"
    SQLite.execute_
      connection
      "CREATE TABLE IF NOT EXISTS attempts (\
      \ attempt_id TEXT PRIMARY KEY,\
      \ task_id TEXT NOT NULL REFERENCES tasks(task_id) ON DELETE CASCADE,\
      \ ordinal INTEGER NOT NULL,\
      \ state TEXT NOT NULL,\
      \ step TEXT,\
      \ created_at TEXT NOT NULL,\
      \ updated_at TEXT NOT NULL,\
      \ started_at TEXT,\
      \ finished_at TEXT,\
      \ reason TEXT,\
      \ exit_code INTEGER,\
      \ changed_files_json TEXT NOT NULL,\
      \ UNIQUE(task_id, ordinal)\
      \)"
    SQLite.execute_
      connection
      "CREATE INDEX IF NOT EXISTS attempts_task_idx ON attempts(task_id, ordinal)"
    SQLite.execute_
      connection
      "INSERT OR IGNORE INTO schema_meta(key, value) VALUES ('schema_version', '1')"
    versions <- SQLite.query_ connection "SELECT value FROM schema_meta WHERE key = 'schema_version'"
    case versions of
      [SQLite.Only version] | version == ("1" :: Text) -> pure ()
      _ -> fail "unsupported database schema version"

loadPersistedStore :: Persistence -> IO (Either PersistenceError Store)
loadPersistedStore persistence =
  withMVar (persistenceLock persistence) $ \_ -> loadStoreUnlocked persistence

loadStoreUnlocked :: Persistence -> IO (Either PersistenceError Store)
loadStoreUnlocked persistence = do
  result <- trySync $ do
    taskRows <- SQLite.query_ (persistenceConnection persistence) selectTasks
    attemptRows <- SQLite.query_ (persistenceConnection persistence) selectAttempts
    let attemptsByTask :: Map.Map Text [AttemptRow]
        attemptsByTask =
          Map.fromListWith (flip (<>))
            [ (rowAttemptTaskId attemptRow, [attemptRow])
            | attemptRow <- attemptRows
            ]
    case traverse (decodeTask attemptsByTask) taskRows of
      Left err -> pure (Left err)
      Right tasks -> pure (Right (foldr insertIntoEmpty emptyStore tasks))
  pure $ case result of
    Left exception -> Left (PersistenceQueryError (show exception))
    Right (Left err) -> Left err
    Right (Right store) -> Right store
  where
    insertIntoEmpty task store =
      case insertTask task store of
        Right updated -> updated
        Left _ -> store

selectTasks :: SQLite.Query
selectTasks =
  "SELECT task_id, prompt, repository_id, model, resources_json, client_label, created_at \
  \FROM tasks ORDER BY created_at, task_id"

selectAttempts :: SQLite.Query
selectAttempts =
  "SELECT task_id, attempt_id, ordinal, state, step, created_at, updated_at, \
  \started_at, finished_at, reason, exit_code, changed_files_json \
  \FROM attempts ORDER BY task_id, ordinal"

data TaskRow = TaskRow
  { rowTaskId :: Text
  , rowPrompt :: Text
  , rowRepository :: Maybe Text
  , rowModel :: Maybe Text
  , rowResources :: Maybe Text
  , rowClient :: Text
  , rowCreatedAt :: Text
  }

instance FromRow TaskRow where
  fromRow =
    TaskRow
      <$> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field

data AttemptRow = AttemptRow
  { rowAttemptTaskId :: Text
  , rowAttemptId :: Text
  , rowOrdinal :: Int
  , rowState :: Text
  , rowStep :: Maybe Text
  , rowAttemptCreatedAt :: Text
  , rowAttemptUpdatedAt :: Text
  , rowAttemptStartedAt :: Maybe Text
  , rowAttemptFinishedAt :: Maybe Text
  , rowReason :: Maybe Text
  , rowExitCode :: Maybe Int
  , rowChangedFiles :: Text
  }

instance FromRow AttemptRow where
  fromRow =
    AttemptRow
      <$> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field

decodeTask :: Map.Map Text [AttemptRow] -> TaskRow -> Either PersistenceError Task
decodeTask attemptsByTask row = do
  taskIdValue <- either (Left . PersistenceDecodeError . T.unpack . taskErrorText) Right (mkTaskId (rowTaskId row))
  clientValue <- either (Left . PersistenceDecodeError . T.unpack . taskErrorText) Right (mkClientLabel (rowClient row))
  createdAt <- decodeTime "tasks.created_at" (rowCreatedAt row)
  resources <- traverse (decodeJson "tasks.resources_json") (rowResources row)
  attemptRows <- sortAttempts (Map.findWithDefault [] (rowTaskId row) attemptsByTask)
  attempts <- traverse decodeAttempt attemptRows
  case attempts of
    [] -> Left (PersistenceDecodeError ("task has no attempts: " <> T.unpack (rowTaskId row)))
    first : rest ->
      Right
        Task
          { taskId = taskIdValue
          , taskSpec =
              TaskSpec
                { taskPrompt = rowPrompt row
                , taskRepository = rowRepository row
                , taskModel = rowModel row
                , taskResources = resources
                }
          , taskClient = clientValue
          , taskCreatedAt = createdAt
          , taskAttempts = first :| rest
          }

decodeAttempt :: AttemptRow -> Either PersistenceError Attempt
decodeAttempt row = do
  attemptIdValue <- either (Left . PersistenceDecodeError . T.unpack . taskErrorText) Right (mkAttemptId (rowAttemptId row))
  state <- maybe (Left (PersistenceDecodeError ("unknown attempt state: " <> T.unpack (rowState row)))) Right (parseState (rowState row))
  reason <- case rowReason row of
    Nothing -> pure Nothing
    Just raw ->
      case parseFailureReason raw of
        Nothing -> Left (PersistenceDecodeError ("unknown failure reason: " <> T.unpack raw))
        Just parsed -> pure (Just parsed)
  created <- decodeTime "attempts.created_at" (rowAttemptCreatedAt row)
  updated <- decodeTime "attempts.updated_at" (rowAttemptUpdatedAt row)
  started <- traverse (decodeTime "attempts.started_at") (rowAttemptStartedAt row)
  finished <- traverse (decodeTime "attempts.finished_at") (rowAttemptFinishedAt row)
  changedFiles <- decodeJson "attempts.changed_files_json" (rowChangedFiles row)
  pure
    Attempt
      { attemptId = attemptIdValue
      , attemptState = state
      , attemptStep = rowStep row
      , attemptCreatedAt = created
      , attemptUpdatedAt = updated
      , attemptStartedAt = started
      , attemptFinishedAt = finished
      , attemptReason = reason
      , attemptExitCode = rowExitCode row
      , attemptChangedFiles = changedFiles
      }

sortAttempts :: [AttemptRow] -> Either PersistenceError [AttemptRow]
sortAttempts rows =
  let ordered = map snd (Map.toAscList (Map.fromList [(rowOrdinal row, row) | row <- rows]))
   in if length ordered == length rows
        then Right ordered
        else Left (PersistenceDecodeError "duplicate attempt ordinal")

setBeforePublishFailure :: Persistence -> Bool -> IO ()
setBeforePublishFailure persistence enabled =
  writeIORef (persistenceBeforePublish persistence) enabled

setAfterCommitFailure :: Persistence -> Bool -> IO ()
setAfterCommitFailure persistence enabled =
  writeIORef (persistenceAfterCommitFailure persistence) enabled

persistTask :: Persistence -> Task -> IO (Either PersistenceError ())
persistTask persistence task =
  withMVar (persistenceLock persistence) $ \_ -> do
    broken <- readTVarIO (persistenceBroken persistence)
    if broken
      then pure (Left (PersistenceQueryError "metadata persistence is unavailable after an interrupted commit; restart the API"))
      else persistTaskUnlocked persistence task

persistTaskUnlocked :: Persistence -> Task -> IO (Either PersistenceError ())
persistTaskUnlocked persistence task = do
  result <- trySync $
    withTransactionSafe (persistenceConnection persistence) $ do
      SQLite.execute
        (persistenceConnection persistence)
        "INSERT INTO tasks(task_id, prompt, repository_id, model, resources_json, client_label, created_at) \
        \VALUES (?, ?, ?, ?, ?, ?, ?) \
        \ON CONFLICT(task_id) DO UPDATE SET \
        \prompt = excluded.prompt, repository_id = excluded.repository_id, model = excluded.model, \
        \resources_json = excluded.resources_json, client_label = excluded.client_label, \
        \created_at = excluded.created_at"
        ( taskIdText (taskId task)
        , taskPrompt (taskSpec task)
        , taskRepository (taskSpec task)
        , taskModel (taskSpec task)
        , encodeMaybeJson (taskResources (taskSpec task))
        , clientLabelText (taskClient task)
        , encodeTime (taskCreatedAt task)
        )
      SQLite.execute
        (persistenceConnection persistence)
        "DELETE FROM attempts WHERE task_id = ?"
        (SQLite.Only (taskIdText (taskId task)))
      mapM_ (insertAttempt persistence (taskId task)) (zip [0 ..] (NE.toList (taskAttempts task)))
  case result of
    Left exception -> pure (Left (PersistenceQueryError (show exception)))
    Right () -> do
      injected <- readIORef (persistenceAfterCommitFailure persistence)
      if injected
        then pure (Left (PersistenceQueryError "injected uncertain commit"))
        else pure (Right ())

data AttemptWrite = AttemptWrite
  { writeTaskId :: Text
  , writeAttemptId :: Text
  , writeOrdinal :: Int
  , writeState :: Text
  , writeStep :: Maybe Text
  , writeCreatedAt :: Text
  , writeUpdatedAt :: Text
  , writeStartedAt :: Maybe Text
  , writeFinishedAt :: Maybe Text
  , writeReason :: Maybe Text
  , writeExitCode :: Maybe Int
  , writeChangedFiles :: Text
  }

instance SQLite.ToRow AttemptWrite where
  toRow row =
    [ toField (writeTaskId row)
    , toField (writeAttemptId row)
    , toField (writeOrdinal row)
    , toField (writeState row)
    , toField (writeStep row)
    , toField (writeCreatedAt row)
    , toField (writeUpdatedAt row)
    , toField (writeStartedAt row)
    , toField (writeFinishedAt row)
    , toField (writeReason row)
    , toField (writeExitCode row)
    , toField (writeChangedFiles row)
    ]

insertAttempt :: Persistence -> TaskId -> (Int, Attempt) -> IO ()
insertAttempt persistence tid (ordinal, attempt) =
  SQLite.execute
    (persistenceConnection persistence)
    "INSERT INTO attempts(\
    \task_id, attempt_id, ordinal, state, step, created_at, updated_at, started_at, finished_at, \
    \reason, exit_code, changed_files_json) \
    \VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
    ( AttemptWrite
        { writeTaskId = taskIdText tid
        , writeAttemptId = attemptIdText (attemptId attempt)
        , writeOrdinal = ordinal
        , writeState = stateToText (attemptState attempt)
        , writeStep = attemptStep attempt
        , writeCreatedAt = encodeTime (attemptCreatedAt attempt)
        , writeUpdatedAt = encodeTime (attemptUpdatedAt attempt)
        , writeStartedAt = fmap encodeTime (attemptStartedAt attempt)
        , writeFinishedAt = fmap encodeTime (attemptFinishedAt attempt)
        , writeReason = fmap failureReasonToText (attemptReason attempt)
        , writeExitCode = attemptExitCode attempt
        , writeChangedFiles = encodeJson (attemptChangedFiles attempt)
        }
    )

withMetadata :: Persistence -> TVar Store -> (Store -> Either StoreError (Store, TaskId)) -> IO (Either StoreError ())
withMetadata persistence storeVar transition =
  withMVar (persistenceLock persistence) $ \_ -> mask $ \restore -> do
    broken <- readTVarIO (persistenceBroken persistence)
    if broken
      then pure (Left (StorePersistenceError "metadata persistence is unavailable after an interrupted commit; restart the API"))
      else do
        current <- readTVarIO storeVar
        case transition current of
          Left err -> pure (Left err)
          Right (next, tid) ->
            case getTask tid next of
              Left err -> pure (Left err)
              Right task -> do
                let reconcile = do
                      atomically $ writeTVar (persistenceBroken persistence) True
                      loaded <- loadStoreUnlocked persistence
                      case loaded of
                        Left _ -> pure Nothing
                        Right store -> do
                          atomically $ modifyTVar' storeVar (replaceTaskMap store)
                          atomically $ writeTVar (persistenceBroken persistence) False
                          pure (Just (getTask (taskId task) store == Right task))
                persisted <- restore
                  (do
                    result <- persistTaskUnlocked persistence task
                    case result of
                      Left err -> pure (Left err)
                      Right () -> do
                        injected <- readIORef (persistenceBeforePublish persistence)
                        when injected (throwIO (userError "injected failure before metadata publication"))
                        pure (Right ())
                  )
                  `onException` void reconcile
                case persisted of
                  Left err -> do
                    reconciled <- reconcile
                    case reconciled of
                      Just True -> pure (Right ())
                      _ -> pure (Left (StorePersistenceError (persistenceErrorText err)))
                  Right () -> do
                    atomically $ modifyTVar' storeVar (publishTask task)
                    pure (Right ())

deletePersistedTask :: Persistence -> TVar Store -> TaskId -> IO (Either StoreError ())
deletePersistedTask persistence storeVar tid =
  withMVar (persistenceLock persistence) $ \_ -> do
    broken <- readTVarIO (persistenceBroken persistence)
    if broken
      then pure (Left (StorePersistenceError "metadata persistence is unavailable after an interrupted commit; restart the API"))
      else do
        current <- readTVarIO storeVar
        case deleteTask tid current of
          Left err -> pure (Left err)
          Right _ -> do
            result <-
              trySync $
                withTransactionSafe (persistenceConnection persistence) $
                  SQLite.execute
                    (persistenceConnection persistence)
                    "DELETE FROM tasks WHERE task_id = ?"
                    (SQLite.Only (taskIdText tid))
            case result of
              Left exception -> pure (Left (StorePersistenceError ("metadata persistence failed: " <> T.pack (show exception))))
              Right () -> do
                atomically $ modifyTVar' storeVar (\store -> either (const store) id (deleteTask tid store))
                pure (Right ())

startupBlockers :: Store -> [(TaskId, AttemptId, TaskState)]
startupBlockers store =
  [ (taskId task, attemptId attempt, attemptState attempt)
  | task <- getTasks store
  , let attempt = currentAttempt task
  , not (isTerminal (attemptState attempt))
  ]

withTransactionSafe :: SQLite.Connection -> IO a -> IO a
withTransactionSafe connection action =
  mask $ \restore -> do
    SQLite.execute_ connection "BEGIN IMMEDIATE"
    result <- restore action `onException` rollback
    committed <- try (SQLite.execute_ connection "COMMIT") :: IO (Either SomeException ())
    case committed of
      Right () -> pure result
      Left exception -> do
        rollback
        throwIO exception
  where
    rollback =
      void (try (SQLite.execute_ connection "ROLLBACK") :: IO (Either SomeException ()))

trySync :: IO a -> IO (Either SomeException a)
trySync action = do
  result <- try action
  case result of
    Left exception
      | Just async <- fromException exception -> throwIO (async :: SomeAsyncException)
    _ -> pure result

encodeTime :: UTCTime -> Text
encodeTime = T.pack . formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%QZ"

decodeTime :: String -> Text -> Either PersistenceError UTCTime
decodeTime fieldName value =
  case parseTimeM True defaultTimeLocale "%Y-%m-%dT%H:%M:%S%QZ" (T.unpack value) of
    Just timestamp -> Right timestamp
    Nothing -> Left (PersistenceDecodeError ("invalid timestamp in " <> fieldName <> ": " <> T.unpack value))

encodeMaybeJson :: Aeson.ToJSON a => Maybe a -> Maybe Text
encodeMaybeJson = fmap encodeJson

encodeJson :: Aeson.ToJSON a => a -> Text
encodeJson = TE.decodeUtf8 . BL.toStrict . Aeson.encode

decodeJson :: Aeson.FromJSON a => String -> Text -> Either PersistenceError a
decodeJson fieldName value =
  case Aeson.eitherDecodeStrict' (TE.encodeUtf8 value) of
    Left message -> Left (PersistenceDecodeError ("invalid JSON in " <> fieldName <> ": " <> message))
    Right parsed -> Right parsed
