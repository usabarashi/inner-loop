module MainTest exposing (suite)

import Api
import Expect
import Main
import Test exposing (Test, describe, test)
import Test.Html.Query as Query
import Test.Html.Selector as Selector


sampleSession : Api.SessionInfo
sampleSession =
    { taskId = "task-example"
    , createdAt = "2026-01-01T00:00:00Z"
    , updatedAt = "2026-01-01T00:01:00Z"
    , state = "succeeded"
    , prompt = "do the work"
    , repository = Nothing
    , client = { label = "test-client" }
    }


sampleAttempt : String -> Api.Attempt
sampleAttempt attemptId =
    { attemptId = attemptId
    , state = "succeeded"
    , startedAt = Just "2026-01-01T00:00:00Z"
    , finishedAt = Just "2026-01-01T00:00:30Z"
    }


sampleLog : Int -> String -> Api.LogEntry
sampleLog seq message =
    { seq = seq
    , ts = "2026-01-01T00:00:00Z"
    , stream = "runner"
    , level = "info"
    , message = message
    }


sampleLogsPage : List Api.LogEntry -> String -> Api.LogsPage
sampleLogsPage entries nextCursor =
    { entries = entries
    , nextCursor = nextCursor
    }


samplePage : List Api.SessionSummary -> Maybe String -> Api.SessionsPage
samplePage items nextCursor =
    { items = items
    , nextCursor = nextCursor
    }


sampleDetail : Api.SessionDetail
sampleDetail =
    { session = sampleSession
    , attempts = [ sampleAttempt "attempt-one", sampleAttempt "attempt-two" ]
    , changedFiles = []
    , logCursor = "0"
    }


modelWith : Api.SessionDetail -> Main.Model
modelWith detail =
    { input = detail.session.taskId
    , status = Main.Loaded detail
    , nextRequest = 0
    , sessions = []
    , nextCursor = Nothing
    , sessionsStatus = Main.SessionsReady
    , sessionsRequest = 0
    , logs = []
    , logCursor = ""
    , logsStatus = Main.LogsIdle
    , logsRequest = 0
    , logsTaskId = Nothing
    }


sampleSummary : Api.SessionSummary
sampleSummary =
    { taskId = "task-summary"
    , createdAt = "2026-01-01T00:00:00Z"
    , updatedAt = "2026-01-01T00:01:00Z"
    , state = "succeeded"
    , promptExcerpt = "summary prompt"
    , repository = Just "demo"
    , client = { label = "test-client" }
    }


suite : Test
suite =
    describe "task inspector"
        [ describe "request ordering"
            [ test "ignores an older same-ID error while a newer request is pending" <|
                \_ ->
                    let
                        start =
                            Tuple.first (Main.init ())

                        typed =
                            Tuple.first (Main.update (Main.InputChanged "task-request") start)

                        firstLoading =
                            Tuple.first (Main.update Main.Load typed)

                        secondLoading =
                            Tuple.first (Main.update Main.Load firstLoading)

                        afterOld =
                            Tuple.first (Main.update (Main.GotSession 1 "task-request" (Err Api.TaskNotFound)) secondLoading)

                        afterNew =
                            Tuple.first (Main.update (Main.GotSession 2 "task-request" (Ok sampleDetail)) afterOld)
                    in
                    Expect.all
                        [ \_ ->
                            case afterOld.status of
                                Main.Loading taskId requestId ->
                                    Expect.equal ( "task-request", 2 ) ( taskId, requestId )

                                _ ->
                                    Expect.fail "the older response replaced the pending state"
                        , \_ ->
                            case afterNew.status of
                                Main.Loaded detail ->
                                    Expect.equal (Just "attempt-two") (Maybe.map .attemptId (Api.currentAttempt detail))

                                _ ->
                                    Expect.fail "the newer response was not accepted"
                        ]
                        ()
            , test "keeps a loaded result after an older response arrives" <|
                \_ ->
                    let
                        start =
                            Tuple.first (Main.init ())

                        typed =
                            Tuple.first (Main.update (Main.InputChanged "task-request") start)

                        firstLoading =
                            Tuple.first (Main.update Main.Load typed)

                        secondLoading =
                            Tuple.first (Main.update Main.Load firstLoading)

                        loaded =
                            Tuple.first (Main.update (Main.GotSession 2 "task-request" (Ok sampleDetail)) secondLoading)

                        afterOld =
                            Tuple.first (Main.update (Main.GotSession 1 "task-request" (Err Api.TaskNotFound)) loaded)
                    in
                    case afterOld.status of
                        Main.Loaded detail ->
                            Expect.equal (Just "attempt-two") (Maybe.map .attemptId (Api.currentAttempt detail))

                        _ ->
                            Expect.fail "the older response replaced the loaded result"
            ]
        , describe "current attempt marker"
            [ test "renders no marker for zero attempts" <|
                \_ ->
                    Query.fromHtml (Main.view (modelWith { sampleDetail | attempts = [] }))
                        |> Query.findAll [ Selector.class "current-badge" ]
                        |> Query.count (Expect.equal 0)
            , test "renders one marker for one attempt" <|
                \_ ->
                    Query.fromHtml (Main.view (modelWith { sampleDetail | attempts = [ sampleAttempt "attempt-one" ] }))
                        |> Query.findAll [ Selector.class "current-badge" ]
                        |> Query.count (Expect.equal 1)
            , test "renders one marker on the last of two attempts" <|
                \_ ->
                    Query.fromHtml (Main.view (modelWith sampleDetail))
                        |> Query.findAll [ Selector.class "current-badge" ]
                        |> Query.count (Expect.equal 1)
            , test "places the marker on the second attempt row only" <|
                \_ ->
                    let
                        rows =
                            Query.fromHtml (Main.view (modelWith sampleDetail))
                                |> Query.findAll [ Selector.class "attempt" ]
                    in
                    Expect.all
                        [ \_ -> Query.index 0 rows |> Query.hasNot [ Selector.class "current-badge" ]
                        , \_ ->
                            Query.index 0 rows
                                |> Query.has [ Selector.text "attempt-one" ]
                        , \_ -> Query.index 1 rows |> Query.has [ Selector.class "current-badge" ]
                        , \_ ->
                            Query.index 1 rows
                                |> Query.has [ Selector.text "attempt-two" ]
                        ]
                        ()
            , test "keeps the earlier attempt visible" <|
                \_ ->
                    Query.fromHtml (Main.view (modelWith sampleDetail))
                        |> Query.findAll [ Selector.class "attempt" ]
                        |> Query.count (Expect.equal 2)
            ]
        , describe "logs"
            [ test "loads and appends log pages" <|
                \_ ->
                    let
                        base =
                            modelWith sampleDetail

                        ( loading, _ ) =
                            Main.update Main.LoadLogs base

                        ( loaded, _ ) =
                            Main.update (Main.GotLogs 1 "task-example" False (Ok (sampleLogsPage [ sampleLog 1 "first" ] "1"))) loading

                        ( loadingMore, _ ) =
                            Main.update Main.LoadNewerLogs loaded

                        ( loadedMore, _ ) =
                            Main.update (Main.GotLogs 2 "task-example" True (Ok (sampleLogsPage [ sampleLog 2 "second" ] "2"))) loadingMore
                    in
                    Expect.all
                        [ \_ -> Expect.equal [ 1, 2 ] (List.map .seq loadedMore.logs)
                        , \_ -> Expect.equal "2" loadedMore.logCursor
                        , \_ -> Expect.equal Main.LogsReady loadedMore.logsStatus
                        ]
                        ()
            , test "keeps newer-log loading available after an empty page" <|
                \_ ->
                    let
                        base =
                            modelWith sampleDetail

                        ( loading, _ ) =
                            Main.update Main.LoadLogs base

                        ( emptyPage, _ ) =
                            Main.update (Main.GotLogs 1 "task-example" False (Ok (sampleLogsPage [] "0"))) loading

                        ( loadingMore, _ ) =
                            Main.update Main.LoadNewerLogs emptyPage
                    in
                    Expect.all
                        [ \_ -> Expect.equal "0" emptyPage.logCursor
                        , \_ -> Query.fromHtml (Main.view emptyPage) |> Query.has [ Selector.text "Load newer logs" ]
                        , \_ -> Expect.equal (Just ( "task-example", Just "0" )) (Main.nextLogsRequest emptyPage)
                        , \_ -> Expect.equal (Main.LogsLoading True) loadingMore.logsStatus
                        ]
                        ()
            , test "uses the log page cursor instead of the detail cursor" <|
                \_ ->
                    let
                        detail =
                            { sampleDetail | logCursor = "213" }

                        base =
                            modelWith detail

                        model =
                            { base
                                | logCursor = "1"
                                , logsTaskId = Just "task-example"
                                , logsStatus = Main.LogsReady
                            }
                    in
                    Expect.equal (Just ( "task-example", Just "1" )) (Main.nextLogsRequest model)
            , test "replaces logs when the cursor expiration requires a reload" <|
                \_ ->
                    let
                        base =
                            modelWith sampleDetail

                        ( loading, _ ) =
                            Main.update Main.LoadLogs base

                        ( firstPage, _ ) =
                            Main.update (Main.GotLogs 1 "task-example" False (Ok (sampleLogsPage [ sampleLog 1 "old" ] "1"))) loading

                        ( loadingMore, _ ) =
                            Main.update Main.LoadNewerLogs firstPage

                        ( expired, _ ) =
                            Main.update (Main.GotLogs 2 "task-example" True (Err Api.LogCursorExpired)) loadingMore

                        ( reloading, _ ) =
                            Main.update Main.LoadLogs expired

                        ( reloaded, _ ) =
                            Main.update (Main.GotLogs 3 "task-example" False (Ok (sampleLogsPage [ sampleLog 5 "new" ] "5"))) reloading
                    in
                    Expect.all
                        [ \_ -> Expect.equal "1" firstPage.logCursor
                        , \_ -> Expect.equal (Main.LogsFailed Api.LogCursorExpired) expired.logsStatus
                        , \_ -> Query.fromHtml (Main.view expired) |> Query.has [ Selector.text "Reload logs" ]
                        , \_ -> Expect.equal [ 5 ] (List.map .seq reloaded.logs)
                        , \_ -> Expect.equal "5" reloaded.logCursor
                        ]
                        ()
            , test "does not let an old A response overwrite a new A load" <|
                \_ ->
                    let
                        base =
                            modelWith sampleDetail

                        ( firstLoad, _ ) =
                            Main.update Main.LoadLogs base

                        ( switchedB, _ ) =
                            Main.update (Main.SelectSession "task-b") firstLoad

                        ( switchedA, _ ) =
                            Main.update (Main.SelectSession "task-example") switchedB

                        loadedA =
                            { switchedA | status = Main.Loaded sampleDetail }

                        ( secondLoad, _ ) =
                            Main.update Main.LoadLogs loadedA

                        ( secondPage, _ ) =
                            Main.update (Main.GotLogs 4 "task-example" False (Ok (sampleLogsPage [ sampleLog 2 "second A" ] "2"))) secondLoad

                        ( afterOldA, _ ) =
                            Main.update (Main.GotLogs 1 "task-example" False (Ok (sampleLogsPage [ sampleLog 1 "old A" ] "1"))) secondPage
                    in
                    Expect.equal [ 2 ] (List.map .seq afterOldA.logs)
            , test "ignores logs for a task after switching selection" <|
                \_ ->
                    let
                        base =
                            modelWith sampleDetail

                        ( loadingA, _ ) =
                            Main.update Main.LoadLogs base

                        ( switched, _ ) =
                            Main.update (Main.SelectSession "task-other") loadingA

                        ( afterOld, _ ) =
                            Main.update (Main.GotLogs 1 "task-example" False (Ok (sampleLogsPage [ sampleLog 1 "stale" ] "1"))) switched
                    in
                    Expect.all
                        [ \_ -> Expect.equal [] afterOld.logs
                        , \_ -> Expect.equal Nothing afterOld.logsTaskId
                        , \_ -> Expect.equal Main.LogsIdle afterOld.logsStatus
                        ]
                        ()
            ]
        , describe "session list"
            [ test "appends the next page and updates the cursor" <|
                \_ ->
                    let
                        model =
                            modelWith sampleDetail

                        base =
                            { model
                                | sessions = [ sampleSummary ]
                                , nextCursor = Just "task-next"
                                , sessionsStatus = Main.SessionsReady
                                , sessionsRequest = 1
                            }

                        ( loadingMore, _ ) =
                            Main.update Main.LoadMoreSessions base

                        secondSummary =
                            { sampleSummary | taskId = "task-second" }

                        ( loaded, _ ) =
                            Main.update (Main.GotSessions 2 True (Ok (samplePage [ secondSummary ] Nothing))) loadingMore
                    in
                    Expect.all
                        [ \_ -> Expect.equal [ sampleSummary, secondSummary ] loaded.sessions
                        , \_ -> Expect.equal Nothing loaded.nextCursor
                        , \_ -> Expect.equal Main.SessionsReady loaded.sessionsStatus
                        ]
                        ()
            , test "ignores a stale next-page response after refresh" <|
                \_ ->
                    let
                        model =
                            modelWith sampleDetail

                        base =
                            { model
                                | sessions = [ sampleSummary ]
                                , nextCursor = Just "task-next"
                                , sessionsStatus = Main.SessionsReady
                                , sessionsRequest = 1
                            }

                        ( loadingMore, _ ) =
                            Main.update Main.LoadMoreSessions base

                        ( refreshing, _ ) =
                            Main.update Main.RefreshSessions loadingMore

                        stalePage =
                            samplePage [ sampleSummary ] (Just "stale-cursor")

                        ( afterStale, _ ) =
                            Main.update (Main.GotSessions 2 True (Ok stalePage)) refreshing

                        freshSummary =
                            { sampleSummary | taskId = "task-fresh" }

                        freshPage =
                            samplePage [ freshSummary ] Nothing

                        ( afterFresh, _ ) =
                            Main.update (Main.GotSessions 3 False (Ok freshPage)) afterStale
                    in
                    Expect.all
                        [ \_ ->
                            case afterStale.sessionsStatus of
                                Main.SessionsLoading False ->
                                    Expect.pass

                                _ ->
                                    Expect.fail "a stale page changed the refresh state"
                        , \_ -> Expect.equal [ sampleSummary ] afterStale.sessions
                        , \_ -> Expect.equal refreshing.nextCursor afterStale.nextCursor
                        , \_ -> Expect.equal [ freshSummary ] afterFresh.sessions
                        , \_ -> Expect.equal Nothing afterFresh.nextCursor
                        , \_ -> Expect.equal Main.SessionsReady afterFresh.sessionsStatus
                        ]
                        ()
            , test "renders a session summary and links it to the inspector" <|
                \_ ->
                    let
                        base =
                            modelWith sampleDetail

                        model =
                            { base | sessions = [ sampleSummary ] }

                        list =
                            Query.fromHtml (Main.view model)
                                |> Query.find [ Selector.class "session-list" ]
                    in
                    Expect.all
                        [ \_ -> list |> Query.has [ Selector.text "task-summary" ]
                        , \_ -> list |> Query.has [ Selector.text "summary prompt" ]
                        , \_ -> list |> Query.has [ Selector.text "succeeded" ]
                        ]
                        ()
            , test "selecting a summary starts loading that task" <|
                \_ ->
                    let
                        base =
                            modelWith sampleDetail

                        model =
                            { base | sessions = [ sampleSummary ] }

                        ( updated, _ ) =
                            Main.update (Main.SelectSession "task-summary") model
                    in
                    case updated.status of
                        Main.Loading taskId _ ->
                            Expect.equal "task-summary" taskId

                        _ ->
                            Expect.fail "selecting a summary did not start a load"
            ]
        , describe "text rendering"
            [ test "renders a markup-like prompt literally" <|
                \_ ->
                    let
                        detail =
                            { sampleDetail | session = { sampleSession | prompt = "<b>literal</b>" } }
                    in
                    Query.fromHtml (Main.view (modelWith detail))
                        |> Query.has [ Selector.text "<b>literal</b>" ]
            , test "does not create an element from prompt markup" <|
                \_ ->
                    let
                        detail =
                            { sampleDetail | session = { sampleSession | prompt = "<b>literal</b>" } }
                    in
                    Query.fromHtml (Main.view (modelWith detail))
                        |> Query.hasNot [ Selector.tag "b" ]
            ]
        ]
