// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/downloads/shaar_downloads.h"

#include <optional>
#include <utility>

#include "base/time/time.h"
#include "components/download/public/common/mock_download_item.h"
#include "testing/gmock/include/gmock/gmock.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "url/gurl.h"

#include "base/json/json_reader.h"
#include "base/values.h"
#include "chrome/common/pref_names.h"
#include "chrome/test/base/testing_profile.h"
#include "components/prefs/pref_registry_simple.h"
#include "components/prefs/testing_pref_service.h"
#include "content/public/test/browser_task_environment.h"

namespace shaar {
namespace {

using ::testing::NiceMock;
using ::testing::Return;
using ::testing::ReturnRefOfCopy;

void SetRecordDefaults(NiceMock<download::MockDownloadItem>& item,
                       download::DownloadItem::DownloadState state) {
  ON_CALL(item, GetGuid()).WillByDefault(ReturnRefOfCopy(std::string("guid-1")));
  ON_CALL(item, GetOriginalUrl())
      .WillByDefault(ReturnRefOfCopy(GURL("https://example.test/file.bin")));
  ON_CALL(item, GetFileNameToReportUser())
      .WillByDefault(Return(base::FilePath::FromUTF8Unsafe("file.bin")));
  ON_CALL(item, GetTargetFilePath())
      .WillByDefault(ReturnRefOfCopy(base::FilePath::FromUTF8Unsafe("/downloads/file.bin")));
  ON_CALL(item, GetFullPath())
      .WillByDefault(ReturnRefOfCopy(base::FilePath::FromUTF8Unsafe("/temporary/file.bin")));
  ON_CALL(item, GetState()).WillByDefault(Return(state));
  ON_CALL(item, IsPaused()).WillByDefault(Return(false));
  ON_CALL(item, GetTotalBytes()).WillByDefault(Return(-1));
  ON_CALL(item, GetReceivedBytes()).WillByDefault(Return(17));
  ON_CALL(item, CurrentSpeed()).WillByDefault(Return(3));
  ON_CALL(item, GetMimeType()).WillByDefault(Return("application/octet-stream"));
  ON_CALL(item, IsDangerous()).WillByDefault(Return(false));
  ON_CALL(item, IsInsecure()).WillByDefault(Return(false));
  ON_CALL(item, GetLastReason())
      .WillByDefault(Return(download::DOWNLOAD_INTERRUPT_REASON_NONE));
  ON_CALL(item, GetStartTime())
      .WillByDefault(Return(base::Time::FromMillisecondsSinceUnixEpoch(1234)));
}

TEST(ShaarDownloadsRecordTest, MapsAllStatesAndKeepsUnknownSize) {
  const std::pair<download::DownloadItem::DownloadState, const char*> cases[] = {
      {download::DownloadItem::IN_PROGRESS, "downloading"},
      {download::DownloadItem::COMPLETE, "finished"},
      {download::DownloadItem::CANCELLED, "cancelled"},
      {download::DownloadItem::INTERRUPTED, "failed"},
  };

  for (const auto& [state, expected] : cases) {
    NiceMock<download::MockDownloadItem> item;
    SetRecordDefaults(item, state);
    const base::DictValue record = Downloads::Record(item, false);
    ASSERT_NE(record.FindString("state"), nullptr);
    EXPECT_EQ(*record.FindString("state"), expected);
    EXPECT_EQ(record.FindDouble("total"), -1.0);
    EXPECT_EQ(record.FindDouble("received"), 17.0);
    ASSERT_NE(record.FindString("path"), nullptr);
    EXPECT_EQ(*record.FindString("path"), "/downloads/file.bin");
    ASSERT_NE(record.FindString("filename"), nullptr);
    EXPECT_EQ(*record.FindString("filename"), "file.bin");
    EXPECT_EQ(record.FindDouble("startTime"), 1234.0);
    EXPECT_EQ(record.FindBool("offTheRecord"), false);
    EXPECT_TRUE(record.Find("error")->is_none());
  }
}

TEST(ShaarDownloadsRecordTest, UsesFullPathWhenTargetPathIsEmpty) {
  NiceMock<download::MockDownloadItem> item;
  SetRecordDefaults(item, download::DownloadItem::IN_PROGRESS);
  ON_CALL(item, GetTargetFilePath())
      .WillByDefault(ReturnRefOfCopy(base::FilePath()));

  const base::DictValue record = Downloads::Record(item, true);
  EXPECT_EQ(record.FindBool("offTheRecord"), true);
  ASSERT_NE(record.FindString("path"), nullptr);
  EXPECT_EQ(*record.FindString("path"), "/temporary/file.bin");
}

TEST(ShaarDownloadsHandlerTest, RejectsMalformedArgumentsAndUnknownOperation) {
  Downloads downloads(nullptr, "profile-id", "", nullptr, nullptr);
  std::string payload;
  std::string error;

  EXPECT_FALSE(downloads.Handle(SHAAR_OP_DOWNLOAD_LIST, "{", &payload, &error));
  EXPECT_EQ(error, "SHAAR_INVALID_ARGUMENT");

  EXPECT_FALSE(downloads.Handle(static_cast<shaar_operation>(999),
                                R"({"schemaVersion":1})", &payload, &error));
  EXPECT_EQ(error, "SHAAR_UNSUPPORTED_CAPABILITY");
}

TEST(ShaarDownloadsControlTest, EnforcesResumeAndRemoveStateConstraints) {
  NiceMock<download::MockDownloadItem> item;
  std::string error;

  ON_CALL(item, CanResume()).WillByDefault(Return(false));
  EXPECT_FALSE(Downloads::ControlItem(&item, "resume", &error));
  EXPECT_EQ(error, "SHAAR_CONFLICT");

  ON_CALL(item, IsDone()).WillByDefault(Return(false));
  EXPECT_FALSE(Downloads::ControlItem(&item, "remove", &error));
  EXPECT_EQ(error, "SHAAR_CONFLICT");

  ON_CALL(item, CanResume()).WillByDefault(Return(true));
  EXPECT_CALL(item, Resume(true));
  EXPECT_TRUE(Downloads::ControlItem(&item, "resume", &error));

  ON_CALL(item, IsDone()).WillByDefault(Return(true));
  EXPECT_CALL(item, Remove());
  EXPECT_TRUE(Downloads::ControlItem(&item, "remove", &error));
}

TEST(ShaarDownloadsControlTest, PauseAndCancelAreIdempotent) {
  NiceMock<download::MockDownloadItem> item;
  std::string error;
  ON_CALL(item, IsPaused()).WillByDefault(Return(true));
  ON_CALL(item, GetState()).WillByDefault(Return(download::DownloadItem::CANCELLED));

  EXPECT_TRUE(Downloads::ControlItem(&item, "pause", &error));
  EXPECT_TRUE(Downloads::ControlItem(&item, "cancel", &error));
  EXPECT_FALSE(Downloads::ControlItem(&item, "keep", &error));
  EXPECT_EQ(error, "SHAAR_INVALID_ARGUMENT");
}

TEST(ShaarDownloadsControlTest, SuccessReplyIsANonEmptyVersionedObject) {
  std::optional<base::Value> reply =
      base::JSONReader::Read(Downloads::ControlReply(), base::JSON_PARSE_RFC);
  ASSERT_TRUE(reply && reply->is_dict());
  EXPECT_EQ(reply->GetDict().FindInt("schemaVersion"), 1);
}

TEST(ShaarDownloadsControlTest, RejectedControlLeavesNoSuccessPayload) {
  Downloads downloads(nullptr, "profile-id", "", nullptr, nullptr);
  std::string payload = "stale";
  std::string error;
  EXPECT_FALSE(downloads.Handle(
      SHAAR_OP_DOWNLOAD_CONTROL,
      R"({"schemaVersion":1,"downloadId":"guid-1","action":"pause"})", &payload, &error));
  EXPECT_EQ(error, "SHAAR_NOT_READY");
  EXPECT_TRUE(payload.empty());
}

void RegisterPromptPref(TestingPrefServiceSimple* prefs, bool prompt_by_default) {
  prefs->registry()->RegisterBooleanPref(prefs::kPromptForDownload, prompt_by_default);
}

TEST(ShaarDownloadsDirectoryTest, FreshProfileDownloadsWithoutSavePanel) {
  content::BrowserTaskEnvironment task_environment;
  TestingProfile profile;
  EXPECT_FALSE(profile.GetPrefs()->GetBoolean(prefs::kPromptForDownload));
}

TEST(ShaarDownloadsDirectoryTest, ClearsUngoogledSavePromptDefault) {
  TestingPrefServiceSimple prefs;
  RegisterPromptPref(&prefs, true);
  std::string error;
  EXPECT_TRUE(prefs.GetBoolean(prefs::kPromptForDownload));

  EXPECT_TRUE(Downloads::SuppressDownloadSavePrompt(&prefs, &error));
  EXPECT_FALSE(prefs.GetBoolean(prefs::kPromptForDownload));

  EXPECT_TRUE(Downloads::SuppressDownloadSavePrompt(&prefs, &error));
  EXPECT_FALSE(prefs.GetBoolean(prefs::kPromptForDownload));
}

TEST(ShaarDownloadsDirectoryTest, LeavesManagedSavePromptToPolicy) {
  TestingPrefServiceSimple prompting;
  RegisterPromptPref(&prompting, false);
  prompting.SetManagedPref(prefs::kPromptForDownload, base::Value(true));
  std::string error;
  EXPECT_FALSE(Downloads::SuppressDownloadSavePrompt(&prompting, &error));
  EXPECT_EQ(error, "SHAAR_POLICY_BLOCKED");
  EXPECT_TRUE(prompting.GetBoolean(prefs::kPromptForDownload));

  TestingPrefServiceSimple silent;
  RegisterPromptPref(&silent, true);
  silent.SetManagedPref(prefs::kPromptForDownload, base::Value(false));
  EXPECT_TRUE(Downloads::SuppressDownloadSavePrompt(&silent, &error));
  EXPECT_FALSE(silent.GetBoolean(prefs::kPromptForDownload));
}

TEST(ShaarDownloadsDirectoryTest, RejectsMissingPromptPreferences) {
  std::string error = "unchanged";
  EXPECT_FALSE(Downloads::SuppressDownloadSavePrompt(nullptr, &error));
  EXPECT_EQ(error, "SHAAR_NOT_READY");
  EXPECT_FALSE(Downloads::SuppressDownloadSavePrompt(nullptr, nullptr));
}

}  // namespace
}  // namespace shaar
