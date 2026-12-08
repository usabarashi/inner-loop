{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}

module InnerLoop.Runner
  ( RunnerConfig (..)
  , defaultRunnerConfig
  , defaultPiModel
  , piArguments
  , piArgumentsWithSession
  , RunnerSpawn
  , RunnerTargetBackend (..)
  , RunnerTarget (..)
  , memoizeWait
  , localSpawn
  , localSpawnWithSession
  , RunnerStop
  , localStop
  , Runner
  , runnerConfig
  , RunnerError (..)
  , runnerErrorText
  , newRunner
  , newRunnerWithPersistence
  , launchTask
  , cancelTask
  , cancelAllTasks
  , runnerTasks
  , runnerHasLiveTask
  , appendRunnerLog
  , reapReader
  ) where

import Control.Concurrent (ThreadId, forkFinally, forkIO, killThread, threadDelay)
import Control.Concurrent.MVar (MVar, modifyMVar, newEmptyMVar, newMVar, readMVar, tryPutMVar)
import Control.Concurrent.QSem (QSem, newQSem, signalQSem, waitQSem)
import Control.Concurrent.STM
import Control.Exception (IOException, SomeException, bracket_, catch, finally, mask, onException, try, uninterruptibleMask_)
import Control.Monad (void)
import qualified Data.ByteString as BS
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.List (isPrefixOf)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8With)
import Data.Text.Encoding.Error (lenientDecode)
import Data.Time.Clock (UTCTime, getCurrentTime)
import InnerLoop.Persistence
import InnerLoop.StateMachine (TaskEvent (..))
import InnerLoop.Store
import InnerLoop.Types
import System.Directory (canonicalizePath, createDirectoryIfMissing, doesDirectoryExist)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath (isAbsolute, makeRelative, splitDirectories, (</>))
import System.IO (Handle, hClose, hSetBinaryMode)
import System.IO.Error (isDoesNotExistError, isEOFError)
import System.Posix.Files (setFileMode)
import System.Posix.Signals (sigKILL, sigTERM, signalProcess)
import System.Posix.Types (CPid)
import System.Process
import System.Timeout (timeout)

data RunnerTargetBackend
  = LocalProcess ProcessHandle (Maybe CPid)
  | ContainerProcess String -- ^ Identifier assigned by the container backend.

data RunnerTarget = RunnerTarget
  { runnerTargetId :: String
  , runnerTargetWait :: IO ExitCode
  , runnerTargetBackend :: RunnerTargetBackend
  }

type RunnerSpawn = TaskId -> FilePath -> TaskSpec -> IO (Either String (Maybe Handle, Maybe Handle, RunnerTarget))

type RunnerStop = Int -> RunnerTarget -> IO ()

memoizeWait :: IO ExitCode -> IO (IO ExitCode)
memoizeWait action = do
  cached <- newMVar Nothing
  pure $
    modifyMVar cached $ \value -> case value of
      Just exitCode -> pure (value, exitCode)
      Nothing -> do
        exitCode <- action
        pure (Just exitCode, exitCode)

data RunnerConfig = RunnerConfig
  { runnerSpawn :: RunnerSpawn
  , runnerStop :: RunnerStop
  , runnerMaxConcurrency :: Int
  , runnerDefaultTimeoutSeconds :: Int
  , runnerTermGraceSeconds :: Int
  , runnerLogRoot :: FilePath
  , runnerWorkspaceRoot :: FilePath
  , runnerSessionRoot :: Maybe FilePath
  , runnerResumeSupported :: Bool
  }

data Runner = Runner
  { runnerConfig :: RunnerConfig
  , runnerStore :: TVar Store
  , runnerCancels :: TVar (Map TaskId (TMVar ()))
  , runnerSlots :: QSem
  , runnerLogWriter :: LogWriter
  , runnerPersistence :: Maybe Persistence
  }

data TaskOutcome
  = ProcessExited ExitCode
  | CancelRequested
  | ReaderFailed String

data RunnerError
  = RunnerTaskNotFound TaskId
  | RunnerAttemptMismatch TaskId
  | RunnerAlreadyLaunched TaskId
  | RunnerInvalidWorkingDirectory FilePath String
  | RunnerTaskNotQueued TaskState
  | RunnerTaskNotCancellable AttemptId TaskState
  | RunnerCancelConflict AttemptId TaskState
  | RunnerStoreFailure StoreError
  | RunnerSpawnFailure TaskId String
  deriving stock (Eq, Show)

runnerErrorText :: RunnerError -> Text
runnerErrorText err = case err of
  RunnerTaskNotFound tid -> "task not found: " <> taskIdText tid
  RunnerAttemptMismatch tid -> "attempt mismatch: " <> taskIdText tid
  RunnerAlreadyLaunched tid -> "task is already launched: " <> taskIdText tid
  RunnerInvalidWorkingDirectory path message -> "invalid working directory " <> T.pack path <> ": " <> T.pack message
  RunnerTaskNotQueued state -> "task is not queued: " <> stateToText state
  RunnerTaskNotCancellable _ state -> "task is not cancellable: " <> stateToText state
  RunnerCancelConflict _ state -> "task is not cancellable: " <> stateToText state
  RunnerStoreFailure storeError -> storeErrorText storeError
  RunnerSpawnFailure tid message -> "cannot spawn " <> taskIdText tid <> ": " <> T.pack message

defaultPiModel :: String
defaultPiModel = "opencode-go/deepseek-v4.1-flash"

piArguments :: String -> TaskSpec -> [String]
piArguments defaultModel spec =
  piArgumentsFor defaultModel [] spec

piArgumentsWithSession :: String -> FilePath -> TaskId -> TaskSpec -> [String]
piArgumentsWithSession defaultModel sessionRoot tid spec =
  piArgumentsFor
    defaultModel
    [ "--session-dir"
    , sessionDirectory sessionRoot tid
    , "--session-id"
    , T.unpack (taskIdText tid)
    ]
    spec

piArgumentsFor :: String -> [String] -> TaskSpec -> [String]
piArgumentsFor defaultModel sessionArguments spec =
  let model = maybe defaultModel T.unpack (taskModel spec)
   in ["--mode", "json"] <> sessionArguments <> ["--model", model, "--", T.unpack (taskPrompt spec)]

sessionDirectory :: FilePath -> TaskId -> FilePath
sessionDirectory root tid = root </> T.unpack (taskIdText tid)

allowedEnvironmentKeys :: [String]
allowedEnvironmentKeys =
  [ "PATH"
  , "AGENT_GH_OP_REF"
  , "HOME"
  , "LANG"
  , "LC_ALL"
  , "LC_CTYPE"
  , "TZ"
  , "TMPDIR"
  , "XDG_CONFIG_HOME"
  , "XDG_CACHE_HOME"
  , "XDG_DATA_HOME"
  , "XDG_STATE_HOME"
  , "SSL_CERT_FILE"
  , "SSL_CERT_DIR"
  , "NIX_SSL_CERT_FILE"
  ]

safeEnvironment :: IO [(String, String)]
safeEnvironment = filter safe <$> getEnvironment
  where
    safe (key, value) =
      key `elem` allowedEnvironmentKeys
        && (key /= "AGENT_GH_OP_REF" || "op://" `isPrefixOf` value)

defaultRunnerConfig :: FilePath -> FilePath -> RunnerConfig
defaultRunnerConfig executable workspaceRoot =
  RunnerConfig
    { runnerSpawn = localSpawn executable (piArguments defaultPiModel)
    , runnerStop = localStop
    , runnerMaxConcurrency = 2
    , runnerDefaultTimeoutSeconds = 1800
    , runnerTermGraceSeconds = 2
    , runnerLogRoot = "var/inner-loop"
    , runnerWorkspaceRoot = workspaceRoot
    , runnerSessionRoot = Nothing
    , runnerResumeSupported = False
    }

localSpawn :: FilePath -> (TaskSpec -> [String]) -> RunnerSpawn
localSpawn executable arguments tid cwd spec = do
  environment <- safeEnvironment
  let processSpec =
        (proc executable (arguments spec))
          { cwd = Just cwd
          , std_in = NoStream
          , std_out = CreatePipe
          , std_err = CreatePipe
          , create_group = True
          , env = Just environment
          }
  mask $ \_ -> do
    spawned <- try (createProcess processSpec) :: IO (Either IOException (Maybe Handle, Maybe Handle, Maybe Handle, ProcessHandle))
    case spawned of
      Left exception -> pure (Left (show exception))
      Right (_stdinHandle, Just outHandle, Just errHandle, processHandle) -> do
        let cleanupOnError = cleanupLocalSpawn tid processHandle [_stdinHandle, Just outHandle, Just errHandle]
        (do
           groupId <- getPid processHandle
           wait <- memoizeWait (waitForProcess processHandle)
           pure (Right (Just outHandle, Just errHandle, RunnerTarget (T.unpack (taskIdText tid)) wait (LocalProcess processHandle groupId)))
          )
          `onException` cleanupOnError
      Right (stdinHandle, outHandle, errHandle, processHandle) -> do
        let cleanupOnError = cleanupLocalSpawn tid processHandle [stdinHandle, outHandle, errHandle]
        (do
           mapM_ (maybe (pure ()) (ignoreIOException . hClose)) [stdinHandle, outHandle, errHandle]
           groupId <- getPid processHandle
           wait <- memoizeWait (waitForProcess processHandle)
           pure (Right (Nothing, Nothing, RunnerTarget (T.unpack (taskIdText tid)) wait (LocalProcess processHandle groupId)))
          )
          `onException` cleanupOnError

localSpawnWithSession :: FilePath -> FilePath -> (TaskId -> TaskSpec -> [String]) -> RunnerSpawn
localSpawnWithSession executable sessionRoot arguments tid cwd spec = do
  prepared <- try $ do
    createDirectoryIfMissing True sessionRoot
    let directory = sessionDirectory sessionRoot tid
    createDirectoryIfMissing True directory
    setFileMode directory 0o700
  case prepared of
    Left exception -> pure (Left ("cannot prepare Pi session directory: " <> show (exception :: IOException)))
    Right () -> localSpawn executable (arguments tid) tid cwd spec

cleanupLocalSpawn :: TaskId -> ProcessHandle -> [Maybe Handle] -> IO ()
cleanupLocalSpawn tid processHandle handles =
  uninterruptibleMask_ $
    ( do
        mapM_ (maybe (pure ()) (ignoreIOException . hClose)) handles
        groupIdResult <- try (getPid processHandle) :: IO (Either SomeException (Maybe CPid))
        let groupId = either (const Nothing) id groupIdResult
            target = RunnerTarget (T.unpack (taskIdText tid)) (waitForProcess processHandle) (LocalProcess processHandle groupId)
        localStop 0 target
      )
      `finally` void (waitForProcess processHandle)

newRunner :: RunnerConfig -> TVar Store -> IO Runner
newRunner = newRunnerWithPersistence Nothing

newRunnerWithPersistence :: Maybe Persistence -> RunnerConfig -> TVar Store -> IO Runner
newRunnerWithPersistence persistence config store = do
  cancels <- newTVarIO Map.empty
  slots <- newQSem (max 1 (runnerMaxConcurrency config))
  logWriter <- newLogWriter
  pure
    Runner
      { runnerConfig = config
      , runnerStore = store
      , runnerCancels = cancels
      , runnerSlots = slots
      , runnerLogWriter = logWriter
      , runnerPersistence = persistence
      }

launchTask :: Runner -> TaskId -> AttemptId -> FilePath -> TaskSpec -> IO (Either RunnerError ())
launchTask runner tid aid cwd spec = do
  attempt <- readAttempt runner tid
  case attempt of
    Left err -> pure (Left err)
    Right current
      | attemptId current /= aid -> pure (Left (RunnerAttemptMismatch tid))
      | attemptState current /= Queued -> pure (Left (RunnerTaskNotQueued (attemptState current)))
      | otherwise -> do
          valid <- validateWorkingDirectory (runnerConfig runner) cwd
          case valid of
            Left err -> pure (Left err)
            Right canonicalCwd -> do
              loaded <- loadTaskLogsInto (runnerLogWriter runner) (runnerLogRoot (runnerConfig runner)) tid (runnerStore runner)
              case loaded of
                Left err -> pure (Left (RunnerStoreFailure err))
                Right () -> do
                  cancelVar <- newEmptyTMVarIO
                  registered <-
                    atomically $ do
                      cancels <- readTVar (runnerCancels runner)
                      if Map.member tid cancels
                        then pure False
                        else do
                          writeTVar (runnerCancels runner) (Map.insert tid cancelVar cancels)
                          pure True
                  if registered
                    then do
                      void $ forkFinally (runQueued runner tid aid canonicalCwd spec cancelVar) (\_ -> cleanup runner tid)
                      pure (Right ())
                    else pure (Left (RunnerAlreadyLaunched tid))

cancelTask :: Runner -> TaskId -> IO (Either RunnerError ())
cancelTask runner tid = do
  attempt <- readAttempt runner tid
  case attempt of
    Left err -> pure (Left err)
    Right current -> case attemptState current of
      Queued -> cancelLocally runner tid (attemptId current)
      Starting -> cancelLiveOrLocally runner tid (attemptId current)
      Running -> cancelLiveOrLocally runner tid (attemptId current)
      Cancelling -> cancelLiveOrLocally runner tid (attemptId current)
      state -> pure (Left (RunnerTaskNotCancellable (attemptId current) state))

validateWorkingDirectory :: RunnerConfig -> FilePath -> IO (Either RunnerError FilePath)
validateWorkingDirectory config cwd = do
  exists <- doesDirectoryExist cwd
  if not exists
    then pure (Left (RunnerInvalidWorkingDirectory cwd "directory does not exist"))
    else do
      result <- try $ do
        root <- canonicalizePath (runnerWorkspaceRoot config)
        target <- canonicalizePath cwd
        let relative = makeRelative root target
            escapes = isAbsolute relative || case splitDirectories relative of
              (".." : _) -> True
              _ -> False
        pure (if escapes then Left (RunnerInvalidWorkingDirectory cwd "outside workspace root") else Right target)
      pure $ case result of
        Left exception -> Left (RunnerInvalidWorkingDirectory cwd (show (exception :: SomeException)))
        Right value -> value

runQueued :: Runner -> TaskId -> AttemptId -> FilePath -> TaskSpec -> TMVar () -> IO ()
runQueued runner tid aid cwd spec cancelVar =
  bracket_ (waitQSem (runnerSlots runner)) (signalQSem (runnerSlots runner)) $ do
    attempt <- readAttempt runner tid
    case attempt of
      Right current
        | attemptId current == aid && attemptState current == Queued ->
            runStarted runner tid aid cwd spec cancelVar
      _ -> pure ()

runStarted :: Runner -> TaskId -> AttemptId -> FilePath -> TaskSpec -> TMVar () -> IO ()
runStarted runner tid aid cwd spec cancelVar = do
  now <- getCurrentTime
  dispatched <- applyEvent runner now tid aid Dispatch
  case dispatched of
    Left _ -> pure ()
    Right () -> do
      revalidated <- validateWorkingDirectory (runnerConfig runner) cwd
      case revalidated of
        Left err -> do
          failureTime <- getCurrentTime
          void $ appendLog runner tid failureTime RunnerStream ("runner working directory failed: " <> runnerErrorText err)
          void $ applyEvent runner failureTime tid aid (Fail StartupError)
        Right spawnCwd -> do
          spawned <- runnerSpawn (runnerConfig runner) tid spawnCwd spec
          case spawned of
            Left message -> do
              failureTime <- getCurrentTime
              void $ appendLog runner tid failureTime RunnerStream ("runner spawn failed: " <> T.pack message)
              void $ applyEvent runner failureTime tid aid (Fail StartupError)
            Right (Just outHandle, Just errHandle, target) -> do
              hSetBinaryMode outHandle True
              hSetBinaryMode errHandle True
              outDone <- newEmptyMVar
              errDone <- newEmptyMVar
              failureVar <- newEmptyTMVarIO
              outThread <- forkFinally (readLogs runner tid AgentStream outHandle) (notifyReader failureVar outDone)
              errThread <- forkFinally (readLogs runner tid StderrStream errHandle) (notifyReader failureVar errDone)
              exitVar <- newEmptyTMVarIO
              void $ forkIO $ runnerTargetWait target >>= atomically . putTMVar exitVar
              readyTime <- getCurrentTime
              -- AgentReady is emitted at process start; Pi readiness is not verified.
              ready <- applyEvent runner readyTime tid aid AgentReady
              case ready of
                Left _ -> do
                  runnerStop (runnerConfig runner) (runnerTermGraceSeconds (runnerConfig runner)) target
                  void $ runnerTargetWait target
                  _ <- waitReaders outThread errThread outHandle errHandle outDone errDone
                  state <- currentState runner tid aid
                  case state of
                    Just Cancelling -> do
                      finishTime <- getCurrentTime
                      void $ applyEvent runner finishTime tid aid TeardownComplete
                    Just Starting -> do
                      failureTime <- getCurrentTime
                      void $ applyEvent runner failureTime tid aid (Fail InternalError)
                    _ -> pure ()
                Right () -> do
                  let timeoutMicros = fromIntegral (max 1 (taskTimeout runner spec)) * 1000000
                  outcome <-
                    timeout timeoutMicros $
                      atomically $
                        (ProcessExited <$> takeTMVar exitVar)
                          `orElse` (CancelRequested <$ takeTMVar cancelVar)
                          `orElse` (ReaderFailed <$> takeTMVar failureVar)
                  case outcome of
                    Nothing -> do
                      runnerStop (runnerConfig runner) (runnerTermGraceSeconds (runnerConfig runner)) target
                      void $ runnerTargetWait target
                      _ <- waitReaders outThread errThread outHandle errHandle outDone errDone
                      failureTime <- getCurrentTime
                      void $ applyEvent runner failureTime tid aid (Fail Timeout)
                    Just CancelRequested -> do
                      runnerStop (runnerConfig runner) (runnerTermGraceSeconds (runnerConfig runner)) target
                      void $ runnerTargetWait target
                      _ <- waitReaders outThread errThread outHandle errHandle outDone errDone
                      finishTime <- getCurrentTime
                      void $ applyEvent runner finishTime tid aid TeardownComplete
                    Just (ReaderFailed _) -> do
                      runnerStop (runnerConfig runner) (runnerTermGraceSeconds (runnerConfig runner)) target
                      void $ runnerTargetWait target
                      _ <- waitReaders outThread errThread outHandle errHandle outDone errDone
                      failureTime <- getCurrentTime
                      void $ applyEvent runner failureTime tid aid (Fail InternalError)
                    Just (ProcessExited ExitSuccess) -> do
                      runnerStop (runnerConfig runner) (runnerTermGraceSeconds (runnerConfig runner)) target
                      readers <- waitReaders outThread errThread outHandle errHandle outDone errDone
                      finishTime <- getCurrentTime
                      case readers of
                        Right () -> finishSuccess runner tid aid finishTime 0
                        Left _ -> void $ applyEventWithExit runner finishTime tid aid 0 (Fail InternalError)
                    Just (ProcessExited (ExitFailure code)) -> do
                      runnerStop (runnerConfig runner) (runnerTermGraceSeconds (runnerConfig runner)) target
                      _ <- waitReaders outThread errThread outHandle errHandle outDone errDone
                      finishTime <- getCurrentTime
                      finishFailure runner tid aid finishTime code
            Right (_, _, target) -> do
              runnerStop (runnerConfig runner) (runnerTermGraceSeconds (runnerConfig runner)) target
              void (runnerTargetWait target)
              failureTime <- getCurrentTime
              void $ appendLog runner tid failureTime RunnerStream "runner spawn failed: missing process handles"
              void $ applyEvent runner failureTime tid aid (Fail StartupError)

currentState :: Runner -> TaskId -> AttemptId -> IO (Maybe TaskState)
currentState runner tid aid = do
  attempt <- readAttempt runner tid
  pure $ case attempt of
    Right current | attemptId current == aid -> Just (attemptState current)
    _ -> Nothing

applyEventWithExit :: Runner -> UTCTime -> TaskId -> AttemptId -> Int -> TaskEvent -> IO (Either RunnerError ())
applyEventWithExit runner now tid aid exitCode event = do
  let transition store = do
        withExit <- setAttemptExitCode now tid (Just exitCode) store
        (, tid) <$> applyTaskEventForAttempt now tid aid event withExit
  result <- case runnerPersistence runner of
    Nothing -> atomically $ do
      store <- readTVar (runnerStore runner)
      case transition store of
        Left err -> pure (Left err)
        Right (updated, _) -> writeTVar (runnerStore runner) updated >> pure (Right ())
    Just persistence -> retryMetadata 3 (withMetadata persistence (runnerStore runner) transition)
  pure $ case result of
    Right () -> Right ()
    Left (StoreAttemptNotCurrent _ _) -> Left (RunnerAttemptMismatch tid)
    Left err -> Left (RunnerStoreFailure err)

finishSuccess :: Runner -> TaskId -> AttemptId -> UTCTime -> Int -> IO ()
finishSuccess runner tid aid now exitCode = do
  completed <- applyEventWithExit runner now tid aid exitCode Complete
  case completed of
    Right () -> pure ()
    Left _ -> do
      fallbackTime <- getCurrentTime
      void $ applyEventWithExit runner fallbackTime tid aid exitCode TeardownComplete

finishFailure :: Runner -> TaskId -> AttemptId -> UTCTime -> Int -> IO ()
finishFailure runner tid aid now exitCode = do
  failed <- applyEventWithExit runner now tid aid exitCode (Fail AgentError)
  case failed of
    Right () -> pure ()
    Left _ -> do
      fallbackTime <- getCurrentTime
      void $ applyEventWithExit runner fallbackTime tid aid exitCode TeardownComplete

cancelLocally :: Runner -> TaskId -> AttemptId -> IO (Either RunnerError ())
cancelLocally runner tid aid = do
  now <- getCurrentTime
  first <- applyEvent runner now tid aid RequestCancel
  case first of
    Left err -> pure (Left err)
    Right () -> do
      second <- applyEvent runner now tid aid TeardownComplete
      signalCancel runner tid
      pure second

cancelLiveOrLocally :: Runner -> TaskId -> AttemptId -> IO (Either RunnerError ())
cancelLiveOrLocally runner tid aid = do
  live <- atomically $ Map.member tid <$> readTVar (runnerCancels runner)
  if live
    then requestCancel runner tid aid
    else cancelLocally runner tid aid

requestCancel :: Runner -> TaskId -> AttemptId -> IO (Either RunnerError ())
requestCancel runner tid aid = do
  now <- getCurrentTime
  transitioned <- applyEvent runner now tid aid RequestCancel
  signalCancel runner tid
  pure transitioned

signalCancel :: Runner -> TaskId -> IO ()
signalCancel runner tid =
  atomically $ do
    cancels <- readTVar (runnerCancels runner)
    case Map.lookup tid cancels of
      Nothing -> pure ()
      Just cancelVar -> void (tryPutTMVar cancelVar ())

readAttempt :: Runner -> TaskId -> IO (Either RunnerError Attempt)
readAttempt runner tid =
  atomically $ do
    store <- readTVar (runnerStore runner)
    pure $ case getTask tid store of
      Left err -> Left (RunnerStoreFailure err)
      Right task -> Right (currentAttempt task)

applyEvent :: Runner -> UTCTime -> TaskId -> AttemptId -> TaskEvent -> IO (Either RunnerError ())
applyEvent runner now tid aid event = do
  let transition store = (, tid) <$> applyTaskEventForAttempt now tid aid event store
  result <- case runnerPersistence runner of
    Nothing -> atomically $ do
      store <- readTVar (runnerStore runner)
      case transition store of
        Left err -> pure (Left err)
        Right (updated, _) -> writeTVar (runnerStore runner) updated >> pure (Right ())
    Just persistence -> retryMetadata 3 (withMetadata persistence (runnerStore runner) transition)
  case result of
    Right () -> pure (Right ())
    Left (StoreAttemptNotCurrent _ _) -> pure (Left (RunnerAttemptMismatch tid))
    Left (StoreTransitionError _) | event == RequestCancel || event == TeardownComplete -> do
      attempt <- readAttempt runner tid
      pure $ case attempt of
        Left err -> Left err
        Right current -> Left (RunnerCancelConflict (attemptId current) (attemptState current))
    Left err -> pure (Left (RunnerStoreFailure err))

readLogs :: Runner -> TaskId -> LogStream -> Handle -> IO (Either String ())
readLogs runner tid stream handle = do
  bufferRef <- newIORef BS.empty
  (loop bufferRef `catch` handleIOException) `finally` hClose handle
  where
    loop bufferRef = do
      line <- readBoundedLine handle (maxLogLineChars * 4) bufferRef
      case line of
        Nothing -> pure (Right ())
        Just bytes
          | BS.null bytes -> loop bufferRef
          | otherwise -> do
              now <- getCurrentTime
              appended <- appendLog runner tid now stream (decodeUtf8With lenientDecode bytes)
              case appended of
                Left err -> pure (Left err)
                Right () -> loop bufferRef

    handleIOException :: IOException -> IO (Either String ())
    handleIOException exception
      | isEOFError exception = pure (Right ())
      | otherwise = pure (Left (show exception))

readBoundedLine :: Handle -> Int -> IORef BS.ByteString -> IO (Maybe BS.ByteString)
readBoundedLine handle maxBytes bufferRef = go BS.empty
  where
    go accumulated = do
      buffer <- readIORef bufferRef
      let (line, rest) = BS.break (== 10) buffer
      if not (BS.null rest)
        then do
          writeIORef bufferRef (BS.drop 1 rest)
          pure (Just (BS.take maxBytes (accumulated <> line)))
        else do
          let room = max 0 (maxBytes - BS.length accumulated)
              kept = BS.take room line
              next = accumulated <> kept
          writeIORef bufferRef BS.empty
          chunk <- BS.hGetSome handle 4096
          if BS.null chunk
            then pure (if BS.null next then Nothing else Just next)
            else do
              writeIORef bufferRef chunk
              go next

appendLog :: Runner -> TaskId -> UTCTime -> LogStream -> Text -> IO (Either String ())
appendLog runner tid now stream message = do
  result <-
    appendLogMessageToFile
      (runnerLogWriter runner)
      (taskLogPath (runnerLogRoot (runnerConfig runner)) tid)
      tid
      now
      stream
      InfoLevel
      (T.take maxLogLineChars message)
      (runnerStore runner)
  pure (either (Left . T.unpack . storeErrorText) (const (Right ())) result)

retryMetadata :: Int -> IO (Either StoreError ()) -> IO (Either StoreError ())
retryMetadata attempts action = go attempts
  where
    go 0 = action
    go remaining = do
      result <- action
      case result of
        Left (StorePersistenceError _) | remaining > 1 -> threadDelay 100000 >> go (remaining - 1)
        _ -> pure result

maxLogLineChars :: Int
maxLogLineChars = 65536

appendRunnerLog :: Runner -> TaskId -> UTCTime -> LogStream -> Text -> IO (Either RunnerError ())
appendRunnerLog runner tid now stream message = do
  result <-
    appendLogMessageToFile
      (runnerLogWriter runner)
      (taskLogPath (runnerLogRoot (runnerConfig runner)) tid)
      tid
      now
      stream
      InfoLevel
      (T.take maxLogLineChars message)
      (runnerStore runner)
  pure (either (Left . RunnerStoreFailure) (const (Right ())) result)

runnerTasks :: Runner -> IO [Task]
runnerTasks runner = getTasks <$> readTVarIO (runnerStore runner)

runnerHasLiveTask :: Runner -> TaskId -> IO Bool
runnerHasLiveTask runner tid = atomically $ Map.member tid <$> readTVar (runnerCancels runner)

cancelAllTasks :: Runner -> IO ()
cancelAllTasks runner = do
  tasks <- readTVarIO (runnerStore runner)
  mapM_ (\task -> cancelTask runner (taskId task)) (getTasks tasks)

cleanup :: Runner -> TaskId -> IO ()
cleanup runner tid =
  atomically $ do
    modifyTVar' (runnerCancels runner) (Map.delete tid)

localStop :: RunnerStop
localStop graceSeconds target =
  case runnerTargetBackend target of
    ContainerProcess _ -> ioError (userError "localStop cannot stop a container target")
    LocalProcess processHandle groupId -> case groupId of
      Nothing -> ignoreException (terminateProcess processHandle)
      Just pid -> do
        sent <- try (signalProcess sigTERM (negate pid)) :: IO (Either IOError ())
        case sent of
          Left err | isDoesNotExistError err -> pure ()
          _ -> do
            threadDelay (max 0 graceSeconds * 1000000)
            ignoreException (signalProcess sigKILL (negate pid))


ignoreException :: IO () -> IO ()
ignoreException action = action `catch` \(_ :: SomeException) -> pure ()

ignoreIOException :: IO () -> IO ()
ignoreIOException action = action `catch` \(_ :: IOException) -> pure ()

notifyReader :: TMVar String -> MVar (Either String ()) -> Either SomeException (Either String ()) -> IO ()
notifyReader failureVar done result = do
  let value = either (Left . show) id result
  void (tryPutMVar done value)
  case value of
    Left message -> atomically (void (tryPutTMVar failureVar message))
    Right () -> pure ()

waitReaders :: ThreadId -> ThreadId -> Handle -> Handle -> MVar (Either String ()) -> MVar (Either String ()) -> IO (Either String ())
waitReaders outThread errThread outHandle errHandle outDone errDone = do
  result <- timeout readerTimeoutMicros (collect outDone errDone)
  case result of
    Just value -> pure value
    Nothing -> do
      second <- timeout readerTimeoutMicros (collect outDone errDone)
      case second of
        Just value -> pure value
        Nothing ->
          reapReaders outThread errThread outHandle errHandle outDone errDone
  where
    collect outVar errVar = do
      outResult <- readMVar outVar
      errResult <- readMVar errVar
      pure (outResult >> errResult)

reapReader :: ThreadId -> Handle -> MVar (Either String ()) -> IO (Either String ())
reapReader threadId handle done = do
  ignoreIOException (killThread threadId)
  ignoreIOException (hClose handle)
  readMVar done

reapReaders :: ThreadId -> ThreadId -> Handle -> Handle -> MVar (Either String ()) -> MVar (Either String ()) -> IO (Either String ())
reapReaders outThread errThread outHandle errHandle outDone errDone = do
  outResultVar <- newEmptyMVar
  errResultVar <- newEmptyMVar
  void $ forkFinally (reapReader outThread outHandle outDone) (\result -> void (tryPutMVar outResultVar (either (Left . show) id result)))
  void $ forkFinally (reapReader errThread errHandle errDone) (\result -> void (tryPutMVar errResultVar (either (Left . show) id result)))
  waited <-
    timeout readerCleanupMicros $ do
      outResult <- readMVar outResultVar
      errResult <- readMVar errResultVar
      pure (outResult >> errResult)
  pure (maybe (Left "log reader cleanup timed out") id waited)

readerTimeoutMicros :: Int
readerTimeoutMicros = 2000000

readerCleanupMicros :: Int
readerCleanupMicros = 1000000

taskTimeout :: Runner -> TaskSpec -> Int
taskTimeout runner spec =
  max 1 $
    min maxTaskTimeoutSeconds $
      case taskResources spec >>= resourceTimeoutSeconds of
        Just seconds -> seconds
        Nothing -> runnerDefaultTimeoutSeconds (runnerConfig runner)

maxTaskTimeoutSeconds :: Int
maxTaskTimeoutSeconds = 86400
