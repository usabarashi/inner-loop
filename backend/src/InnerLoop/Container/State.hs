{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE OverloadedStrings #-}

module InnerLoop.Container.State
  ( LaunchPhase (..)
  , LaunchRecord (..)
  , statePath
  , writeLaunchRecord
  , readLaunchRecord
  , removeLaunchRecord
  ) where

import Control.Exception (IOException, bracket, try)
import Data.Aeson (FromJSON, ToJSON, eitherDecodeStrict', encode)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as BL
import Data.Text (Text)
import GHC.Generics (Generic)
import qualified System.Directory as Directory
import System.Directory (renameFile)
import System.FilePath ((</>))
import System.IO (IOMode (WriteMode), hClose, hFlush, openBinaryFile)


data LaunchPhase = Creating | Running
  deriving (Eq, Show, Generic)

instance ToJSON LaunchPhase
instance FromJSON LaunchPhase

data LaunchRecord = LaunchRecord
  { launchTaskId :: Text
  , launchContainerId :: Text
  , launchGeneration :: Integer
  , launchPhase :: LaunchPhase
  , launchUnit :: String
  , launchInvocation :: Maybe String
  }
  deriving (Eq, Show, Generic)

instance ToJSON LaunchRecord
instance FromJSON LaunchRecord

statePath :: FilePath -> Text -> FilePath
statePath root taskId = root </> "state" </> show taskId <> ".json"

writeLaunchRecord :: FilePath -> LaunchRecord -> IO ()
writeLaunchRecord path record = do
  let temporary = path <> ".tmp"
  bracket (openBinaryFile temporary WriteMode) hClose $ \handle -> do
    BS.hPut handle (encodeRecord record)
    hFlush handle
  renameFile temporary path

readLaunchRecord :: FilePath -> IO (Either String LaunchRecord)
readLaunchRecord path = do
  bytes <- try (BS.readFile path) :: IO (Either IOException BS.ByteString)
  pure $ case bytes of
    Left err -> Left (show err)
    Right value -> eitherDecodeStrict' value

removeLaunchRecord :: FilePath -> IO ()
removeLaunchRecord path = do
  _ <- try (Directory.removeFile path) :: IO (Either IOException ())
  pure ()

encodeRecord :: LaunchRecord -> BS.ByteString
encodeRecord = BL.toStrict . encode
