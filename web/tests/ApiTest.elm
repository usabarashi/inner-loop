module ApiTest exposing (errorSuite, suite, taskIdSuite)

import Api
import Expect
import Json.Decode as Decode
import Test exposing (Test, describe, test)


fixture : String
fixture =
    """
    {
      "session": {
        "task_id": "task-example",
        "created_at": "2026-01-01T00:00:00Z",
        "updated_at": "2026-01-01T00:01:00Z",
        "state": "succeeded",
        "prompt": "<b>do not render as HTML</b>",
        "repository": null,
        "client": { "label": "test-client" }
      },
      "attempts": [
        {
          "attempt_id": "attempt-one",
          "state": "succeeded",
          "started_at": "2026-01-01T00:00:00Z",
          "finished_at": "2026-01-01T00:00:30Z"
        },
        {
          "attempt_id": "attempt-two",
          "state": "succeeded",
          "started_at": "2026-01-01T00:00:40Z",
          "finished_at": "2026-01-01T00:01:00Z"
        }
      ],
      "changed_files": [ "src/Main.elm" ],
      "log_cursor": "42"
    }
    """


suite : Test
suite =
    describe "session detail decoding"
        [ test "decodes the session and attempts" <|
            \_ ->
                Decode.decodeString Api.decodeSessionDetail fixture
                    |> Result.map
                        (\detail ->
                            { taskId = detail.session.taskId
                            , attempts = List.length detail.attempts
                            , changedFiles = detail.changedFiles
                            , logCursor = detail.logCursor
                            }
                        )
                    |> Expect.equal
                        (Ok
                            { taskId = "task-example"
                            , attempts = 2
                            , changedFiles = [ "src/Main.elm" ]
                            , logCursor = "42"
                            }
                        )
        , test "marks the last attempt as current" <|
            \_ ->
                Decode.decodeString Api.decodeSessionDetail fixture
                    |> Result.toMaybe
                    |> Maybe.andThen Api.currentAttempt
                    |> Maybe.map .attemptId
                    |> Expect.equal (Just "attempt-two")
        , test "preserves prompt text" <|
            \_ ->
                Decode.decodeString Api.decodeSessionDetail fixture
                    |> Result.toMaybe
                    |> Maybe.map .session
                    |> Maybe.map .prompt
                    |> Expect.equal (Just "<b>do not render as HTML</b>")
        ]


taskIdSuite : Test
taskIdSuite =
    describe "task ID validation"
        [ test "accepts an ASCII task ID" <|
            \_ -> Expect.equal True (Api.isValidTaskId "task-123_example.v1")
        , test "rejects non-ASCII characters" <|
            \_ -> Expect.equal False (Api.isValidTaskId "task-é")
        , test "rejects dot segments" <|
            \_ ->
                Expect.equal ( False, False )
                    ( Api.isValidTaskId ".", Api.isValidTaskId ".." )
        , test "rejects a leading dot or dash" <|
            \_ ->
                Expect.equal ( False, False )
                    ( Api.isValidTaskId ".hidden", Api.isValidTaskId "-task" )
        , test "rejects an empty or oversized ID" <|
            \_ ->
                Expect.equal ( False, False )
                    ( Api.isValidTaskId "", Api.isValidTaskId (String.repeat 129 "a") )
        ]


errorSuite : Test
errorSuite =
    describe "error messages"
        [ test "maps not found and backend statuses" <|
            \_ ->
                Expect.equal
                    ( Api.TaskNotFound, Api.BackendUnavailable, Api.BackendError 500 )
                    ( Api.errorForStatus 404
                    , Api.errorForStatus 502
                    , Api.errorForStatus 500
                    )
        , test "distinguishes not found from unavailable" <|
            \_ ->
                Expect.equal
                    ( "Task not found. Check the task ID."
                    , "The API is unavailable."
                    )
                    ( Api.errorMessage Api.TaskNotFound
                    , Api.errorMessage Api.BackendUnavailable
                    )
        ]
