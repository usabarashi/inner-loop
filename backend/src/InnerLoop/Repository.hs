{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE OverloadedStrings #-}

module InnerLoop.Repository
  ( RepositoryPolicy (..)
  , RepositoryError (..)
  , prepareRepository
  , repositoryErrorText
  ) where

import Control.Exception (IOException, try)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as T
import System.Directory (createDirectory, removeDirectoryRecursive)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (Handle)
import System.Process (CreateProcess (..), ProcessHandle, StdStream (NoStream), createProcess, getPid, proc, waitForProcess)
import System.Posix.Signals (sigKILL, sigTERM, signalProcess)
import System.Timeout (timeout)
import InnerLoop.Types (TaskId, taskIdText)

data RepositoryPolicy = RepositoryPolicy
  { repositoryCloneEnabled :: Bool
  , repositoryWriteMap :: Map Text Text
  }
  deriving stock (Eq, Show)

data RepositoryError
  = RepositoryNotAllowed
  | RepositoryProvisioningUnavailable
  | RepositoryCloneFailed
  deriving stock (Eq, Show)

repositoryErrorText :: RepositoryError -> Text
repositoryErrorText err = case err of
  RepositoryNotAllowed -> "repository is not allowed"
  RepositoryProvisioningUnavailable -> "repository provisioning is unavailable for this runner"
  RepositoryCloneFailed -> "repository checkout failed"

prepareRepository :: RepositoryPolicy -> FilePath -> TaskId -> Maybe Text -> IO (Either RepositoryError FilePath)
prepareRepository _ root _ Nothing = pure (Right root)
prepareRepository policy root tid (Just repositoryId)
  | not (repositoryCloneEnabled policy) = pure (Left RepositoryProvisioningUnavailable)
  | otherwise =
      case Map.lookup repositoryId (repositoryWriteMap policy) of
        Nothing -> pure (Left RepositoryNotAllowed)
        Just url -> cloneInto root tid url

cloneInto :: FilePath -> TaskId -> Text -> IO (Either RepositoryError FilePath)
cloneInto root tid url = do
  let target = root </> T.unpack (taskIdText tid)
  created <- try (createDirectory target) :: IO (Either IOException ())
  case created of
    Left _ -> pure (Left RepositoryCloneFailed)
    Right () -> do
      environment <- cloneEnvironment
      spawned <-
        try
          ( createProcess
              (proc "git" ["clone", "--depth=1", "--no-recurse-submodules", T.unpack url, target])
                { env = Just environment
                , std_in = NoStream
                , std_out = NoStream
                , std_err = NoStream
                , create_group = True
                }
          ) :: IO (Either IOException (Maybe Handle, Maybe Handle, Maybe Handle, ProcessHandle))
      case spawned of
        Left _ -> cleanup target
        Right (_, _, _, processHandle) -> do
          result <- timeout cloneTimeoutMicros (waitForProcess processHandle)
          case result of
            Just ExitSuccess -> pure (Right target)
            Just (ExitFailure _) -> cleanup target
            Nothing -> do
              pid <- getPid processHandle
              case pid of
                Nothing -> cleanup target
                Just groupId -> do
                  _ <- try (signalProcess sigTERM (negate groupId)) :: IO (Either IOException ())
                  stopped <- timeout 5000000 (waitForProcess processHandle)
                  case stopped of
                    Just _ -> cleanup target
                    Nothing -> do
                      _ <- try (signalProcess sigKILL (negate groupId)) :: IO (Either IOException ())
                      killed <- timeout 5000000 (waitForProcess processHandle)
                      case killed of
                        Just _ -> cleanup target
                        Nothing -> pure (Left RepositoryCloneFailed)
  where
    cloneTimeoutMicros = 120 * 1000000

cleanup :: FilePath -> IO (Either RepositoryError FilePath)
cleanup target = do
  _ <- try (removeDirectoryRecursive target) :: IO (Either IOException ())
  pure (Left RepositoryCloneFailed)

cloneEnvironment :: IO [(String, String)]
cloneEnvironment = do
  current <- getEnvironment
  let inherited = filter (\(key, _) -> key `elem` allowedInherited) current
  pure $
    inherited
      ++ [ ("GIT_CONFIG_NOSYSTEM", "1")
         , ("GIT_CONFIG_GLOBAL", "/dev/null")
         , ("GIT_TERMINAL_PROMPT", "0")
         , ("GIT_ASKPASS", "/bin/false")
         , ("SSH_ASKPASS", "/bin/false")
         ]
  where
    allowedInherited =
      [ "PATH"
      , "TMPDIR"
      , "LANG"
      , "LC_ALL"
      , "LC_CTYPE"
      , "SSL_CERT_FILE"
      , "SSL_CERT_DIR"
      , "NIX_SSL_CERT_FILE"
      ]
