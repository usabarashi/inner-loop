module Tests exposing (suite)

import ApiTest
import MainTest
import Test exposing (Test, describe)


suite : Test
suite =
    describe "inner-loop web"
        [ ApiTest.suite
        , ApiTest.taskIdSuite
        , ApiTest.errorSuite
        , ApiTest.sessionsSuite
        , ApiTest.logsSuite
        , ApiTest.cancelSuite
        , ApiTest.resumeSuite
        , MainTest.suite
        ]
