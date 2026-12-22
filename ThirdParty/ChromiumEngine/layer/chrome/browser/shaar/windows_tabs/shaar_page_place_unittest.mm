// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Tests the patches about the place of Chromium's page view: who decides whether
// the page is visible, and the area in which the view gets mouse moves.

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
#import "ui/base/cocoa/base_view.h"

// Counts the areas that the view asks AppKit to send mouse moves for.
@interface ShaarMouseAreaView : BaseView
@property(nonatomic) int areas;
@end

@implementation ShaarMouseAreaView
- (void)addTrackingArea:(NSTrackingArea*)area {
  ++self.areas;
  [super addTrackingArea:area];
}
@end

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

class MouseAreaTest : public testing::Test {
 protected:
  MouseAreaTest() {
    for (NSView* pane in @[ left_, right_ ]) {
      [window_.contentView addSubview:pane];
    }
    [page_ addSubview:view_];
    [left_ addSubview:page_];
    [view_ setAreas:0];
  }

  // The view has one area, which is new since `before`.
  void ExpectOneNewArea(NSTrackingArea* before) {
    EXPECT_EQ(view_.areas, 1);
    EXPECT_EQ(view_.trackingAreas.count, 1u);
    EXPECT_NE(view_.trackingAreas.firstObject, before);
  }

  static constexpr NSRect kFrame = {{0, 0}, {400, 300}};
  ShaarVisibilityProbeWindow* window_ =
      [ShaarVisibilityProbeWindow probeWindow];
  ShaarVisibilityProbeWindow* other_window_ =
      [ShaarVisibilityProbeWindow probeWindow];
  NSView* left_ = [[NSView alloc] initWithFrame:kFrame];
  NSView* right_ = [[NSView alloc] initWithFrame:kFrame];
  NSView* page_ = [[NSView alloc] initWithFrame:kFrame];
  ShaarMouseAreaView* view_ =
      [[ShaarMouseAreaView alloc] initWithFrame:kFrame tracking:YES];
};

TEST_F(MouseAreaTest, EveryNewPlaceRenewsTheAreaOnce) {
  NSView* container = [[NSView alloc] initWithFrame:kFrame];
  NSArray<void (^)()>* moves = @[
    // To another pane, as the app does it.
    ^{
      [page_ removeFromSuperview];
      [right_ addSubview:page_];
    },
    // Within the window, without leaving it.
    ^{
      [left_ addSubview:page_];
    },
    // Together with its pane.
    ^{
      [right_ addSubview:left_];
    },
    // Into a container that comes into the window later.
    ^{
      [page_ removeFromSuperview];
      [container addSubview:page_];
      [window_.contentView addSubview:container];
    },
    // To another window and back.
    ^{
      [other_window_.contentView addSubview:page_];
    },
    ^{
      [window_.contentView addSubview:page_];
    },
  ];
  for (NSUInteger index = 0; index < moves.count; ++index) {
    SCOPED_TRACE(index);
    NSTrackingArea* before = view_.trackingAreas.firstObject;
    view_.areas = 0;
    moves[index]();
    ExpectOneNewArea(before);
  }
}

TEST_F(MouseAreaTest, HiddenViewGetsItsAreaWhenItIsShown) {
  NSTrackingArea* before = view_.trackingAreas.firstObject;
  page_.hidden = YES;
  [page_ removeFromSuperview];
  [right_ addSubview:page_];
  EXPECT_EQ(view_.areas, 0);
  page_.hidden = NO;
  ExpectOneNewArea(before);
}

TEST_F(MouseAreaTest, ViewThatStaysKeepsItsArea) {
  NSTrackingArea* before = view_.trackingAreas.firstObject;
  [left_ addSubview:page_];
  page_.frame = NSMakeRect(20, 20, 200, 150);
  EXPECT_EQ(view_.areas, 0);
  EXPECT_EQ(view_.trackingAreas.firstObject, before);
}

}  // namespace
}  // namespace shaar::windows_tabs
