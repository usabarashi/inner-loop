module Tests exposing (suite)

import ApiTest
import Test exposing (Test, describe)


suite : Test
suite =
    describe "inner-loop web"
        [ ApiTest.suite
        , ApiTest.taskIdSuite
        , ApiTest.errorSuite
        ]
