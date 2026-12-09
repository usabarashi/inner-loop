module Main exposing (LogsStatus(..), Model, Msg(..), SessionsStatus(..), Status(..), init, main, nextLogsRequest, update, view)

import Api
import Browser
import Html exposing (Html, button, div, h1, h2, h3, input, label, li, main_, p, section, span, strong, text, ul)
import Html.Attributes exposing (autocomplete, class, disabled, for, id, placeholder, spellcheck, type_, value)
import Html.Events exposing (onClick, onInput)
import Platform.Sub as Sub


type Status
    = Idle
    | Loading String Int
    | Loaded Api.SessionDetail
    | Failed Api.Error


type SessionsStatus
    = SessionsLoading Bool
    | SessionsReady
    | SessionsFailed Api.Error


type LogsStatus
    = LogsIdle
    | LogsLoading Bool
    | LogsReady
    | LogsFailed Api.Error


type alias Model =
    { input : String
    , status : Status
    , nextRequest : Int
    , sessions : List Api.SessionSummary
    , nextCursor : Maybe String
    , sessionsStatus : SessionsStatus
    , sessionsRequest : Int
    , logs : List Api.LogEntry
    , logCursor : String
    , logsStatus : LogsStatus
    , logsRequest : Int
    , logsTaskId : Maybe String
    }


type Msg
    = InputChanged String
    | Load
    | GotSession Int String (Result Api.Error Api.SessionDetail)
    | RefreshSessions
    | LoadMoreSessions
    | GotSessions Int Bool (Result Api.Error Api.SessionsPage)
    | LoadLogs
    | LoadNewerLogs
    | GotLogs Int String Bool (Result Api.Error Api.LogsPage)
    | SelectSession String


init : () -> ( Model, Cmd Msg )
init _ =
    ( { input = ""
      , status = Idle
      , nextRequest = 0
      , sessions = []
      , nextCursor = Nothing
      , sessionsStatus = SessionsLoading False
      , sessionsRequest = 1
      , logs = []
      , logCursor = ""
      , logsStatus = LogsIdle
      , logsRequest = 0
      , logsTaskId = Nothing
      }
    , Api.fetchSessions Nothing (GotSessions 1 False)
    )


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        InputChanged value ->
            ( { model | input = value }, Cmd.none )

        Load ->
            let
                taskId =
                    String.trim model.input
            in
            if not (Api.isValidTaskId taskId) then
                ( { model | status = Failed Api.InvalidTaskId }, Cmd.none )

            else
                loadSession model taskId

        GotSession requestId taskId result ->
            case model.status of
                Loading loadingId activeRequest ->
                    if activeRequest == requestId && loadingId == taskId then
                        ( { model
                            | status =
                                case result of
                                    Ok detail ->
                                        Loaded detail

                                    Err error ->
                                        Failed error
                          }
                        , Cmd.none
                        )

                    else
                        ( model, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        RefreshSessions ->
            let
                requestId =
                    model.sessionsRequest + 1
            in
            ( { model
                | sessionsStatus = SessionsLoading False
                , sessionsRequest = requestId
              }
            , Api.fetchSessions Nothing (GotSessions requestId False)
            )

        LoadMoreSessions ->
            case model.nextCursor of
                Nothing ->
                    ( model, Cmd.none )

                Just cursor ->
                    let
                        requestId =
                            model.sessionsRequest + 1
                    in
                    ( { model
                        | sessionsStatus = SessionsLoading True
                        , sessionsRequest = requestId
                      }
                    , Api.fetchSessions (Just cursor) (GotSessions requestId True)
                    )

        GotSessions requestId append result ->
            if requestId /= model.sessionsRequest then
                ( model, Cmd.none )

            else
                case result of
                    Ok page ->
                        ( { model
                            | sessions =
                                if append then
                                    model.sessions ++ page.items

                                else
                                    page.items
                            , nextCursor = page.nextCursor
                            , sessionsStatus = SessionsReady
                          }
                        , Cmd.none
                        )

                    Err error ->
                        ( { model | sessionsStatus = SessionsFailed error }, Cmd.none )

        LoadLogs ->
            case model.status of
                Loaded detail ->
                    loadLogs model detail.session.taskId Nothing False

                _ ->
                    ( model, Cmd.none )

        LoadNewerLogs ->
            case nextLogsRequest model of
                Just ( taskId, since ) ->
                    loadLogs model taskId since True

                Nothing ->
                    ( model, Cmd.none )

        GotLogs requestId taskId append result ->
            if requestId /= model.logsRequest || model.logsTaskId /= Just taskId then
                ( model, Cmd.none )

            else
                case result of
                    Ok page ->
                        ( { model
                            | logs =
                                if append then
                                    model.logs ++ page.entries

                                else
                                    page.entries
                            , logCursor = page.nextCursor
                            , logsStatus = LogsReady
                          }
                        , Cmd.none
                        )

                    Err error ->
                        ( { model | logsStatus = LogsFailed error }, Cmd.none )

        SelectSession taskId ->
            loadSession { model | input = taskId } taskId


loadSession : Model -> String -> ( Model, Cmd Msg )
loadSession model taskId =
    let
        requestId =
            model.nextRequest + 1
    in
    ( { model
        | input = taskId
        , status = Loading taskId requestId
        , nextRequest = requestId
        , logs = []
        , logCursor = ""
        , logsStatus = LogsIdle
        , logsTaskId = Nothing
        , logsRequest = model.logsRequest + 1
      }
    , Api.fetchSession taskId (GotSession requestId taskId)
    )


nextLogsRequest : Model -> Maybe ( String, Maybe String )
nextLogsRequest model =
    case ( model.logsTaskId, model.logsStatus ) of
        ( Just taskId, LogsReady ) ->
            Just ( taskId, Just model.logCursor )

        _ ->
            Nothing


loadLogs : Model -> String -> Maybe String -> Bool -> ( Model, Cmd Msg )
loadLogs model taskId since append =
    let
        requestId =
            model.logsRequest + 1
    in
    ( { model
        | logs =
            if append then
                model.logs

            else
                []
        , logCursor =
            if append then
                model.logCursor

            else
                ""
        , logsStatus = LogsLoading append
        , logsRequest = requestId
        , logsTaskId = Just taskId
      }
    , Api.fetchLogs taskId since (GotLogs requestId taskId append)
    )


sessionsLoading : SessionsStatus -> Bool
sessionsLoading status =
    case status of
        SessionsLoading _ ->
            True

        _ ->
            False


view : Model -> Html Msg
view model =
    main_ [ class "page" ]
        [ h1 [] [ text "inner-loop task inspector" ]
        , p [ class "lede" ]
            [ text "Read-only view of persisted tasks. This page never creates, cancels, or resumes a task." ]
        , viewSessions model
        , section [ class "lookup" ]
            [ label [ for "task-id" ] [ text "Task ID" ]
            , div [ class "lookup-row" ]
                [ input
                    [ id "task-id"
                    , type_ "text"
                    , value model.input
                    , onInput InputChanged
                    , placeholder "task-..."
                    , autocomplete False
                    , spellcheck False
                    ]
                    []
                , button
                    [ onClick Load
                    , disabled (String.trim model.input == "")
                    ]
                    [ text "Load" ]
                ]
            ]
        , viewStatus model
        ]


viewSessions : Model -> Html Msg
viewSessions model =
    section [ class "sessions" ]
        [ div [ class "section-heading" ]
            [ h2 [] [ text "Recent sessions" ]
            , button
                [ class "secondary"
                , onClick RefreshSessions
                , disabled (sessionsLoading model.sessionsStatus)
                ]
                [ text "Refresh" ]
            ]
        , case model.sessionsStatus of
            SessionsFailed error ->
                div [ class "error", attributeRole "alert" ]
                    [ strong [] [ text "Cannot load sessions" ]
                    , p [] [ text (Api.errorMessage error) ]
                    ]

            _ ->
                text ""
        , if List.isEmpty model.sessions then
            viewEmptySessions model.sessionsStatus

          else
            ul [ class "session-list" ] (List.map viewSessionSummary model.sessions)
        , case model.nextCursor of
            Just _ ->
                button
                    [ class "secondary"
                    , onClick LoadMoreSessions
                    , disabled (sessionsLoading model.sessionsStatus)
                    ]
                    [ text "Load more" ]

            Nothing ->
                text ""
        ]


viewEmptySessions : SessionsStatus -> Html Msg
viewEmptySessions status =
    case status of
        SessionsLoading _ ->
            p [ class "hint" ] [ text "Loading sessions..." ]

        SessionsFailed _ ->
            p [ class "hint" ] [ text "No sessions available." ]

        SessionsReady ->
            p [ class "hint" ] [ text "No sessions recorded." ]


viewSessionSummary : Api.SessionSummary -> Html Msg
viewSessionSummary summary =
    li []
        [ button
            [ class "session-link"
            , type_ "button"
            , onClick (SelectSession summary.taskId)
            ]
            [ span [ class "session-id" ] [ text summary.taskId ]
            , span [ class "state" ] [ text summary.state ]
            , span [ class "session-prompt" ] [ text summary.promptExcerpt ]
            , span [ class "session-meta" ]
                [ text
                    (summary.client.label
                        ++ (case summary.repository of
                                Just repository ->
                                    " / " ++ repository

                                Nothing ->
                                    ""
                           )
                        ++ " / " ++ summary.updatedAt
                    )
                ]
            ]
        ]


viewStatus : Model -> Html Msg
viewStatus model =
    case model.status of
        Idle ->
            p [ class "hint" ] [ text "Enter a task ID to inspect its current state and attempt history." ]

        Loading taskId _ ->
            p [ class "hint" ] [ text ("Loading " ++ taskId ++ "...") ]

        Failed error ->
            div [ class "error", attributeRole "alert" ]
                [ strong [] [ text "Cannot load task" ]
                , p [] [ text (Api.errorMessage error) ]
                ]

        Loaded detail ->
            viewSession model detail


viewSession : Model -> Api.SessionDetail -> Html Msg
viewSession model detail =
    section [ class "session" ]
        [ h2 [] [ text detail.session.taskId ]
        , div [ class "state-row" ]
            [ span [ class "state" ] [ text detail.session.state ]
            , span [ class "client" ] [ text ("client: " ++ detail.session.client.label) ]
            ]
        , Html.node "dl" []
            [ definition "Created" detail.session.createdAt
            , definition "Updated" detail.session.updatedAt
            , definition "Repository" (Maybe.withDefault "none" detail.session.repository)
            ]
        , h3 [] [ text "Prompt" ]
        , p [ class "prompt" ] [ text detail.session.prompt ]
        , h3 [] [ text "Attempts" ]
        , viewAttempts detail.attempts
        , h3 [] [ text "Changed files" ]
        , if List.isEmpty detail.changedFiles then
            p [ class "hint" ] [ text "No changed files." ]

          else
            ul [ class "files" ] (List.map (\file -> li [] [ text file ]) detail.changedFiles)
        , p [ class "cursor" ] [ text ("Log cursor: " ++ detail.logCursor) ]
        , h3 [] [ text "Logs" ]
        , viewLogs model detail.session.taskId
        ]


viewLogs : Model -> String -> Html Msg
viewLogs model taskId =
    if model.logsTaskId /= Just taskId then
        button [ class "secondary", onClick LoadLogs ] [ text "Load logs" ]

    else
        case model.logsStatus of
            LogsLoading append ->
                if append && not (List.isEmpty model.logs) then
                    div [ class "logs" ]
                        [ viewLogEntries model.logs
                        , p [ class "hint" ] [ text "Loading newer logs..." ]
                        ]

                else
                    p [ class "hint" ] [ text "Loading logs..." ]

            LogsFailed error ->
                div [ class "logs" ]
                    [ div [ class "error", attributeRole "alert" ]
                        [ strong [] [ text "Cannot load logs" ]
                        , p [] [ text (Api.errorMessage error) ]
                        ]
                    , button [ class "secondary", onClick LoadLogs ] [ text "Reload logs" ]
                    ]

            LogsIdle ->
                button [ class "secondary", onClick LoadLogs ] [ text "Load logs" ]

            LogsReady ->
                div [ class "logs" ]
                    [ if List.isEmpty model.logs then
                        p [ class "hint" ] [ text "No log entries." ]

                      else
                        viewLogEntries model.logs
                    , if not (List.isEmpty model.logs) && model.logCursor /= "0" then
                        button [ class "secondary", onClick LoadNewerLogs ] [ text "Load newer logs" ]

                      else
                        text ""
                    ]


viewLogEntries : List Api.LogEntry -> Html Msg
viewLogEntries entries =
    ul [ class "log-list" ] (List.map viewLogEntry entries)


viewLogEntry : Api.LogEntry -> Html Msg
viewLogEntry entry =
    li [ class "log-entry" ]
        [ span [ class "log-meta" ]
            [ text
                ("#" ++ String.fromInt entry.seq
                    ++ " " ++ entry.ts
                    ++ " " ++ entry.stream
                    ++ " " ++ entry.level
                )
            ]
        , span [ class "log-message" ] [ text entry.message ]
        ]


viewAttempts : List Api.Attempt -> Html Msg
viewAttempts attempts =
    let
        lastIndex =
            List.length attempts - 1
    in
    if List.isEmpty attempts then
        p [ class "hint" ] [ text "No attempts recorded." ]

    else
        ul [ class "attempts" ] <|
            List.indexedMap
                (\index attempt ->
                    let
                        current =
                            index == lastIndex
                    in
                    li [ class ("attempt" ++ (if current then " current" else "")) ]
                        [ div [ class "attempt-heading" ]
                            [ strong [] [ text attempt.attemptId ]
                            , span [ class "state" ] [ text attempt.state ]
                            , if current then
                                span [ class "current-badge" ] [ text "current" ]

                              else
                                text ""
                            ]
                        , p [ class "attempt-times" ]
                            [ text ("started: " ++ Maybe.withDefault "not started" attempt.startedAt)
                            , text " / finished: "
                            , text (Maybe.withDefault "not finished" attempt.finishedAt)
                            ]
                        ]
                )
                attempts


definition : String -> String -> Html Msg
definition term value =
    div [ class "definition" ]
        [ Html.node "dt" [] [ text term ]
        , Html.node "dd" [] [ text value ]
        ]


attributeRole : String -> Html.Attribute msg
attributeRole role =
    Html.Attributes.attribute "role" role


main : Program () Model Msg
main =
    Browser.element
        { init = init
        , update = update
        , view = view
        , subscriptions = \_ -> Sub.none
        }
