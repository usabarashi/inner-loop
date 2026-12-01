{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.STM (atomically, modifyTVar', newTVarIO)
import Data.Aeson (FromJSON (..), Value (Object, String), eitherDecode, encode, object, (.=))
import qualified Data.Aeson.KeyMap as KM
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as BL
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import InnerLoop.API
import InnerLoop.Runner
import InnerLoop.Store (appendLogMessage, emptyStore)
import InnerLoop.Types
import Network.HTTP.Types (accepted202, badRequest400, conflict409, hContentType, methodGet, methodPost, notFound404, ok200, hHost, status413, statusMessage)
import Network.Wai (Request (..))
import Network.Wai.Test
import System.Directory (createDirectoryIfMissing)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (setFileMode)
import Data.Time.Clock (getCurrentTime)
import Test.Hspec

main :: IO ()
testPort :: Int
testPort = 8080

testHost :: BS.ByteString
testHost = "127.0.0.1:8080"

main = hspec spec

spec :: Spec
spec = describe "HTTP API" $ do
  it "reports health" $ withApi $ \env -> do
    response <- getPath env "/healthz"
    simpleStatus response `shouldBe` ok200
    eitherDecode (simpleBody response) `shouldBe` Right (Health "ok")

  it "rejects an empty prompt" $ withApi $ \env -> do
    response <- startTask env (object ["prompt" .= ("" :: Text)])
    simpleStatus response `shouldBe` badRequest400

  it "rejects an invalid model" $ withApi $ \env -> do
    response <- startTask env (object ["prompt" .= ("hello" :: Text), "model" .= ("-bad" :: Text)])
    simpleStatus response `shouldBe` badRequest400
    errorBody <- decodeBody response
    errorCode errorBody `shouldBe` "invalid_request"

  it "rejects a non-positive timeout" $ withApi $ \env -> do
    response <- startTask env (object ["prompt" .= ("hello" :: Text), "resources" .= object ["timeout_seconds" .= (-1 :: Int)]])
    simpleStatus response `shouldBe` badRequest400

  it "starts a task and returns terminal status" $ withApi $ \env -> do
    response <- startTask env (object ["prompt" .= ("hello" :: Text)])
    simpleStatus response `shouldBe` accepted202
    StartTaskResponse tid <- decodeBody response
    state <- waitForTerminal env tid
    state `shouldBe` "succeeded"

  it "returns 409 when cancelling a terminal task" $ withApi $ \env -> do
    response <- startTask env (object ["prompt" .= ("hello" :: Text)])
    StartTaskResponse tid <- decodeBody response
    _ <- waitForTerminal env tid
    cancelResponse <- postPath env ("/v1/tasks/" <> taskIdText tid <> "/cancel") (object [])
    simpleStatus cancelResponse `shouldBe` conflict409
    statusMessage (simpleStatus cancelResponse) `shouldBe` "Conflict"
    errorBody <- decodeBody cancelResponse
    errorCode errorBody `shouldBe` "task_not_cancellable"

  it "records the client label" $ withApi $ \env -> do
    response <- startTaskWithClient env "codex" (object ["prompt" .= ("hello" :: Text)])
    StartTaskResponse tid <- decodeBody response
    state <- waitForTerminal env tid
    state `shouldBe` "succeeded"
    status <- getTaskStatus env tid
    clientLabel status `shouldBe` Just "codex"
    logs <- getLogs env tid
    LogsResponse entries _ <- decodeBody logs
    map logMessage entries `shouldSatisfy` any (T.isInfixOf "client=codex")

  it "returns 404 for an unknown task" $ withApi $ \env -> do
    response <- getPath env "/v1/tasks/task-unknown"
    simpleStatus response `shouldBe` notFound404
    errorBody <- decodeBody response
    errorCode errorBody `shouldBe` "task_not_found"
    statusMessage (simpleStatus response) `shouldBe` "Not Found"

  it "returns 404 when cancelling an unknown task" $ withApi $ \env -> do
    response <- postPath env "/v1/tasks/task-unknown/cancel" (object [])
    simpleStatus response `shouldBe` notFound404
    errorBody <- decodeBody response
    errorCode errorBody `shouldBe` "task_not_found"

  it "returns 404 when reading logs for an unknown task" $ withApi $ \env -> do
    response <- getPath env "/v1/tasks/task-unknown/logs"
    simpleStatus response `shouldBe` notFound404
    errorBody <- decodeBody response
    errorCode errorBody `shouldBe` "task_not_found"

  it "rejects an invalid Host header" $ withApi $ \env -> do
    response <- getPathWithHost env "/healthz" "attacker.example:8080"
    simpleStatus response `shouldBe` badRequest400
    errorBody <- decodeBody response
    errorCode errorBody `shouldBe` "invalid_host"

  it "returns 200 when cancelling a queued task" $ withApi $ \env -> do
    first <- startTask env (object ["prompt" .= ("slow" :: Text)])
    StartTaskResponse firstId <- decodeBody first
    _ <- waitForState env firstId "running"
    second <- startTask env (object ["prompt" .= ("slow" :: Text)])
    StartTaskResponse secondId <- decodeBody second
    cancelResponse <- postPath env ("/v1/tasks/" <> taskIdText secondId <> "/cancel") (object [])
    simpleStatus cancelResponse `shouldBe` ok200
    state <- waitForTerminal env secondId
    state `shouldBe` "cancelled"
    _ <- postPath env ("/v1/tasks/" <> taskIdText firstId <> "/cancel") (object [])
    pure ()

  it "rejects an oversized request body" $ withApi $ \env -> do
    response <- startTask env (object ["prompt" .= T.replicate 300000 "x"])
    simpleStatus response `shouldBe` status413
    errorBody <- decodeBody response
    errorCode errorBody `shouldBe` "payload_too_large"

  it "returns recent logs" $ withApi $ \env -> do
    response <- startTask env (object ["prompt" .= ("hello" :: Text)])
    StartTaskResponse tid <- decodeBody response
    _ <- waitForTerminal env tid
    logs <- getLogs env tid
    simpleStatus logs `shouldBe` ok200

  it "rejects an out-of-range log limit" $ withApi $ \env -> do
    started <- startTask env (object ["prompt" .= ("hello" :: Text)])
    StartTaskResponse tid <- decodeBody started
    response <- getLogsPage env tid 0 0
    simpleStatus response `shouldBe` badRequest400

  it "rejects a cursor older than retained logs" $ withApi $ \env -> do
    response <- startTask env (object ["prompt" .= ("hello" :: Text)])
    StartTaskResponse tid <- decodeBody response
    now <- getCurrentTime
    atomically $ modifyTVar' (envStore env) $ \store ->
      case appendLogMessage tid now RunnerStream InfoLevel "retained" store of
        Right (_, updated) -> updated
        Left _ -> store
    atomically $ modifyTVar' (envStore env) $ \store ->
      foldl
        (\current _ ->
           case appendLogMessage tid now RunnerStream InfoLevel "entry" current of
             Right (_, updated) -> updated
             Left _ -> current)
        store
        [1 .. 10000 :: Int]
    oldPage <- getLogsPage env tid 0 10
    simpleStatus oldPage `shouldBe` badRequest400
    errorBody <- decodeBody oldPage
    errorCode errorBody `shouldBe` "log_cursor_too_old"

  it "paginates logs without gaps or duplicates" $ withApi $ \env -> do
    response <- startTask env (object ["prompt" .= ("hello" :: Text)])
    StartTaskResponse tid <- decodeBody response
    _ <- waitForTerminal env tid
    referencePage <- getLogsPage env tid 0 1000
    reference <- decodeBody referencePage
    let expected = logsEntries reference
    length expected `shouldSatisfy` (>= 2)
    logsNextCursor reference `shouldBe` logSeq (last expected)
    paginated <- collectLogPages env tid 0 1 []
    map logSeq paginated `shouldBe` map logSeq expected

  it "cancels a running task" $ withApi $ \env -> do
    response <- startTask env (object ["prompt" .= ("slow" :: Text)])
    StartTaskResponse tid <- decodeBody response
    _ <- waitForState env tid "running"
    cancelResponse <- postPath env ("/v1/tasks/" <> taskIdText tid <> "/cancel") (object [])
    simpleStatus cancelResponse `shouldBe` accepted202
    state <- waitForTerminal env tid
    state `shouldBe` "cancelled"

withApi :: (AppEnv -> IO a) -> IO a
withApi action =
  withSystemTempDirectory "inner-loop-api" $ \directory -> do
    let piPath = directory </> "pi"
        workspace = directory </> "workspace"
    createDirectoryIfMissing True workspace
    writeFile piPath "#!/bin/sh\ncat >/dev/null\ncase \"$*\" in\n  *slow*) exec sleep 30 ;;\n  *) exit 0 ;;\nesac\n"
    setFileMode piPath 0o755
    store <- newTVarIO emptyStore
    runner <- newRunner ((defaultRunnerConfig piPath workspace) {runnerLogRoot = directory </> "logs", runnerMaxConcurrency = 1}) store
    env <- newAppEnv store runner workspace (ApiConfig testPort [])
    action env

startTask :: AppEnv -> Value -> IO SResponse
startTask env = startTaskWithClient env "test"

startTaskWithClient :: AppEnv -> Text -> Value -> IO SResponse
startTaskWithClient env client body =
  runSession
    ( srequest
        ( SRequest
            defaultRequest
              { requestMethod = methodPost
              , rawPathInfo = "/v1/tasks"
              , pathInfo = ["v1", "tasks"]
              , requestHeaders = [(hHost, testHost), (hContentType, "application/json"), ("X-Inner-Loop-Client", TE.encodeUtf8 client)]
              }
            (encode body)
        )
    )
    (apiApp env)

getPathWithHost :: AppEnv -> BS.ByteString -> BS.ByteString -> IO SResponse
getPathWithHost env path host =
  runSession
    ( request
        defaultRequest
          { requestMethod = methodGet
          , rawPathInfo = path
          , pathInfo = pathInfoOf path
          , requestHeaders = [(hHost, host)]
          }
    )
    (apiApp env)

getPath :: AppEnv -> BS.ByteString -> IO SResponse
getPath env path =
  runSession
    (request defaultRequest {requestMethod = methodGet, rawPathInfo = path, pathInfo = pathInfoOf path, requestHeaders = [(hHost, testHost)]})
    (apiApp env)

postPath :: AppEnv -> Text -> Value -> IO SResponse
postPath env path body =
  runSession
    ( srequest
        ( SRequest
            defaultRequest
              { requestMethod = methodPost
              , rawPathInfo = TE.encodeUtf8 path
              , pathInfo = pathInfoOf (TE.encodeUtf8 path)
              , requestHeaders = [(hHost, testHost), (hContentType, "application/json")]
              }
            (encode body)
        )
    )
    (apiApp env)

pathInfoOf :: BS.ByteString -> [Text]
pathInfoOf = T.splitOn "/" . TE.decodeUtf8 . BS.drop 1

decodeBody :: FromJSON a => SResponse -> IO a
decodeBody response =
  case eitherDecode (simpleBody response) of
    Left err -> expectationFailure err >> error "unreachable"
    Right value -> pure value

waitForState :: AppEnv -> TaskId -> Text -> IO Text
waitForState env tid expected = go (100 :: Int)
  where
    go 0 = expectationFailure ("timed out waiting for state " <> T.unpack expected) >> pure ""
    go attempts = do
      response <- getPath env ("/v1/tasks/" <> TE.encodeUtf8 (taskIdText tid))
      let state = stateOf (simpleBody response)
      if state == Just expected
        then pure expected
        else threadDelay 50000 >> go (attempts - 1)

waitForTerminal :: AppEnv -> TaskId -> IO Text
waitForTerminal env tid = go (100 :: Int)
  where
    go 0 = expectationFailure "timed out waiting for terminal state" >> pure ""
    go attempts = do
      response <- getPath env ("/v1/tasks/" <> TE.encodeUtf8 (taskIdText tid))
      let state = stateOf (simpleBody response)
      if state `elem` map Just ["succeeded", "failed", "cancelled", "interrupted"]
        then pure (maybe "" id state)
        else threadDelay 50000 >> go (attempts - 1)

getTaskStatus :: AppEnv -> TaskId -> IO Value
getTaskStatus env tid = do
  response <- getPath env ("/v1/tasks/" <> TE.encodeUtf8 (taskIdText tid))
  decodeBody response

getLogsPage :: AppEnv -> TaskId -> Int -> Int -> IO SResponse
getLogsPage env tid since limit =
  runSession
    ( request
        defaultRequest
          { requestMethod = methodGet
          , rawPathInfo = "/v1/tasks/" <> TE.encodeUtf8 (taskIdText tid) <> "/logs"
          , pathInfo = ["v1", "tasks", taskIdText tid, "logs"]
          , requestHeaders = [(hHost, testHost)]
          , queryString =
              [ ("since", Just (TE.encodeUtf8 (T.pack (show since))))
              , ("limit", Just (TE.encodeUtf8 (T.pack (show limit))))
              ]
          }
    )
    (apiApp env)

getLogs :: AppEnv -> TaskId -> IO SResponse
getLogs env tid = getPath env ("/v1/tasks/" <> TE.encodeUtf8 (taskIdText tid) <> "/logs")

collectLogPages :: AppEnv -> TaskId -> Int -> Int -> [LogEntry] -> IO [LogEntry]
collectLogPages env tid since limit accumulated = go (100 :: Int) since accumulated
  where
    go 0 _ _ = expectationFailure "log pagination did not terminate" >> pure []
    go attempts cursor entries = do
      response <- getLogsPage env tid cursor limit
      page <- decodeBody response
      case logsEntries page of
        [] -> pure entries
        [entry] -> go (attempts - 1) (logsNextCursor page) (entries <> [entry])
        _ -> expectationFailure "expected one log entry per page" >> pure entries

stateOf :: BL.ByteString -> Maybe Text
stateOf body =
  case eitherDecode body :: Either String Value of
    Right (Object objectValue) ->
      case KM.lookup "state" objectValue of
        Just (String value) -> Just value
        _ -> Nothing
    _ -> Nothing

clientLabel :: Value -> Maybe Text
clientLabel (Object objectValue) =
  case KM.lookup "client" objectValue of
    Just (Object client) ->
      case KM.lookup "label" client of
        Just (String value) -> Just value
        _ -> Nothing
    _ -> Nothing
clientLabel _ = Nothing
