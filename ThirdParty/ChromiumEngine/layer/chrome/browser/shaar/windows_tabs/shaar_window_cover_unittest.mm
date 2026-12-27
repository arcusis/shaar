// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/windows_tabs/shaar_window_cover.h"

#import <AppKit/AppKit.h>

#include <optional>
#include <utility>
#include <vector>

#include "base/test/task_environment.h"
#include "chrome/browser/shaar/windows_tabs/shaar_page_view_host.h"
#include "chrome/browser/shaar/windows_tabs/shaar_page_visibility.h"
#import "chrome/browser/shaar/windows_tabs/shaar_visibility_probe_window.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/test/test_renderer_host.h"
#include "testing/gtest/include/gtest/gtest.h"

namespace shaar::windows_tabs {
namespace {

using content::Visibility;

constexpr NSRect kFrame = {{100, 100}, {800, 600}};

// A browser window that covers everything behind it in `frame`.
WindowFacts BrowserWindow(NSRect frame = kFrame) {
  return {.frame = frame,
          .hosts_pages = true,
          .on_screen = true,
          .on_active_space = true,
          .opaque = true};
}

bool Covers(WindowFacts front, WindowFacts back = BrowserWindow()) {
  return FindCoveringWindow(std::vector{front, back}, 1).has_value();
}

TEST(ShaarWindowCoverTest, LargerOrEqualWindowInFrontCovers) {
  EXPECT_TRUE(Covers(BrowserWindow()));
  EXPECT_TRUE(Covers(BrowserWindow(NSInsetRect(kFrame, -1, -1))));
}

TEST(ShaarWindowCoverTest, WindowThatIsSmallerOnOneSideDoesNotCover) {
  for (NSRect frame : {NSMakeRect(101, 100, 799, 600),
                       NSMakeRect(100, 101, 800, 599),
                       NSMakeRect(100, 100, 799, 600),
                       NSMakeRect(100, 100, 800, 599)}) {
    EXPECT_FALSE(Covers(BrowserWindow(frame)));
  }
}

TEST(ShaarWindowCoverTest, KeyOrMainWindowIsNeverCovered) {
  WindowFacts back = BrowserWindow();
  back.key_or_main = true;
  EXPECT_FALSE(Covers(BrowserWindow(), back));
}

TEST(ShaarWindowCoverTest, OnlyASettledBrowserWindowCovers) {
  WindowFacts panel = BrowserWindow();
  panel.hosts_pages = false;
  EXPECT_FALSE(Covers(panel));
  WindowFacts sheet = BrowserWindow();
  sheet.child_or_sheet = true;
  EXPECT_FALSE(Covers(sheet));
  WindowFacts off_screen = BrowserWindow();
  off_screen.on_screen = false;
  EXPECT_FALSE(Covers(off_screen));
  WindowFacts other_space = BrowserWindow();
  other_space.on_active_space = false;
  EXPECT_FALSE(Covers(other_space));
  WindowFacts fullscreen_change = BrowserWindow();
  fullscreen_change.in_fullscreen_change = true;
  EXPECT_FALSE(Covers(fullscreen_change));
  WindowFacts transparent = BrowserWindow();
  transparent.opaque = false;
  EXPECT_FALSE(Covers(transparent));
}

TEST(ShaarWindowCoverTest, OnlyWindowsInFrontCount) {
  const std::vector windows{BrowserWindow(NSMakeRect(0, 0, 10, 10)),
                            BrowserWindow(), BrowserWindow()};
  EXPECT_EQ(FindCoveringWindow(windows, 0), std::nullopt);
  EXPECT_EQ(FindCoveringWindow(windows, 1), std::nullopt);
  EXPECT_EQ(FindCoveringWindow(windows, 2), 1u);
}

TEST(ShaarWindowCoverTest, ReadsTransparencyFromTheWindow) {
  ShaarVisibilityProbeWindow* window = [ShaarVisibilityProbeWindow probeWindow];
  EXPECT_TRUE(ReadWindowFacts(window).opaque);
  window.alphaValue = 0.9;
  EXPECT_FALSE(ReadWindowFacts(window).opaque);
  window.alphaValue = 1;
  window.ignoresMouseEvents = YES;
  EXPECT_FALSE(ReadWindowFacts(window).opaque);
  window.ignoresMouseEvents = NO;
  window.opaque = NO;
  EXPECT_FALSE(ReadWindowFacts(window).opaque);
}

TEST(ShaarWindowCoverTest, HostWindowTellsWhenItsTransparencyChanges) {
  PageViewHost host(kFrame);
  __block int told = 0;
  id observer = [NSNotificationCenter.defaultCenter
      addObserverForName:kPageHostWindowOrderedNotification
                  object:host.window()
                   queue:nil
              usingBlock:^(NSNotification*) { ++told; }];
  host.window().alphaValue = 0.5;
  EXPECT_EQ(told, 1);
  host.window().opaque = NO;
  EXPECT_EQ(told, 2);
  host.window().ignoresMouseEvents = YES;
  EXPECT_EQ(told, 3);
  [NSNotificationCenter.defaultCenter removeObserver:observer];
}

// A page in a window behind another Shaar window of the same size.
class CoveredPageTest : public content::RenderViewHostTestHarness {
 protected:
  CoveredPageTest()
      : RenderViewHostTestHarness(
            base::test::TaskEnvironment::TimeSource::MOCK_TIME) {}

  void SetUp() override {
    RenderViewHostTestHarness::SetUp();
    for (ShaarVisibilityProbeWindow* window in @[ front_, back_ ])
      [window probeOrderInReportedVisible:YES];
    NSView* view = web_contents()->GetNativeView().GetNativeNSView();
    ASSERT_TRUE(back_host_.Attach(view));
    back_host_.SetSelectedWebContents(web_contents());
    [front_ probePost:kPageHostWindowOrderedNotification];
    ASSERT_EQ(visibility(), Visibility::VISIBLE);
  }

  void WaitUntilCovered() {
    task_environment()->FastForwardBy(WindowVisibility::kCoverLimit);
    ASSERT_EQ(visibility(), Visibility::OCCLUDED);
  }
  void ExpectVisibleForGood() {
    EXPECT_EQ(visibility(), Visibility::VISIBLE);
    task_environment()->FastForwardBy(base::Seconds(5));
    EXPECT_EQ(visibility(), Visibility::VISIBLE);
  }
  Visibility visibility() { return web_contents()->GetVisibility(); }

  ShaarVisibilityProbeWindow* front_ = [ShaarVisibilityProbeWindow probeWindow];
  ShaarVisibilityProbeWindow* back_ = [ShaarVisibilityProbeWindow probeWindow];
  ScopedOrderedWindows ordered_{@[ front_, back_ ]};
  std::optional<PageViewHost> front_host_{std::in_place, kFrame, front_};
  PageViewHost back_host_{kFrame, back_};
};

TEST_F(CoveredPageTest, CountsOnlyAfterOneSecond) {
  task_environment()->FastForwardBy(WindowVisibility::kCoverLimit -
                                    base::Milliseconds(1));
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  WaitUntilCovered();
}

TEST_F(CoveredPageTest, DefersCoverChangesUntilLiveResizeEnds) {
  WaitUntilCovered();
  front_.probeLiveResize = YES;
  [front_ probePost:NSWindowWillStartLiveResizeNotification];
  [front_ setFrame:NSInsetRect(front_.frame, 50, 50) display:NO];
  [front_ probePost:NSWindowDidResizeNotification];
  [back_ probePost:NSWindowDidChangeOcclusionStateNotification];
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
  front_.probeLiveResize = NO;
  [front_ probePost:NSWindowDidEndLiveResizeNotification];
  ExpectVisibleForGood();
}

TEST_F(CoveredPageTest, FrontWindowStaysVisible) {
  ordered_.Set(@[ back_, front_ ]);
  [back_ probePost:kPageHostWindowOrderedNotification];
  ExpectVisibleForGood();
}

TEST_F(CoveredPageTest, BecomingKeyOrMainShowsThePageAtOnce) {
  for (auto [become, resign] :
       {std::pair(NSWindowDidBecomeKeyNotification,
                  NSWindowDidResignKeyNotification),
        std::pair(NSWindowDidBecomeMainNotification,
                  NSWindowDidResignMainNotification)}) {
    WaitUntilCovered();
    back_.probeKey = YES;
    [back_ probePost:become];
    ExpectVisibleForGood();
    back_.probeKey = NO;
    [back_ probePost:resign];
    EXPECT_EQ(visibility(), Visibility::VISIBLE);
    WaitUntilCovered();
  }
}

// Each way to uncover a window, with the notification that reports it.
struct Uncover {
  const char* name;
  NSNotificationName notification;
  void (^change)(ShaarVisibilityProbeWindow* front);
};

class UncoveredPageTest : public CoveredPageTest,
                          public testing::WithParamInterface<Uncover> {};

TEST_P(UncoveredPageTest, ShowsThePageAtOnce) {
  WaitUntilCovered();
  GetParam().change(front_);
  [front_ probePost:GetParam().notification];
  ExpectVisibleForGood();
}

void (^const kMoveAway)(ShaarVisibilityProbeWindow*) =
    ^(ShaarVisibilityProbeWindow* front) {
      [front setFrame:NSOffsetRect(front.frame, 50, 0) display:NO];
    };
void (^const kMakeSmaller)(ShaarVisibilityProbeWindow*) =
    ^(ShaarVisibilityProbeWindow* front) {
      [front setFrame:NSInsetRect(front.frame, 50, 50) display:NO];
    };
void (^const kOrderOut)(ShaarVisibilityProbeWindow*) =
    ^(ShaarVisibilityProbeWindow* front) { front.probeVisible = NO; };

INSTANTIATE_TEST_SUITE_P(
    ,
    UncoveredPageTest,
    testing::Values(
        Uncover{"Move", NSWindowDidMoveNotification, kMoveAway},
        Uncover{"Resize", NSWindowDidResizeNotification, kMakeSmaller},
        Uncover{"Close", NSWindowWillCloseNotification, kOrderOut},
        Uncover{"OrderOut", kPageHostWindowOrderedNotification, kOrderOut},
        Uncover{"Minimize", NSWindowDidMiniaturizeNotification,
                ^(ShaarVisibilityProbeWindow* front) {
                  front.probeMiniaturized = YES;
                }},
        Uncover{"Transparent", kPageHostWindowOrderedNotification,
                ^(ShaarVisibilityProbeWindow* front) {
                  front.alphaValue = 0.5;
                }},
        Uncover{"FullscreenStart", NSWindowWillEnterFullScreenNotification,
                ^(ShaarVisibilityProbeWindow* front) {
                  front.probeOnOtherSpace = YES;
                }},
        Uncover{"Covered", NSWindowDidChangeOcclusionStateNotification,
                ^(ShaarVisibilityProbeWindow* front) {
                  front.probeOcclusion = 0;
                }}),
    [](const testing::TestParamInfo<Uncover>& info) {
      return info.param.name;
    });

// These report a change that may still go on, so the page is shown first.
class ChangingCoverTest : public CoveredPageTest,
                          public testing::WithParamInterface<Uncover> {};

TEST_P(ChangingCoverTest, ShowsThePageUntilTheChangeIsOver) {
  WaitUntilCovered();
  [front_ probePost:GetParam().notification];
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  // Still covered when the window has come to rest.
  WaitUntilCovered();
}

INSTANTIATE_TEST_SUITE_P(
    ,
    ChangingCoverTest,
    testing::Values(
        Uncover{"MoveStart", NSWindowWillMoveNotification, nil},
        Uncover{"Move", NSWindowDidMoveNotification, nil},
        Uncover{"ResizeStart", NSWindowWillStartLiveResizeNotification, nil},
        Uncover{"Resize", NSWindowDidResizeNotification, nil},
        Uncover{"ResizeEnd", NSWindowDidEndLiveResizeNotification, nil}),
    [](const testing::TestParamInfo<Uncover>& info) {
      return info.param.name;
    });

TEST_F(CoveredPageTest, AnimatedWindowNeverCovers) {
  for (int frame = 0; frame < 300; ++frame) {
    [front_ probePost:NSWindowDidMoveNotification];
    task_environment()->FastForwardBy(base::Milliseconds(16));
    ASSERT_EQ(visibility(), Visibility::VISIBLE);
  }
}

TEST_F(CoveredPageTest, ChangingSpacesShowsThePageAtOnce) {
  WaitUntilCovered();
  front_.probeOnOtherSpace = YES;
  [NSWorkspace.sharedWorkspace.notificationCenter
      postNotificationName:NSWorkspaceActiveSpaceDidChangeNotification
                    object:NSWorkspace.sharedWorkspace];
  ExpectVisibleForGood();
}

TEST_F(CoveredPageTest, DestroyedWindowNoLongerCovers) {
  WaitUntilCovered();
  front_host_.reset();
  ExpectVisibleForGood();
}

TEST_F(CoveredPageTest, MovingTheCoveredWindowShowsItsPageAtOnce) {
  WaitUntilCovered();
  [back_ setFrame:NSOffsetRect(back_.frame, 50, 0) display:NO];
  [back_ probePost:NSWindowDidMoveNotification];
  ExpectVisibleForGood();
}

TEST_F(CoveredPageTest, WindowWithoutPagesNeverCovers) {
  ShaarVisibilityProbeWindow* panel = [ShaarVisibilityProbeWindow probeWindow];
  panel.probeVisible = YES;
  panel.probeOcclusion = NSWindowOcclusionStateVisible;
  front_.probeVisible = NO;
  ordered_.Set(@[ panel, front_, back_ ]);
  [front_ probePost:kPageHostWindowOrderedNotification];
  ExpectVisibleForGood();
}

TEST_F(CoveredPageTest, OtherWindowsMayChangeWithoutShowingThePage) {
  ShaarVisibilityProbeWindow* other = [ShaarVisibilityProbeWindow probeWindow];
  [other setFrame:NSMakeRect(0, 0, 50, 50) display:NO];
  PageViewHost other_host(NSMakeRect(0, 0, 50, 50), other);
  ordered_.Set(@[ other, front_, back_ ]);
  WaitUntilCovered();
  [other probePost:NSWindowDidMoveNotification];
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
}

}  // namespace
}  // namespace shaar::windows_tabs
