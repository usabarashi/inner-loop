module Main exposing (Model, Msg(..), Status(..), init, main, update, view)

import Api
import Browser
import Platform.Sub as Sub
import Html exposing (Html, button, div, h1, h2, h3, input, label, li, main_, p, section, span, strong, text, ul)
import Html.Attributes exposing (autocomplete, class, disabled, for, id, placeholder, spellcheck, type_, value)
import Html.Events exposing (onClick, onInput)


type Status
    = Idle
    | Loading String Int
    | Loaded Api.SessionDetail
    | Failed Api.Error


type alias Model =
    { input : String
    , status : Status
    , nextRequest : Int
    }


type Msg
    = InputChanged String
    | Load
    | GotSession Int String (Result Api.Error Api.SessionDetail)


init : () -> ( Model, Cmd Msg )
init _ =
    ( { input = ""
      , status = Idle
      , nextRequest = 0
      }
    , Cmd.none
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
                let
                    requestId =
                        model.nextRequest + 1
                in
                ( { model
                    | status = Loading taskId requestId
                    , nextRequest = requestId
                  }
                , Api.fetchSession taskId (GotSession requestId taskId)
                )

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


view : Model -> Html Msg
view model =
    main_ [ class "page" ]
        [ h1 [] [ text "inner-loop task inspector" ]
        , p [ class "lede" ]
            [ text "Read-only view of one persisted task. This page never creates, cancels, or resumes a task." ]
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
        , viewStatus model.status
        ]


viewStatus : Status -> Html Msg
viewStatus status =
    case status of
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
            viewSession detail


viewSession : Api.SessionDetail -> Html Msg
viewSession detail =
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
