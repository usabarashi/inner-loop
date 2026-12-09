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
        , describe "session list"
            [ test "renders a session summary and links it to the inspector" <|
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
