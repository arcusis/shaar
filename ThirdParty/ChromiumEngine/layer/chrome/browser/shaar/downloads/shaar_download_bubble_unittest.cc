// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "base/files/file_path.h"
#include "base/functional/bind.h"
#include "base/memory/raw_ptr.h"
#include "base/test/scoped_command_line.h"
#include "base/time/time.h"
#include "chrome/browser/download/bubble/download_bubble_prefs.h"
#include "chrome/browser/download/bubble/download_bubble_update_service_factory.h"
#include "chrome/browser/download/chrome_download_manager_delegate.h"
#include "chrome/browser/download/download_core_service.h"
#include "chrome/browser/download/download_core_service_factory.h"
#include "chrome/browser/download/download_core_service_impl.h"
#include "chrome/browser/download/download_ui_controller.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/test/base/testing_profile.h"
#include "components/download/public/common/download_danger_type.h"
#include "components/download/public/common/mock_download_item.h"
#include "components/keyed_service/core/keyed_service.h"
#include "content/public/browser/download_item_utils.h"
#include "content/public/test/browser_task_environment.h"
#include "content/public/test/mock_download_manager.h"
#include "testing/gmock/include/gmock/gmock.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "url/gurl.h"

namespace shaar {
namespace {

using testing::_;
using testing::NiceMock;
using testing::Return;
using testing::ReturnRefOfCopy;

constexpr char kGuid[] = "14CA04AF-ECEC-4B13-8829-817477EFAB83";

std::unique_ptr<KeyedService> NoService(content::BrowserContext*) {
  return nullptr;
}

std::unique_ptr<KeyedService> CoreService(content::BrowserContext* context) {
  return std::make_unique<DownloadCoreServiceImpl>(
      Profile::FromBrowserContext(context));
}

// Patch 0188: Chromium opens no download window of its own inside Shaar, and
// the one thing its bubble did for held downloads still happens.
class ShaarDownloadBubbleTest : public testing::Test {
 protected:
  void SetUp() override {
    DownloadBubbleUpdateServiceFactory::GetInstance()->SetTestingFactory(
        &profile_, base::BindRepeating(&NoService));
    auto manager =
        std::make_unique<NiceMock<content::MockDownloadManager>>();
    manager_ = manager.get();
    ON_CALL(*manager_, GetBrowserContext()).WillByDefault(Return(&profile_));
    profile_.SetDownloadManagerForTesting(std::move(manager));
    DownloadCoreServiceFactory::GetInstance()
        ->SetTestingFactoryAndUse(&profile_, base::BindRepeating(&CoreService));
    DownloadCoreServiceFactory::GetForBrowserContext(&profile_)
        ->SetDownloadManagerDelegateForTesting(
            std::make_unique<ChromeDownloadManagerDelegate>(&profile_));
  }

  void TearDown() override {
    manager_ = nullptr;
    DownloadCoreServiceFactory::GetForBrowserContext(&profile_)
        ->SetDownloadManagerDelegateForTesting(nullptr);
  }

  void UseShaar() {
    command_line_.GetProcessCommandLine()->AppendSwitch("shaar-embedder");
  }

  std::unique_ptr<download::MockDownloadItem> Item(
      download::DownloadDangerType danger) {
    auto item = std::make_unique<NiceMock<download::MockDownloadItem>>();
    const base::FilePath path("/temporary/file.command");
    ON_CALL(*item, GetGuid()).WillByDefault(ReturnRefOfCopy(std::string(kGuid)));
    ON_CALL(*item, GetTargetFilePath()).WillByDefault(ReturnRefOfCopy(path));
    ON_CALL(*item, GetFullPath()).WillByDefault(ReturnRefOfCopy(path));
    ON_CALL(*item, GetURL()).WillByDefault(ReturnRefOfCopy(GURL()));
    ON_CALL(*item, GetOriginalUrl()).WillByDefault(ReturnRefOfCopy(GURL()));
    ON_CALL(*item, GetReferrerUrl()).WillByDefault(ReturnRefOfCopy(GURL()));
    ON_CALL(*item, GetTabUrl()).WillByDefault(ReturnRefOfCopy(GURL()));
    ON_CALL(*item, GetUrlChain())
        .WillByDefault(ReturnRefOfCopy(std::vector<GURL>()));
    ON_CALL(*item, GetState())
        .WillByDefault(Return(download::DownloadItem::IN_PROGRESS));
    ON_CALL(*item, GetDangerType()).WillByDefault(Return(danger));
    content::DownloadItemUtils::AttachInfoForTesting(item.get(), &profile_,
                                                     nullptr);
    ON_CALL(*manager_, GetDownloadByGuid(_)).WillByDefault(Return(item.get()));
    return item;
  }

  // Reports `item` to the controller the way the download manager does once
  // the target path is known.
  void Announce(DownloadUIController& controller,
                download::DownloadItem* item) {
    static_cast<download::AllDownloadItemNotifier::Observer&>(controller)
        .OnDownloadCreated(manager_, item);
  }

  base::test::ScopedCommandLine command_line_;
  content::BrowserTaskEnvironment task_environment_{
      base::test::TaskEnvironment::TimeSource::MOCK_TIME};
  TestingProfile profile_;
  raw_ptr<NiceMock<content::MockDownloadManager>> manager_ = nullptr;
};

TEST_F(ShaarDownloadBubbleTest, ShaarOpensNoChromiumDownloadWindows) {
  EXPECT_TRUE(download::MayOpenDownloadWindows());
  UseShaar();
  EXPECT_FALSE(download::MayOpenDownloadWindows());
}

// chrome.downloads.setUiOptions and the hidden toolbar's state read this one.
TEST_F(ShaarDownloadBubbleTest, DownloadUiStaysEnabledForExtensions) {
  UseShaar();
  EXPECT_TRUE(download::ShouldShowDownloadBubble(&profile_));
}

TEST_F(ShaarDownloadBubbleTest, HeldDownloadIsCancelledAfterAnHour) {
  UseShaar();
  auto item = Item(download::DOWNLOAD_DANGER_TYPE_DANGEROUS_FILE);
  DownloadUIController controller(manager_, nullptr);
  EXPECT_CALL(*item, Cancel(_)).Times(0);
  Announce(controller, item.get());
  task_environment_.FastForwardBy(base::Minutes(59));
  testing::Mock::VerifyAndClearExpectations(item.get());
  EXPECT_CALL(*item, Cancel(/*user_cancel=*/false));
  task_environment_.FastForwardBy(base::Minutes(1));
}

TEST_F(ShaarDownloadBubbleTest, SafeDownloadIsNotCancelled) {
  UseShaar();
  auto item = Item(download::DOWNLOAD_DANGER_TYPE_NOT_DANGEROUS);
  DownloadUIController controller(manager_, nullptr);
  EXPECT_CALL(*item, Cancel(_)).Times(0);
  Announce(controller, item.get());
  task_environment_.FastForwardBy(base::Hours(2));
}

// Outside Shaar the bubble still starts the hour when it lists the warning.
TEST_F(ShaarDownloadBubbleTest, ChromiumLeavesTheHourToItsBubble) {
  auto item = Item(download::DOWNLOAD_DANGER_TYPE_DANGEROUS_FILE);
  DownloadUIController controller(manager_, nullptr);
  EXPECT_CALL(*item, Cancel(_)).Times(0);
  Announce(controller, item.get());
  task_environment_.FastForwardBy(base::Hours(2));
}

}  // namespace
}  // namespace shaar
