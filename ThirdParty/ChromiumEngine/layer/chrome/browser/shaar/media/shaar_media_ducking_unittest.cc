// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include <memory>

#include "base/run_loop.h"
#include "base/test/scoped_feature_list.h"
#include "base/test/task_environment.h"
#include "base/time/time.h"
#include "chrome/browser/shaar/media/shaar_media.h"
#include "chrome/test/base/testing_profile.h"
#include "content/browser/media/session/media_session_impl.h"
#include "content/browser/media/session/mock_media_session_player_observer.h"
#include "content/public/browser/media_session_service.h"
#include "content/public/browser/web_contents.h"
#include "content/public/test/navigation_simulator.h"
#include "content/public/test/test_renderer_host.h"
#include "content/public/test/web_contents_tester.h"
#include "media/base/media_content_type.h"
#include "mojo/public/cpp/bindings/remote.h"
#include "services/media_session/public/cpp/features.h"
#include "services/media_session/public/mojom/audio_focus.mojom.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "url/gurl.h"

namespace shaar::media {
namespace {

class ShaarMediaDuckingTest : public content::RenderViewHostTestHarness {
 public:
  ShaarMediaDuckingTest()
      : content::RenderViewHostTestHarness(
            base::test::TaskEnvironment::TimeSource::MOCK_TIME) {}

 protected:
  void SetUp() override {
    scoped_feature_list_.InitWithFeatures(
        {media_session::features::kMediaSessionService,
         media_session::features::kAudioFocusEnforcement},
        {});
    content::RenderViewHostTestHarness::SetUp();

    content::GetMediaSessionService().BindAudioFocusManager(
        audio_focus_remote_.BindNewPipeAndPassReceiver());
    audio_focus_remote_->SetEnforcementMode(
        media_session::mojom::EnforcementMode::kDefault);
    audio_focus_remote_.FlushForTesting();
  }

  void TearDown() override {
    if (audio_focus_remote_.is_bound()) {
      audio_focus_remote_->SetEnforcementMode(
          media_session::mojom::EnforcementMode::kDefault);
      audio_focus_remote_.FlushForTesting();
    }
    audio_focus_remote_.reset();
    content::RenderViewHostTestHarness::TearDown();
    scoped_feature_list_.Reset();
  }

  std::unique_ptr<content::BrowserContext> CreateBrowserContext() override {
    return std::make_unique<TestingProfile>();
  }

  void FlushAudioFocus() {
    audio_focus_remote_.FlushForTesting();
    base::RunLoop().RunUntilIdle();
  }

  base::test::ScopedFeatureList scoped_feature_list_;
  mojo::Remote<media_session::mojom::AudioFocusManager> audio_focus_remote_;
};

TEST_F(ShaarMediaDuckingTest,
       EmbedderMultiplierSurvivesFocusChurnNewPlayersNavigationAndStacking) {
  // Two real WebContents with two real MediaSessionImpl instances sharing the
  // real AudioFocusManager.
  std::unique_ptr<content::WebContents> tab_a = CreateTestWebContents();
  std::unique_ptr<content::WebContents> tab_b = CreateTestWebContents();
  content::NavigationSimulator::NavigateAndCommitFromBrowser(
      tab_a.get(), GURL("https://site-a.test/"));
  content::NavigationSimulator::NavigateAndCommitFromBrowser(
      tab_b.get(), GURL("https://site-b.test/"));

  content::MediaSessionImpl* session_a =
      content::MediaSessionImpl::Get(tab_a.get());
  content::MediaSessionImpl* session_b =
      content::MediaSessionImpl::Get(tab_b.get());
  ASSERT_NE(session_a, nullptr);
  ASSERT_NE(session_b, nullptr);

  auto observer_a = std::make_unique<content::MockMediaSessionPlayerObserver>(
      tab_a->GetPrimaryMainFrame(), ::media::MediaContentType::kPersistent);
  auto observer_b = std::make_unique<content::MockMediaSessionPlayerObserver>(
      tab_b->GetPrimaryMainFrame(), ::media::MediaContentType::kPersistent);

  const int player_a1 = observer_a->StartNewPlayer();
  ASSERT_TRUE(session_a->AddPlayer(observer_a.get(), player_a1));
  const int player_b1 = observer_b->StartNewPlayer();
  ASSERT_TRUE(session_b->AddPlayer(observer_b.get(), player_b1));
  FlushAudioFocus();

  EXPECT_DOUBLE_EQ(observer_a->GetVolumeMultiplier(player_a1), 1.0);
  EXPECT_DOUBLE_EQ(observer_b->GetVolumeMultiplier(player_b1), 1.0);

  // 1. SetEmbedderVolumeMultiplier(0.1) via ShaarDuckingController -> both
  // observers receive 0.1.
  SetTabDucking(tab_a.get(), 0.1);
  SetTabDucking(tab_b.get(), 0.1);
  EXPECT_NEAR(observer_a->GetVolumeMultiplier(player_a1), 0.1, 1e-6);
  EXPECT_NEAR(observer_b->GetVolumeMultiplier(player_b1), 0.1, 1e-6);

  // 2. A 3rd session requests and abandons audio focus (including transient
  // ducking focus) -> first two observers STILL have 0.1.
  {
    std::unique_ptr<content::WebContents> tab_c = CreateTestWebContents();
    content::NavigationSimulator::NavigateAndCommitFromBrowser(
        tab_c.get(), GURL("https://site-c.test/"));
    content::MediaSessionImpl* session_c =
        content::MediaSessionImpl::Get(tab_c.get());
    ASSERT_NE(session_c, nullptr);

    auto observer_c = std::make_unique<content::MockMediaSessionPlayerObserver>(
        tab_c->GetPrimaryMainFrame(), ::media::MediaContentType::kTransient);
    const int player_c = observer_c->StartNewPlayer();
    ASSERT_TRUE(session_c->AddPlayer(observer_c.get(), player_c));
    FlushAudioFocus();

    session_c->RemovePlayer(observer_c.get(), player_c);
    FlushAudioFocus();
  }
  EXPECT_NEAR(observer_a->GetVolumeMultiplier(player_a1), 0.1, 1e-6);
  EXPECT_NEAR(observer_b->GetVolumeMultiplier(player_b1), 0.1, 1e-6);

  // 3. A new player added to the 1st session (both persistent and one-shot)
  // immediately receives 0.1.
  const int player_a2 = observer_a->StartNewPlayer();
  ASSERT_TRUE(session_a->AddPlayer(observer_a.get(), player_a2));
  EXPECT_NEAR(observer_a->GetVolumeMultiplier(player_a2), 0.1, 1e-6);

  auto oneshot_a = std::make_unique<content::MockMediaSessionPlayerObserver>(
      tab_a->GetPrimaryMainFrame(), ::media::MediaContentType::kOneShot);
  const int player_a_oneshot = oneshot_a->StartNewPlayer();
  ASSERT_TRUE(session_a->AddPlayer(oneshot_a.get(), player_a_oneshot));
  EXPECT_NEAR(oneshot_a->GetVolumeMultiplier(player_a_oneshot), 0.1, 1e-6);

  // 4. Navigation inside 1st session -> embedder multiplier stays 0.1 and a
  // player started after navigation receives 0.1.
  session_a->RemovePlayers(observer_a.get());
  session_a->RemovePlayers(oneshot_a.get());
  content::NavigationSimulator::NavigateAndCommitFromBrowser(
      tab_a.get(), GURL("https://site-a-next.test/"));
  auto observer_a_nav =
      std::make_unique<content::MockMediaSessionPlayerObserver>(
          tab_a->GetPrimaryMainFrame(), ::media::MediaContentType::kPersistent);
  const int player_a_nav = observer_a_nav->StartNewPlayer();
  ASSERT_TRUE(session_a->AddPlayer(observer_a_nav.get(), player_a_nav));
  EXPECT_NEAR(observer_a_nav->GetVolumeMultiplier(player_a_nav), 0.1, 1e-6);

  // 5. Chromium's own StartDucking() (0.2) stacks multiplicatively on top of
  // embedder 0.1 -> 0.02, and StopDucking() returns to 0.1.
  session_a->SetDuckingVolumeMultiplier(0.2);
  session_a->StartDucking();
  EXPECT_NEAR(observer_a_nav->GetVolumeMultiplier(player_a_nav), 0.02, 1e-6);
  session_a->StopDucking();
  EXPECT_NEAR(observer_a_nav->GetVolumeMultiplier(player_a_nav), 0.1, 1e-6);

  // 6. Unducking via ShaarDuckingController soft-ramps tab_a back to 1.0, and
  // SetEmbedderVolumeMultiplier(1.0) immediately restores tab_b to 1.0.
  SetTabDucking(tab_a.get(), 1.0);
  // Halfway through the 10 x 25ms ramp, multiplier is between 0.1 and 1.0.
  task_environment()->FastForwardBy(base::Milliseconds(125));
  const double mid_ramp = observer_a_nav->GetVolumeMultiplier(player_a_nav);
  EXPECT_GT(mid_ramp, 0.1);
  EXPECT_LT(mid_ramp, 1.0);
  // After the full 250ms ramp completes, multiplier is back to 1.0.
  task_environment()->FastForwardBy(base::Milliseconds(200));
  EXPECT_DOUBLE_EQ(observer_a_nav->GetVolumeMultiplier(player_a_nav), 1.0);

  session_b->SetEmbedderVolumeMultiplier(1.0);
  EXPECT_DOUBLE_EQ(observer_b->GetVolumeMultiplier(player_b1), 1.0);

  session_a->RemovePlayers(observer_a_nav.get());
  session_b->RemovePlayers(observer_b.get());
}

}  // namespace
}  // namespace shaar::media
