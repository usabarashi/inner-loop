module MainTest exposing (suite)

import Api
import Expect
import Html.Attributes as Attributes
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


runningDetail : Api.SessionDetail
runningDetail =
    { sampleDetail
        | session = { sampleSession | state = "running" }
        , attempts =
            [ { attemptId = "attempt-one"
              , state = "running"
              , startedAt = Just "2026-01-01T00:00:00Z"
              , finishedAt = Nothing
              }
            ]
    }


completedRunningAttempt : Api.SessionDetail
completedRunningAttempt =
    { runningDetail
        | session = { sampleSession | state = "succeeded" }
        , attempts =
            [ { attemptId = "attempt-one"
              , state = "succeeded"
              , startedAt = Just "2026-01-01T00:00:00Z"
              , finishedAt = Just "2026-01-01T00:00:30Z"
              }
            ]
    }


resumedAttempt : Api.SessionDetail
resumedAttempt =
    { runningDetail
        | attempts =
            [ { attemptId = "attempt-one"
              , state = "cancelled"
              , startedAt = Just "2026-01-01T00:00:00Z"
              , finishedAt = Just "2026-01-01T00:01:00Z"
              }
            , { attemptId = "attempt-two"
              , state = "running"
              , startedAt = Just "2026-01-01T00:02:00Z"
              , finishedAt = Nothing
              }
            ]
    }


cancelAcknowledgement : Api.CancelTask
cancelAcknowledgement =
    { taskId = "task-example"
    , attemptId = "attempt-one"
    , state = "cancelling"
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
    , cancelStatus = Main.CancelIdle
    , cancelRequest = 0
    , refreshRequest = 0
    , refreshing = False
    , refreshError = Nothing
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
        , describe "additional instructions"
            [ test "shows a disabled control and explains the missing API" <|
                \_ ->
                    let
                        page =
                            Query.fromHtml (Main.view (modelWith sampleDetail))
                    in
                    Expect.all
                        [ \_ ->
                            page
                                |> Query.find [ Selector.id "additional-instruction" ]
                                |> Query.has [ Selector.disabled True ]
                        , \_ ->
                            page
                                |> Query.find [ Selector.class "additional-instructions", Selector.tag "button" ]
                                |> Query.has [ Selector.disabled True ]
                        , \_ ->
                            page
                                |> Query.find [ Selector.id "additional-instruction" ]
                                |> Query.has
                                    [ Selector.attribute
                                        (Attributes.attribute "aria-describedby" "additional-instruction-reason")
                                    ]
                        , \_ ->
                            page
                                |> Query.find [ Selector.class "additional-instructions", Selector.tag "button" ]
                                |> Query.has
                                    [ Selector.attribute
                                        (Attributes.attribute "aria-describedby" "additional-instruction-reason")
                                    ]
                        , \_ ->
                            page
                                |> Query.has
                                    [ Selector.text
                                        "This interface cannot send additional instructions: ADR-0002 does not define an endpoint."
                                    ]
                        ]
                        ()
            ]
        , describe "cancellation"
            [ test "requires confirmation before sending a cancel request" <|
                \_ ->
                    let
                        base =
                            modelWith runningDetail

                        ( confirming, _ ) =
                            Main.update Main.CancelTask base
                    in
                    Expect.all
                        [ \_ -> Expect.equal Main.CancelConfirming confirming.cancelStatus
                        , \_ -> Query.fromHtml (Main.view confirming) |> Query.has [ Selector.text "Confirm cancel" ]
                        , \_ -> Query.fromHtml (Main.view confirming) |> Query.has [ Selector.text "Keep running" ]
                        ]
                        ()
            , test "ignores duplicate cancellation actions while a request is pending" <|
                \_ ->
                    let
                        base =
                            modelWith runningDetail

                        ( confirming, _ ) =
                            Main.update Main.CancelTask base

                        ( pending, _ ) =
                            Main.update Main.ConfirmCancel confirming

                        ( afterCancelAgain, _ ) =
                            Main.update Main.CancelTask pending

                        ( afterDismiss, _ ) =
                            Main.update Main.DismissCancel pending

                        ( afterRefresh, _ ) =
                            Main.update Main.RefreshSession pending
                    in
                    Expect.all
                        [ \_ -> Expect.equal Main.CancelPending afterCancelAgain.cancelStatus
                        , \_ -> Expect.equal Main.CancelPending afterDismiss.cancelStatus
                        , \_ -> Expect.equal False afterRefresh.refreshing
                        , \_ -> Expect.equal pending.refreshRequest afterRefresh.refreshRequest
                        ]
                        ()
            , test "resets cancellation tracking when a refresh finds a new attempt" <|
                \_ ->
                    let
                        base =
                            modelWith runningDetail

                        ( confirming, _ ) =
                            Main.update Main.CancelTask base

                        ( pending, _ ) =
                            Main.update Main.ConfirmCancel confirming

                        ( acknowledged, _ ) =
                            Main.update (Main.GotCancel 1 "task-example" (Ok cancelAcknowledgement)) pending

                        ( refreshed, _ ) =
                            Main.update (Main.GotRefresh 2 "task-example" (Ok resumedAttempt)) acknowledged
                    in
                    Expect.all
                        [ \_ -> Expect.equal Main.CancelRequested acknowledged.cancelStatus
                        , \_ -> Expect.equal Main.CancelIdle refreshed.cancelStatus
                        , \_ -> Expect.equal (acknowledged.cancelRequest + 1) refreshed.cancelRequest
                        , \_ -> Query.fromHtml (Main.view refreshed) |> Query.has [ Selector.text "Cancel task" ]
                        , \_ -> Query.fromHtml (Main.view refreshed) |> Query.hasNot [ Selector.text "Cancellation accepted" ]
                        ]
                        ()
            , test "disables refresh while cancellation is pending" <|
                \_ ->
                    let
                        base =
                            modelWith runningDetail

                        ( confirming, _ ) =
                            Main.update Main.CancelTask base

                        ( pending, _ ) =
                            Main.update Main.ConfirmCancel confirming

                        stateRow =
                            Query.fromHtml (Main.view pending)
                                |> Query.find [ Selector.class "state-row" ]
                    in
                    stateRow
                        |> Query.find [ Selector.tag "button" ]
                        |> Query.has [ Selector.disabled True ]
            , test "applies a cancellation acknowledgement and refreshes the task" <|
                \_ ->
                    let
                        base =
                            modelWith runningDetail

                        ( confirming, _ ) =
                            Main.update Main.CancelTask base

                        ( pending, _ ) =
                            Main.update Main.ConfirmCancel confirming

                        ( acknowledged, _ ) =
                            Main.update (Main.GotCancel 1 "task-example" (Ok cancelAcknowledgement)) pending

                        ( completed, _ ) =
                            Main.update (Main.GotRefresh 2 "task-example" (Ok completedRunningAttempt)) acknowledged
                    in
                    Expect.all
                        [ \_ -> Expect.equal Main.CancelPending pending.cancelStatus
                        , \_ -> Expect.equal (Main.CancelRequested) acknowledged.cancelStatus
                        , \_ -> Expect.equal True acknowledged.refreshing
                        , \_ ->
                            case acknowledged.status of
                                Main.Loaded detail ->
                                    Expect.equal ( "cancelling", "cancelling" )
                                        ( detail.session.state, (Api.currentAttempt detail |> Maybe.map .state |> Maybe.withDefault "") )

                                _ ->
                                    Expect.fail "the task detail was lost"
                        , \_ -> Query.fromHtml (Main.view acknowledged) |> Query.hasNot [ Selector.text "Confirm cancel" ]
                        , \_ -> Query.fromHtml (Main.view completed) |> Query.has [ Selector.text "Current state: succeeded" ]
                        ]
                        ()
            , test "clears an invalidated refresh after a cancellation failure" <|
                \_ ->
                    let
                        base =
                            modelWith runningDetail

                        ( refreshing, _ ) =
                            Main.update Main.RefreshSession base

                        ( confirming, _ ) =
                            Main.update Main.CancelTask refreshing

                        ( pending, _ ) =
                            Main.update Main.ConfirmCancel confirming

                        ( failed, _ ) =
                            Main.update (Main.GotCancel 1 "task-example" (Err Api.BackendUnavailable)) pending

                        stateRow =
                            Query.fromHtml (Main.view failed)
                                |> Query.find [ Selector.class "state-row" ]
                    in
                    Expect.all
                        [ \_ -> Expect.equal False failed.refreshing
                        , \_ -> Expect.equal (Main.CancelFailed Api.BackendUnavailable) failed.cancelStatus
                        , \_ ->
                            stateRow
                                |> Query.find [ Selector.tag "button" ]
                                |> Query.has [ Selector.disabled False ]
                        ]
                        ()
            , test "does not let a pre-cancel refresh hide cancellation feedback" <|
                \_ ->
                    let
                        base =
                            modelWith runningDetail

                        ( refreshing, _ ) =
                            Main.update Main.RefreshSession base

                        ( confirming, _ ) =
                            Main.update Main.CancelTask refreshing

                        ( pending, _ ) =
                            Main.update Main.ConfirmCancel confirming

                        ( afterOldRefresh, _ ) =
                            Main.update (Main.GotRefresh 1 "task-example" (Ok sampleDetail)) pending

                        ( failed, _ ) =
                            Main.update (Main.GotCancel 1 "task-example" (Err Api.TaskNotCancellable)) afterOldRefresh

                        ( afterTerminalRefresh, _ ) =
                            Main.update (Main.GotRefresh 3 "task-example" (Ok completedRunningAttempt)) failed
                    in
                    Expect.all
                        [ \_ -> Expect.equal Main.CancelPending afterOldRefresh.cancelStatus
                        , \_ ->
                            case afterOldRefresh.status of
                                Main.Loaded detail ->
                                    Expect.equal "running" detail.session.state

                                _ ->
                                    Expect.fail "the stale refresh changed the detail"
                        , \_ -> Query.fromHtml (Main.view afterTerminalRefresh) |> Query.has [ Selector.text "Cannot cancel task" ]
                        , \_ -> Query.fromHtml (Main.view afterTerminalRefresh) |> Query.hasNot [ Selector.text "Try again" ]
                        ]
                        ()
            , test "shows a non-cancellable response and allows a retry" <|
                \_ ->
                    let
                        base =
                            modelWith runningDetail

                        ( confirming, _ ) =
                            Main.update Main.CancelTask base

                        ( pending, _ ) =
                            Main.update Main.ConfirmCancel confirming

                        ( failed, _ ) =
                            Main.update (Main.GotCancel 1 "task-example" (Err Api.TaskNotCancellable)) pending

                        ( refreshed, _ ) =
                            Main.update (Main.GotRefresh 2 "task-example" (Ok completedRunningAttempt)) failed
                    in
                    Expect.all
                        [ \_ -> Expect.equal (Main.CancelFailed Api.TaskNotCancellable) failed.cancelStatus
                        , \_ -> Expect.equal True failed.refreshing
                        , \_ -> Query.fromHtml (Main.view failed) |> Query.has [ Selector.text "Cannot cancel task" ]
                        , \_ -> Query.fromHtml (Main.view failed) |> Query.has [ Selector.text "Try again" ]
                        , \_ ->
                            case refreshed.status of
                                Main.Loaded detail ->
                                    Expect.equal "succeeded" detail.session.state

                                _ ->
                                    Expect.fail "the conflict did not refetch the task"
                        , \_ -> Query.fromHtml (Main.view refreshed) |> Query.has [ Selector.text "Cannot cancel task" ]
                        , \_ -> Query.fromHtml (Main.view refreshed) |> Query.hasNot [ Selector.text "Try again" ]
                        , \_ -> Query.fromHtml (Main.view refreshed) |> Query.hasNot [ Selector.text "Cancel task" ]
                        ]
                        ()
            , test "ignores a cancellation response after switching tasks" <|
                \_ ->
                    let
                        base =
                            modelWith runningDetail

                        ( confirming, _ ) =
                            Main.update Main.CancelTask base

                        ( pending, _ ) =
                            Main.update Main.ConfirmCancel confirming

                        ( switched, _ ) =
                            Main.update (Main.SelectSession "task-other") pending

                        ( afterOld, _ ) =
                            Main.update (Main.GotCancel 1 "task-example" (Ok cancelAcknowledgement)) switched
                    in
                    Expect.all
                        [ \_ ->
                            case afterOld.status of
                                Main.Loading "task-other" _ ->
                                    Expect.pass

                                _ ->
                                    Expect.fail "the stale cancellation changed the task"
                        , \_ -> Expect.equal Main.CancelIdle afterOld.cancelStatus
                        ]
                        ()
            , test "keeps a newer A cancellation pending after A to B to A" <|
                \_ ->
                    let
                        base =
                            modelWith runningDetail

                        ( firstConfirming, _ ) =
                            Main.update Main.CancelTask base

                        ( firstPending, _ ) =
                            Main.update Main.ConfirmCancel firstConfirming

                        ( switchedB, _ ) =
                            Main.update (Main.SelectSession "task-b") firstPending

                        ( switchedA, _ ) =
                            Main.update (Main.SelectSession "task-example") switchedB

                        loadedA =
                            { switchedA | status = Main.Loaded runningDetail }

                        ( secondConfirming, _ ) =
                            Main.update Main.CancelTask loadedA

                        ( secondPending, _ ) =
                            Main.update Main.ConfirmCancel secondConfirming

                        ( afterOld, _ ) =
                            Main.update (Main.GotCancel 1 "task-example" (Ok cancelAcknowledgement)) secondPending

                        ( afterNew, _ ) =
                            Main.update (Main.GotCancel 4 "task-example" (Ok cancelAcknowledgement)) afterOld
                    in
                    Expect.all
                        [ \_ -> Expect.equal Main.CancelPending afterOld.cancelStatus
                        , \_ -> Expect.equal (Main.CancelRequested) afterNew.cancelStatus
                        ]
                        ()
            , test "keeps a cancelled detail and row when a pre-cancel list response arrives" <|
                \_ ->
                    let
                        selected =
                            { sampleSummary | taskId = "task-example", state = "running" }

                        unselected =
                            modelWith runningDetail

                        base =
                            { unselected | sessions = [ selected ] }

                        ( listRefreshing, _ ) =
                            Main.update Main.RefreshSessions base

                        ( confirming, _ ) =
                            Main.update Main.CancelTask listRefreshing

                        ( pending, _ ) =
                            Main.update Main.ConfirmCancel confirming

                        ( acknowledged, _ ) =
                            Main.update (Main.GotCancel 1 "task-example" (Ok cancelAcknowledgement)) pending

                        stalePage =
                            samplePage [ selected ] Nothing

                        ( afterStale, _ ) =
                            Main.update (Main.GotSessions 1 False (Ok stalePage)) acknowledged

                        ( afterRefreshError, _ ) =
                            Main.update (Main.GotRefresh 2 "task-example" (Err Api.BackendUnavailable)) afterStale
                    in
                    Expect.all
                        [ \_ -> Expect.equal [ "cancelling" ] (List.map .state afterStale.sessions)
                        , \_ -> Expect.equal [ "cancelling" ] (List.map .state afterRefreshError.sessions)
                        , \_ ->
                            case afterRefreshError.status of
                                Main.Loaded detail ->
                                    Expect.equal "cancelling" detail.session.state

                                _ ->
                                    Expect.fail "the detail changed after the refresh error"
                        ]
                        ()
            , test "keeps a newer A refresh pending after A to B to A" <|
                \_ ->
                    let
                        base =
                            modelWith runningDetail

                        ( firstRefresh, _ ) =
                            Main.update Main.RefreshSession base

                        ( switchedB, _ ) =
                            Main.update (Main.SelectSession "task-b") firstRefresh

                        ( switchedA, _ ) =
                            Main.update (Main.SelectSession "task-example") switchedB

                        loadedA =
                            { switchedA | status = Main.Loaded runningDetail }

                        ( secondRefresh, _ ) =
                            Main.update Main.RefreshSession loadedA

                        ( afterOld, _ ) =
                            Main.update (Main.GotRefresh 1 "task-example" (Ok sampleDetail)) secondRefresh

                        ( afterNew, _ ) =
                            Main.update (Main.GotRefresh 4 "task-example" (Ok sampleDetail)) afterOld
                    in
                    Expect.all
                        [ \_ -> Expect.equal secondRefresh afterOld
                        , \_ -> Expect.equal True afterOld.refreshing
                        , \_ ->
                            case afterNew.status of
                                Main.Loaded detail ->
                                    Expect.equal "succeeded" detail.session.state

                                _ ->
                                    Expect.fail "the newer refresh was not accepted"
                        , \_ -> Expect.equal False afterNew.refreshing
                        ]
                        ()
            , test "an in-flight detail refresh cannot restore a cancelled state" <|
                \_ ->
                    let
                        base =
                            modelWith runningDetail

                        ( confirming, _ ) =
                            Main.update Main.CancelTask base

                        ( refreshing, _ ) =
                            Main.update Main.RefreshSession confirming

                        ( pending, _ ) =
                            Main.update Main.ConfirmCancel refreshing

                        ( acknowledged, _ ) =
                            Main.update (Main.GotCancel 1 "task-example" (Ok cancelAcknowledgement)) pending

                        ( afterStaleRefresh, _ ) =
                            Main.update (Main.GotRefresh 1 "task-example" (Ok runningDetail)) acknowledged
                    in
                    Expect.all
                        [ \_ -> Expect.equal (Main.CancelRequested) afterStaleRefresh.cancelStatus
                        , \_ ->
                            case afterStaleRefresh.status of
                                Main.Loaded detail ->
                                    Expect.equal "cancelling" detail.session.state

                                _ ->
                                    Expect.fail "the stale refresh replaced the detail"
                        , \_ -> Query.fromHtml (Main.view afterStaleRefresh) |> Query.hasNot [ Selector.text "Cancel task" ]
                        ]
                        ()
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
            , test "keeps the selected summary in sync after a detail refresh" <|
                \_ ->
                    let
                        selected =
                            { sampleSummary | taskId = "task-example", state = "running" }

                        unselected =
                            modelWith runningDetail

                        base =
                            { unselected | sessions = [ selected ] }

                        refreshedDetail =
                            { sampleDetail
                                | session =
                                    { sampleSession
                                        | state = "succeeded"
                                        , updatedAt = "2026-01-01T00:05:00Z"
                                    }
                            }

                        ( refreshing, _ ) =
                            Main.update Main.RefreshSession base

                        ( refreshed, _ ) =
                            Main.update (Main.GotRefresh 1 "task-example" (Ok refreshedDetail)) refreshing

                        listRow =
                            Query.fromHtml (Main.view refreshed)
                                |> Query.find [ Selector.class "session-list" ]
                    in
                    Expect.all
                        [ \_ -> Expect.equal [ "succeeded" ] (List.map .state refreshed.sessions)
                        , \_ -> listRow |> Query.has [ Selector.text "succeeded" ]
                        , \_ -> listRow |> Query.has [ Selector.text "2026-01-01T00:05:00Z" ]
                        ]
                        ()
            , test "orders fractional list timestamps against detail timestamps" <|
                \_ ->
                    let
                        detail =
                            { sampleDetail
                                | session =
                                    { sampleSession
                                        | state = "succeeded"
                                        , updatedAt = "2026-01-01T00:01:00Z"
                                    }
                            }

                        selected =
                            { sampleSummary
                                | taskId = "task-example"
                                , state = "running"
                                , updatedAt = "2026-01-01T00:01:00Z"
                            }

                        unselected =
                            modelWith detail

                        base =
                            { unselected | sessions = [ selected ] }

                        ( refreshing, _ ) =
                            Main.update Main.RefreshSessions base

                        page =
                            samplePage [ { selected | state = "failed", updatedAt = "2026-01-01T00:01:00.1Z" } ] Nothing

                        ( after, _ ) =
                            Main.update (Main.GotSessions 1 False (Ok page)) refreshing
                    in
                    Expect.all
                        [ \_ -> Expect.equal [ "failed" ] (List.map .state after.sessions)
                        , \_ -> Expect.equal [ "2026-01-01T00:01:00.1Z" ] (List.map .updatedAt after.sessions)
                        ]
                        ()
            , test "treats equal fractional instants as a tie in favor of detail" <|
                \_ ->
                    let
                        detail =
                            { sampleDetail
                                | session =
                                    { sampleSession
                                        | state = "succeeded"
                                        , updatedAt = "2026-01-01T00:01:00.100Z"
                                    }
                            }

                        selected =
                            { sampleSummary
                                | taskId = "task-example"
                                , state = "running"
                                , updatedAt = "2026-01-01T00:01:00.1Z"
                            }

                        unselected =
                            modelWith detail

                        base =
                            { unselected | sessions = [ selected ] }

                        ( refreshing, _ ) =
                            Main.update Main.RefreshSessions base

                        page =
                            samplePage [ { selected | state = "failed", updatedAt = "2026-01-01T00:01:00.1Z" } ] Nothing

                        ( after, _ ) =
                            Main.update (Main.GotSessions 1 False (Ok page)) refreshing
                    in
                    Expect.all
                        [ \_ -> Expect.equal [ "succeeded" ] (List.map .state after.sessions)
                        , \_ -> Expect.equal [ "2026-01-01T00:01:00.100Z" ] (List.map .updatedAt after.sessions)
                        ]
                        ()
            , test "does not let a later list response roll back a newer row snapshot" <|
                \_ ->
                    let
                        detail =
                            { sampleDetail
                                | session =
                                    { sampleSession
                                        | state = "succeeded"
                                        , updatedAt = "2026-01-01T00:01:00Z"
                                    }
                            }

                        current =
                            { sampleSummary
                                | taskId = "task-example"
                                , state = "failed"
                                , updatedAt = "2026-01-01T00:06:00Z"
                            }

                        unselected =
                            modelWith detail

                        base =
                            { unselected | sessions = [ current ] }

                        ( refreshing, _ ) =
                            Main.update Main.RefreshSessions base

                        page =
                            samplePage [ { current | state = "running", updatedAt = "2026-01-01T00:04:00Z" } ] Nothing

                        ( after, _ ) =
                            Main.update (Main.GotSessions 1 False (Ok page)) refreshing
                    in
                    Expect.all
                        [ \_ -> Expect.equal [ "failed" ] (List.map .state after.sessions)
                        , \_ -> Expect.equal [ "2026-01-01T00:06:00Z" ] (List.map .updatedAt after.sessions)
                        ]
                        ()
            , test "indexes duplicate current rows by their newest snapshot" <|
                \_ ->
                    let
                        detail =
                            { sampleDetail
                                | session =
                                    { sampleSession
                                        | state = "succeeded"
                                        , updatedAt = "2026-01-01T00:01:00Z"
                                    }
                            }

                        newest =
                            { sampleSummary
                                | taskId = "task-example"
                                , state = "failed"
                                , updatedAt = "2026-01-01T00:06:00Z"
                            }

                        olderDuplicate =
                            { newest | state = "running", updatedAt = "2026-01-01T00:04:00Z" }

                        unselected =
                            modelWith detail

                        base =
                            { unselected | sessions = [ newest, olderDuplicate ] }

                        ( refreshing, _ ) =
                            Main.update Main.RefreshSessions base

                        page =
                            samplePage [ { newest | state = "running", updatedAt = "2026-01-01T00:05:00Z" } ] Nothing

                        ( after, _ ) =
                            Main.update (Main.GotSessions 1 False (Ok page)) refreshing
                    in
                    Expect.all
                        [ \_ -> Expect.equal [ "failed" ] (List.map .state after.sessions)
                        , \_ -> Expect.equal [ "2026-01-01T00:06:00Z" ] (List.map .updatedAt after.sessions)
                        ]
                        ()
            , test "does not let a stale list response restore an older selected state" <|
                \_ ->
                    let
                        selected =
                            { sampleSummary | taskId = "task-example", state = "running" }

                        unselected =
                            modelWith runningDetail

                        base =
                            { unselected | sessions = [ selected ] }

                        ( listRefreshing, _ ) =
                            Main.update Main.RefreshSessions base

                        ( detailRefreshing, _ ) =
                            Main.update Main.RefreshSession listRefreshing

                        refreshedDetail =
                            { sampleDetail | session = { sampleSession | state = "succeeded" } }

                        ( detailRefreshed, _ ) =
                            Main.update (Main.GotRefresh 1 "task-example" (Ok refreshedDetail)) detailRefreshing

                        stalePage =
                            samplePage [ { selected | state = "running" } ] Nothing

                        ( afterStale, _ ) =
                            Main.update (Main.GotSessions 1 False (Ok stalePage)) detailRefreshed

                        ( listRefreshingAgain, _ ) =
                            Main.update Main.RefreshSessions afterStale

                        freshPage =
                            samplePage [ { selected | state = "failed", updatedAt = "2026-01-01T00:06:00Z" } ] Nothing

                        ( afterFresh, _ ) =
                            Main.update (Main.GotSessions 2 False (Ok freshPage)) listRefreshingAgain
                    in
                    Expect.all
                        [ \_ -> Expect.equal [ "succeeded" ] (List.map .state afterStale.sessions)
                        , \_ -> Expect.equal [ "2026-01-01T00:01:00Z" ] (List.map .updatedAt afterStale.sessions)
                        , \_ -> Expect.equal [ "failed" ] (List.map .state afterFresh.sessions)
                        , \_ -> Expect.equal [ "2026-01-01T00:06:00Z" ] (List.map .updatedAt afterFresh.sessions)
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
