// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Tests the patch that takes page visibility away from Chromium's page view.

#include "content/public/browser/shaar_page_place.h"

#import <AppKit/AppKit.h>

#include <vector>

#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#import "chrome/browser/shaar/windows_tabs/shaar_visibility_probe_window.h"
#import "content/app_shim_remote_cocoa/web_contents_occlusion_checker_mac.h"
#import "content/app_shim_remote_cocoa/web_contents_view_cocoa.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/test/test_renderer_host.h"
#include "testing/gmock/include/gmock/gmock.h"
#include "testing/gtest/include/gtest/gtest.h"

namespace shaar::windows_tabs {
namespace {

using content::Visibility;
using testing::ElementsAre;
using testing::IsEmpty;

WebContentsViewCocoa* ViewOf(content::WebContents* contents) {
  return static_cast<WebContentsViewCocoa*>(
      contents->GetNativeView().GetNativeNSView());
}

class Changes final : public content::WebContentsObserver {
 public:
  explicit Changes(content::WebContents* contents)
      : WebContentsObserver(contents) {}
  void OnVisibilityChanged(Visibility visibility) override {
    seen.push_back(visibility);
  }
  std::vector<Visibility> seen;
};

class PagePlaceTest : public content::RenderViewHostTestHarness {
 protected:
  Visibility visibility() { return web_contents()->GetVisibility(); }

  ShaarVisibilityProbeWindow* window_ =
      [ShaarVisibilityProbeWindow probeWindow];
};

TEST_F(PagePlaceTest, TakingAPageOverCancelsAWaitingChromiumDelay) {
  [window_ probeOrderInReportedVisible:YES];
  [window_ setOccluded:YES];
  [window_.contentView addSubview:ViewOf(web_contents())];
  ASSERT_TRUE(
      [ViewOf(web_contents()) willSetWebContentsOccludedAfterDelayForTesting]);
  content::SetPagePlaceChangedCallback(web_contents(), base::DoNothing());
  EXPECT_FALSE(
      [ViewOf(web_contents()) willSetWebContentsOccludedAfterDelayForTesting]);
}

TEST_F(PagePlaceTest, ChromiumOnlyReportsThePlaceOfAPageItGaveUp) {
  int places = 0;
  content::SetPagePlaceChangedCallback(
      web_contents(), base::BindRepeating([](int* places) { ++*places; },
                                          base::Unretained(&places)));
  web_contents()->UpdateWebContentsVisibility(Visibility::VISIBLE);
  Changes changes(web_contents());
  [window_ probeOrderInReportedVisible:YES];
  [window_.contentView addSubview:ViewOf(web_contents())];
  EXPECT_GT(places, 0);
  [window_ setOccluded:YES];
  EXPECT_FALSE(
      [ViewOf(web_contents()) willSetWebContentsOccludedAfterDelayForTesting]);
  ViewOf(web_contents()).hidden = YES;
  EXPECT_THAT(changes.seen, IsEmpty());

  content::SetPagePlaceChangedCallback(web_contents(), {});
  EXPECT_THAT(changes.seen, ElementsAre(Visibility::HIDDEN));
}

TEST_F(PagePlaceTest, ChromiumStillDecidesForOtherPages) {
  [window_ probeOrderInReportedVisible:YES];
  [window_.contentView addSubview:ViewOf(web_contents())];
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  [window_ setOccluded:YES];
  EXPECT_TRUE(
      [ViewOf(web_contents()) willSetWebContentsOccludedAfterDelayForTesting]);
  [ViewOf(web_contents()) performDelayedSetWebContentsOccluded];
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
  [ViewOf(web_contents()) removeFromSuperview];
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
}

TEST_F(PagePlaceTest, ChromiumCheckerClearsAWindowWithoutAPage) {
  ShaarVisibilityProbeWindow* with_page =
      [ShaarVisibilityProbeWindow probeWindow];
  [with_page.contentView addSubview:ViewOf(web_contents())];
  ScopedOrderedWindows ordered(@[ window_, with_page ]);
  for (ShaarVisibilityProbeWindow* window in @[ window_, with_page ]) {
    window.probeVisible = YES;
    [window setOccluded:YES];
  }
  [[WebContentsOcclusionCheckerMac sharedInstance]
      performOcclusionStateUpdates];
  EXPECT_FALSE(window_.occluded);
  EXPECT_TRUE(with_page.occluded);

  // Windows in a fullscreen change are still left alone.
  [window_ setOccluded:YES];
  [window_ probePost:NSWindowWillEnterFullScreenNotification];
  [[WebContentsOcclusionCheckerMac sharedInstance]
      performOcclusionStateUpdates];
  EXPECT_TRUE(window_.occluded);
  [window_ probePost:NSWindowDidEnterFullScreenNotification];
}

}  // namespace
}  // namespace shaar::windows_tabs
