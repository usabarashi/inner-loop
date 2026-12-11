{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE OverloadedStrings #-}

module InnerLoop.Container.Resume
  ( ClaimPhase (..)
  , ResumeClaim (..)
  , ResumeState (..)
  , emptyResumeState
  , ResumeError (..)
  , FenceDecision (..)
  , stopVerified
  , claimResume
  , markStarted
  , fenceResume
  , transitionResumeState
  , transitionResumeStateWith
  , withResumeTaskLock
  , resumePath
  , readResumeState
  ) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (MVar, newMVar, withMVar)
import Control.Exception (IOException, bracket, catch, onException, try)
import Data.Aeson (FromJSON, ToJSON, eitherDecodeStrict', encode)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as BL
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Set (Set)
import qualified Data.Set as Set
import Data.Text (Text, unpack)
import GHC.Generics (Generic)
import InnerLoop.Container.State (ensureStateDirectory)
import System.Directory (renameFile)
import System.FilePath ((</>))
import System.IO (SeekMode (AbsoluteSeek), hClose, hFlush)
import System.IO.Error (ioeGetErrorType, isDoesNotExistError)
import System.IO.Unsafe (unsafePerformIO)
import System.Posix.Types (Fd)
import System.Posix.Unistd (fileSynchronise)
import GHC.IO.Exception (IOErrorType (PermissionDenied, ResourceExhausted))
import System.Posix.IO
  ( LockRequest (WriteLock)
  , OpenFileFlags (creat, directory, trunc)
  , OpenMode (ReadOnly, ReadWrite, WriteOnly)
  , closeFd
  , defaultFileFlags
  , fdToHandle
  , openFd
  , setLock
  )

data ClaimPhase = Claimed | Started
  deriving (Eq, Show, Generic)

instance ToJSON ClaimPhase
instance FromJSON ClaimPhase

data ResumeClaim = ResumeClaim
  { claimAttempt :: Text
  , claimPhase :: ClaimPhase
  , claimStoppedGeneration :: Integer
  , claimNewGeneration :: Integer
  }
  deriving (Eq, Show, Generic)

instance ToJSON ResumeClaim
instance FromJSON ResumeClaim

data ResumeState = ResumeState
  { resumeCurrentGeneration :: Maybe Integer
  , resumeStoppedGeneration :: Maybe Integer
  , resumeClaims :: Map Text ResumeClaim
  , resumeFences :: Set Text
  }
  deriving (Eq, Show, Generic)

instance ToJSON ResumeState
instance FromJSON ResumeState

emptyResumeState :: ResumeState
emptyResumeState = ResumeState Nothing Nothing Map.empty Set.empty

data ResumeError
  = ResumeNotStopped
  | ResumeGenerationMismatch
  | ResumeStaleGeneration
  | ResumeFenced
  | ResumeAlreadyClaimed
  | ResumeAlreadyStarted
  | ResumeClaimActive
  | ResumeStartBeforeClaim
  | ResumeStartGenerationMismatch
  deriving (Eq, Show)

data FenceDecision
  = FenceObserved ClaimPhase
  | FenceInstalled
  deriving (Eq, Show)

stopVerified :: Integer -> ResumeState -> Either ResumeError ResumeState
stopVerified generation state
  | generation < 1 = Left ResumeGenerationMismatch
  | any ((== Claimed) . claimPhase) (Map.elems (resumeClaims state)) = Left ResumeClaimActive
  | Just current <- resumeCurrentGeneration state
  , generation /= current = Left ResumeStaleGeneration
  | otherwise =
      Right
        state
          { resumeCurrentGeneration = Just generation
          , resumeStoppedGeneration = Just generation
          }

claimResume :: Text -> Integer -> ResumeState -> Either ResumeError ResumeState
claimResume attempt expected state
  | Just existing <- Map.lookup attempt (resumeClaims state) =
      Left (if claimPhase existing == Started then ResumeAlreadyStarted else ResumeAlreadyClaimed)
  | Set.member attempt (resumeFences state) = Left ResumeFenced
  | any ((== Claimed) . claimPhase) (Map.elems (resumeClaims state)) = Left ResumeAlreadyClaimed
  | otherwise =
      case resumeStoppedGeneration state of
        Nothing -> Left ResumeNotStopped
        Just stopped
          | stopped /= expected -> Left ResumeGenerationMismatch
          | otherwise ->
              let claim =
                    ResumeClaim
                      { claimAttempt = attempt
                      , claimPhase = Claimed
                      , claimStoppedGeneration = stopped
                      , claimNewGeneration = stopped + 1
                      }
               in Right
                    state
                      { resumeCurrentGeneration = Just (stopped + 1)
                      , resumeStoppedGeneration = Nothing
                      , resumeClaims = Map.insert attempt claim (resumeClaims state)
                      }

markStarted :: Text -> Integer -> ResumeState -> Either ResumeError ResumeState
markStarted attempt generation state =
  case Map.lookup attempt (resumeClaims state) of
    Nothing -> Left ResumeStartBeforeClaim
    Just claim
      | claimPhase claim == Started -> Left ResumeAlreadyStarted
      | claimNewGeneration claim /= generation -> Left ResumeStartGenerationMismatch
      | otherwise ->
          Right
            state
              { resumeClaims =
                  Map.insert attempt (claim {claimPhase = Started}) (resumeClaims state)
              }

fenceResume :: Text -> ResumeState -> (FenceDecision, ResumeState)
fenceResume attempt state =
  case Map.lookup attempt (resumeClaims state) of
    Just claim -> (FenceObserved (claimPhase claim), state)
    Nothing ->
      ( FenceInstalled
      , state {resumeFences = Set.insert attempt (resumeFences state)}
      )

transitionResumeState :: FilePath -> Text -> (ResumeState -> (a, ResumeState)) -> IO (Either String a)
transitionResumeState root taskId = transitionResumeStateWith root taskId (pure ())

transitionResumeStateWith :: FilePath -> Text -> IO () -> (ResumeState -> (a, ResumeState)) -> IO (Either String a)
transitionResumeStateWith root taskId onContention step =
  withResumeTaskLockWith root taskId onContention $ do
    current <- readResumeState root taskId
    case current of
      Left err -> pure (Left err)
      Right state -> do
        let (result, next) = step state
        case validateResumeState next of
          Left err -> pure (Left err)
          Right valid ->
            if valid == state
              then syncResumeDirectories root >> pure (Right result)
              else writeResumeState root taskId valid >> pure (Right result)

{-# NOINLINE resumeLock #-}
resumeLock :: MVar ()
resumeLock = unsafePerformIO (newMVar ())

withResumeTaskLock :: FilePath -> Text -> IO a -> IO a
withResumeTaskLock root taskId = withResumeTaskLockWith root taskId (pure ())

withResumeTaskLockWith :: FilePath -> Text -> IO () -> IO a -> IO a
withResumeTaskLockWith root taskId onContention action =
  withMVar resumeLock $ \_ ->
    bracket acquire release (const action)
  where
    path = resumePath root taskId <> ".lock"
    acquire = do
      ensureStateDirectory root
      fd <- openFd path ReadWrite defaultFileFlags {creat = Just 0o600}
      acquireLockWith fd onContention `onException` closeFd fd
      pure fd
    release = closeFd

acquireLockWith :: Fd -> IO () -> IO ()
acquireLockWith fd onContention =
  setLock fd (WriteLock, AbsoluteSeek, 0, 0)
    `catch` \err ->
      if isLockConflict err
        then onContention >> threadDelay 10000 >> acquireLockWith fd onContention
        else ioError err

isLockConflict :: IOException -> Bool
isLockConflict err = ioeGetErrorType err `elem` [ResourceExhausted, PermissionDenied]

resumePath :: FilePath -> Text -> FilePath
resumePath root taskId = root </> "state" </> (unpack taskId <> ".resume.json")

readResumeState :: FilePath -> Text -> IO (Either String ResumeState)
readResumeState root taskId = do
  let path = resumePath root taskId
  bytes <- try (BS.readFile path) :: IO (Either IOException BS.ByteString)
  pure $ case bytes of
    Left err
      | isDoesNotExistError err -> Right emptyResumeState
      | otherwise -> Left (show err)
    Right value -> eitherDecodeStrict' value >>= validateResumeState

validateResumeState :: ResumeState -> Either String ResumeState
validateResumeState state
  | maybe False (< 1) current = Left "invalid current generation"
  | not stoppedValid = Left "invalid stopped generation"
  | not currentSuccessor = Left "current generation has no claim"
  | not claimsValid = Left "invalid resume claim"
  | not (Set.null (Set.intersection (resumeFences state) (Map.keysSet (resumeClaims state)))) =
      Left "fenced attempt has a resume claim"
  | otherwise = Right state
  where
    current = resumeCurrentGeneration state
    stopped = resumeStoppedGeneration state
    stoppedValid = case stopped of
      Nothing -> True
      Just generation -> generation >= 1 && current == Just generation
    currentSuccessor = case current of
      Nothing -> Map.null (resumeClaims state)
      Just generation ->
        stopped == Just generation
          || any ((== generation) . claimNewGeneration) (Map.elems (resumeClaims state))
    claimsValid = all validClaim (Map.toList (resumeClaims state)) && uniqueStopped
    uniqueStopped = length stoppedGenerations == Set.size (Set.fromList stoppedGenerations)
    stoppedGenerations = map claimStoppedGeneration (Map.elems (resumeClaims state))
    validClaim (key, claim) =
      claimAttempt claim == key
        && claimStoppedGeneration claim >= 1
        && claimNewGeneration claim == claimStoppedGeneration claim + 1
        && maybe False (>= claimNewGeneration claim) current
        && case claimPhase claim of
          Claimed -> current == Just (claimNewGeneration claim) && stopped == Nothing
          Started -> True

syncDirectory :: FilePath -> IO ()
syncDirectory path =
  bracket
    (openFd path ReadOnly defaultFileFlags {directory = True})
    closeFd
    fileSynchronise

writeResumeState :: FilePath -> Text -> ResumeState -> IO ()
writeResumeState root taskId state = do
  ensureStateDirectory root
  bracket acquire release $ \(fd, handle) -> do
    BS.hPut handle (BL.toStrict (encode state))
    hFlush handle
    fileSynchronise fd
  renameFile temporary path
  syncResumeDirectories root
  where
    path = resumePath root taskId
    temporary = path <> ".tmp"
    acquire = do
      fd <- openFd temporary WriteOnly defaultFileFlags {creat = Just 0o600, trunc = True}
      handle <- fdToHandle fd `onException` closeFd fd
      pure (fd, handle)
    release (_, handle) = hClose handle

syncResumeDirectories :: FilePath -> IO ()
syncResumeDirectories root = syncDirectory (root </> "state") >> syncDirectory root
