// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include <memory>

#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/content_settings/sound_content_setting_observer.h"
#include "chrome/browser/shaar/media/shaar_media.h"
#include "chrome/browser/ui/tabs/tab_enums.h"
#include "chrome/browser/ui/tabs/tab_muted_utils.h"
#include "chrome/test/base/testing_profile.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/content_settings/core/common/content_settings.h"
#include "components/content_settings/core/common/content_settings_types.h"
#include "components/tabs/public/mock_tab_interface.h"
#include "content/public/browser/web_contents.h"
#include "content/public/test/mock_render_process_host.h"
#include "content/public/test/navigation_simulator.h"
#include "content/public/test/test_renderer_host.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "url/gurl.h"

namespace shaar::media {
namespace {

constexpr char kSite[] = "https://site.test/";
constexpr char kOtherSite[] = "https://other.test/";

// A tab with Chromium's observer, which looks at the mute after every page.
class TabMuteTest : public content::RenderViewHostTestHarness {
 protected:
  void SetUp() override {
    content::RenderViewHostTestHarness::SetUp();
    observer_ =
        std::make_unique<SoundContentSettingObserver>(tab_, web_contents());
    Load(kSite);
  }

  void TearDown() override {
    observer_.reset();
    content::RenderViewHostTestHarness::TearDown();
  }

  std::unique_ptr<content::BrowserContext> CreateBrowserContext() override {
    return std::make_unique<TestingProfile>();
  }

  void Load(const char* url) {
    content::NavigationSimulator::NavigateAndCommitFromBrowser(web_contents(),
                                                               GURL(url));
  }

  // What Chromium does with a tab that is put to sleep: new contents, and a new
  // observer for them.
  void FallAsleep() {
    std::unique_ptr<content::WebContents> sleeping = CreateTestWebContents();
    // They never have the mute by themselves, which is why it is carried over.
    EXPECT_FALSE(sleeping->IsAudioMuted());
    CarryMuteOver(web_contents(), sleeping.get());
    observer_.reset();
    SetContents(std::move(sleeping));
    observer_ =
        std::make_unique<SoundContentSettingObserver>(tab_, web_contents());
  }

  void BlockSoundOf(const char* url) {
    HostContentSettingsMapFactory::GetForProfile(
        Profile::FromBrowserContext(browser_context()))
        ->SetContentSettingDefaultScope(GURL(url), GURL(url),
                                        ContentSettingsType::SOUND,
                                        CONTENT_SETTING_BLOCK);
  }

  bool IsMuted() { return web_contents()->IsAudioMuted(); }

 private:
  tabs::MockTabInterface tab_;
  std::unique_ptr<SoundContentSettingObserver> observer_;
};

TEST_F(TabMuteTest, ChangeOfTheUserOutlivesThePage) {
  SetTabMuted(web_contents(), true);
  Load(kOtherSite);
  EXPECT_TRUE(IsMuted());
  Load(kSite);
  EXPECT_TRUE(IsMuted());

  SetTabMuted(web_contents(), false);
  Load(kOtherSite);
  EXPECT_FALSE(IsMuted());
}

// Why the reason is needed.
TEST_F(TabMuteTest, ChromiumTakesAMuteWithoutReasonBack) {
  web_contents()->SetAudioMuted(true);
  Load(kOtherSite);
  EXPECT_FALSE(IsMuted());
}

TEST_F(TabMuteTest, SoundSettingOfASiteStillCounts) {
  BlockSoundOf(kOtherSite);
  Load(kOtherSite);
  EXPECT_TRUE(IsMuted());
  Load(kSite);
  EXPECT_FALSE(IsMuted());

  // The user may listen for once. The next page of the site is silent again.
  Load(kOtherSite);
  SetTabMuted(web_contents(), false);
  EXPECT_FALSE(IsMuted());
  Load(kOtherSite);
  EXPECT_TRUE(IsMuted());

  // A mute of the user stays when the tab leaves the site.
  SetTabMuted(web_contents(), true);
  Load(kSite);
  EXPECT_TRUE(IsMuted());
}

TEST_F(TabMuteTest, SleepingTabStaysMuted) {
  SetTabMuted(web_contents(), true);
  FallAsleep();
  EXPECT_TRUE(IsMuted());

  // The page that wakes it up, and another one.
  Load(kSite);
  EXPECT_TRUE(IsMuted());
  Load(kOtherSite);
  EXPECT_TRUE(IsMuted());

  SetTabMuted(web_contents(), false);
  FallAsleep();
  Load(kSite);
  EXPECT_FALSE(IsMuted());
}

// A crash needs no help: the tab keeps its contents.
TEST_F(TabMuteTest, CrashKeepsTheMute) {
  SetTabMuted(web_contents(), true);
  process()->SimulateCrash();
  EXPECT_TRUE(IsMuted());
  Load(kSite);
  EXPECT_TRUE(IsMuted());
}

TEST_F(TabMuteTest, SoundSettingStillDecidesAfterSleep) {
  BlockSoundOf(kSite);
  Load(kSite);
  FallAsleep();
  EXPECT_TRUE(IsMuted());
  Load(kOtherSite);
  EXPECT_FALSE(IsMuted());
}

TEST_F(TabMuteTest, SleepKeepsTheMuteOfAnExtension) {
  SetTabAudioMuted(web_contents(), true, TabMutedReason::kExtension, "helper");
  FallAsleep();
  EXPECT_TRUE(IsMuted());
  EXPECT_EQ(GetTabAudioMutedReason(web_contents()), TabMutedReason::kExtension);
  EXPECT_EQ(LastMuteMetadata::FromWebContents(web_contents())->extension_id,
            "helper");
}

}  // namespace
}  // namespace shaar::media
