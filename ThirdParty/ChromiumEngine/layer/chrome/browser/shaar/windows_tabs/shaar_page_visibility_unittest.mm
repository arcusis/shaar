// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/windows_tabs/shaar_page_visibility.h"

#import <AppKit/AppKit.h>

#include <algorithm>
#include <memory>
#include <vector>

#include "base/test/task_environment.h"
#include "chrome/browser/shaar/windows_tabs/shaar_page_view_binding.h"
#include "chrome/browser/shaar/windows_tabs/shaar_page_view_host.h"
#import "chrome/browser/shaar/windows_tabs/shaar_visibility_probe_window.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#import "components/remote_cocoa/app_shim/window_occlusion_checker_mac.h"
#import "content/app_shim_remote_cocoa/web_contents_view_cocoa.h"
#include "content/browser/renderer_host/page_lifecycle_state_manager.h"
#include "content/browser/renderer_host/render_view_host_impl.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/test/test_browser_context.h"
#include "content/public/test/test_renderer_host.h"
#include "content/public/test/web_contents_tester.h"
#include "testing/gmock/include/gmock/gmock.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "third_party/blink/public/mojom/page/page.mojom.h"
#include "url/gurl.h"

@interface ShaarDeferringVisibilityProbeWindow : ShaarVisibilityProbeWindow
@property(nonatomic) BOOL shaarDeferVisibilityUpdates;
@end

@implementation ShaarDeferringVisibilityProbeWindow
@synthesize shaarDeferVisibilityUpdates = _shaarDeferVisibilityUpdates;
@end

namespace shaar::windows_tabs {
namespace {

using content::Visibility;
using testing::Contains;
using testing::ElementsAre;
using testing::IsEmpty;
using testing::Not;

constexpr NSRect kFrame = {{0, 0}, {800, 600}};
constexpr base::TimeDelta kInstant = base::Milliseconds(1);

WebContentsViewCocoa* ViewOf(content::WebContents* contents) {
  return static_cast<WebContentsViewCocoa*>(
      contents->GetNativeView().GetNativeNSView());
}

// Runs Chromium's one-second delay now, if one is waiting.
void FinishChromiumDelay(content::WebContents* contents) {
  if ([ViewOf(contents) willSetWebContentsOccludedAfterDelayForTesting])
    [ViewOf(contents) performDelayedSetWebContentsOccluded];
}

void PostToApp(NSNotificationName name) {
  [NSNotificationCenter.defaultCenter postNotificationName:name object:NSApp];
}

void PostToWorkspace(NSNotificationName name) {
  [NSWorkspace.sharedWorkspace.notificationCenter
      postNotificationName:name
                    object:NSWorkspace.sharedWorkspace];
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

// Records what the page itself is told: every state that Chromium sends to its
// renderer, which becomes document.visibilityState.
class PageSide final : public content::PageLifecycleStateManager::TestDelegate {
 public:
  explicit PageSide(content::WebContents* contents)
      : manager_(static_cast<content::RenderViewHostImpl*>(
                     contents->GetPrimaryMainFrame()->GetRenderViewHost())
                     ->GetPageLifecycleStateManager()) {
    seen.push_back(manager_->CalculatePageLifecycleState()->visibility);
    manager_->SetDelegateForTesting(this);
  }
  ~PageSide() override {
    if (manager_)
      manager_->SetDelegateForTesting(nullptr);
  }
  void OnUpdateSentToRenderer(
      const blink::mojom::PageLifecycleState& state) override {
    seen.push_back(state.visibility);
  }
  void OnDeleted() override { manager_ = nullptr; }

  bool WasEverHidden() const {
    return std::ranges::contains(seen,
                                 blink::mojom::PageVisibilityState::kHidden);
  }
  std::vector<blink::mojom::PageVisibilityState> seen;

 private:
  raw_ptr<content::PageLifecycleStateManager> manager_;
};

// Every test runs for a regular and for a private page.
class PageVisibilityTest : public content::RenderViewHostTestHarness,
                           public testing::WithParamInterface<bool> {
 protected:
  PageVisibilityTest()
      : RenderViewHostTestHarness(
            base::test::TaskEnvironment::TimeSource::MOCK_TIME) {}

  std::unique_ptr<content::BrowserContext> CreateBrowserContext() override {
    auto context = std::make_unique<content::TestBrowserContext>();
    context->set_is_off_the_record(GetParam());
    return context;
  }

  void Show(PageViewHost& host, content::WebContents* contents) {
    ASSERT_TRUE(host.Attach(ViewOf(contents)));
    host.SetSelectedWebContents(contents);
  }

  // `contents` selected in a window that macOS has reported visible.
  void ShowOnScreen(PageViewHost& host,
                    ShaarVisibilityProbeWindow* window,
                    content::WebContents* contents) {
    [window probeOrderInReportedVisible:YES];
    Show(host, contents);
    ASSERT_EQ(contents->GetVisibility(), Visibility::VISIBLE);
  }

  // Gives the page a renderer, which can then be told about its visibility.
  void Load(content::WebContents* contents) {
    content::WebContentsTester::For(contents)->NavigateAndCommit(
        GURL("https://example.com/"));
  }

  void Wait(base::TimeDelta time) { task_environment()->FastForwardBy(time); }
  Visibility visibility() { return web_contents()->GetVisibility(); }

  ShaarVisibilityProbeWindow* window_ =
      [ShaarVisibilityProbeWindow probeWindow];
};

INSTANTIATE_TEST_SUITE_P(,
                         PageVisibilityTest,
                         testing::Bool(),
                         [](const testing::TestParamInfo<bool>& info) {
                           return info.param ? "Private" : "Regular";
                         });

// The window.

TEST_P(PageVisibilityTest, FrontWindowIgnoresAnOldCoveredAnswer) {
  PageViewHost host(kFrame, window_);
  [window_ probeOrderInReportedVisible:YES];
  Changes changes(web_contents());
  // Chromium marked the window while it held no page, and never cleared it.
  [window_ setOccluded:YES];
  Show(host, web_contents());
  NSView* container = [[NSView alloc] initWithFrame:kFrame];
  [host.view() addSubview:container];
  [container addSubview:ViewOf(web_contents())];

  FinishChromiumDelay(web_contents());
  Wait(base::Seconds(5));
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  EXPECT_THAT(changes.seen, Not(Contains(Visibility::OCCLUDED)));
  EXPECT_THAT(changes.seen, Not(Contains(Visibility::HIDDEN)));
}

TEST_P(PageVisibilityTest, PageIsHiddenUntilItsWindowIsShown) {
  PageViewHost host(kFrame, window_);
  Show(host, web_contents());
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
}

TEST_P(PageVisibilityTest, PageIsVisibleFromTheMomentItsWindowIsShown) {
  PageViewHost host(kFrame, window_);
  Show(host, web_contents());
  Changes changes(web_contents());

  // macOS reports a new window covered until it has drawn it.
  [window_ probeOrderInReportedVisible:NO];
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  [window_ probeReportVisible:NO];
  Wait(base::Milliseconds(250));
  [window_ probeReportVisible:YES];
  Wait(base::Seconds(5));
  EXPECT_THAT(changes.seen, ElementsAre(Visibility::VISIBLE));
}

TEST_P(PageVisibilityTest, CoveredWindowCoversItsPageAndUncoveringShowsIt) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  Changes changes(web_contents());
  [window_ probeReportVisible:NO];
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
  [window_ probeReportVisible:YES];
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  EXPECT_THAT(changes.seen,
              ElementsAre(Visibility::OCCLUDED, Visibility::VISIBLE));
}

TEST_P(PageVisibilityTest, MovingToAnotherSpaceCoversThePage) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  // The window stays ordered in on a Space that is not shown.
  [window_ probeReportVisible:NO];
  Wait(base::Seconds(5));
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
}

TEST_P(PageVisibilityTest, WindowThatOpensOnAnotherSpaceEndsCovered) {
  PageViewHost host(kFrame, window_);
  Show(host, web_contents());
  [window_ probeOrderInReportedVisible:NO];
  Wait(WindowVisibility::kWindowShownLimit - kInstant);
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  Wait(kInstant);
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
  // The user goes to that Space.
  [window_ probeReportVisible:YES];
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
}

TEST_P(PageVisibilityTest, MinimizedWindowHidesItsPageUntilItIsRestored) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  [window_ probeMinimize];
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
  Changes changes(web_contents());
  // The old covered answer is still there when the window comes back.
  [window_ probeRestoreReportedVisible:NO];
  EXPECT_THAT(changes.seen, ElementsAre(Visibility::VISIBLE));
}

TEST_P(PageVisibilityTest, OrderedOutWindowHidesItsPageUntilItReturns) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  [window_ probeOrderOut];
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
  Changes changes(web_contents());
  [window_ probeOrderInReportedVisible:NO];
  EXPECT_THAT(changes.seen, ElementsAre(Visibility::VISIBLE));
}

TEST_P(PageVisibilityTest, HidingTheAppHidesItsPages) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  window_.probeVisible = NO;
  window_.probeOcclusion = 0;
  PostToApp(NSApplicationDidHideNotification);
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
  Changes changes(web_contents());
  window_.probeVisible = YES;
  PostToApp(NSApplicationDidUnhideNotification);
  EXPECT_THAT(changes.seen, ElementsAre(Visibility::VISIBLE));
}

TEST_P(PageVisibilityTest, HiddenAppWithWindowsStillOrderedInCoversItsPages) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  window_.probeOcclusion = 0;
  PostToApp(NSApplicationDidHideNotification);
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
  PostToApp(NSApplicationDidUnhideNotification);
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
}

TEST_P(PageVisibilityTest, SleepingDisplaysCoverThePage) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  PostToWorkspace(NSWorkspaceScreensDidSleepNotification);
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
  PostToWorkspace(NSWorkspaceScreensDidWakeNotification);
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
}

TEST_P(PageVisibilityTest, FullscreenChangeKeepsThePageVisible) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  Changes changes(web_contents());
  for (auto [start, end] :
       {std::pair(NSWindowWillEnterFullScreenNotification,
                  NSWindowDidEnterFullScreenNotification),
        std::pair(NSWindowWillExitFullScreenNotification,
                  NSWindowDidExitFullScreenNotification)}) {
    [window_ probePost:start];
    [window_ probeReportVisible:NO];
    [window_ probeReportVisible:YES];
    [window_ probeReportVisible:NO];
    [window_ probePost:end];
    Wait(base::Milliseconds(200));
    [window_ probeReportVisible:YES];
    Wait(base::Seconds(5));
  }
  EXPECT_THAT(changes.seen, IsEmpty());
  [window_ probeReportVisible:NO];
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
}

TEST_P(PageVisibilityTest, SlowFullscreenEntryKeepsThePageVisible) {
  PageViewHost host(kFrame, window_);
  Load(web_contents());
  ShowOnScreen(host, window_, web_contents());
  PageSide page(web_contents());
  Changes changes(web_contents());

  // The page window becomes key before the app requests fullscreen.
  window_.probeKey = YES;
  [window_ probePost:NSWindowWillEnterFullScreenNotification];
  [window_ probeReportVisible:NO];
  Wait(WindowVisibility::kWindowShownLimit);
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  Wait(base::Milliseconds(399));
  [window_ probeReportVisible:YES];
  [window_ probePost:NSWindowDidEnterFullScreenNotification];
  Wait(base::Seconds(1));
  EXPECT_THAT(changes.seen, IsEmpty());
  EXPECT_FALSE(page.WasEverHidden());

  [window_ probeReportVisible:NO];
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
}

TEST_P(PageVisibilityTest, StalledKeyFullscreenChangeGetsOnlyOneExtraSecond) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  window_.probeKey = YES;
  [window_ probePost:NSWindowWillExitFullScreenNotification];
  [window_ probeReportVisible:NO];
  Wait(base::Seconds(3) - kInstant);
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  [window_ probePost:NSWindowWillExitFullScreenNotification];
  [window_ probeReportVisible:NO];
  Wait(kInstant);
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
}

TEST_P(PageVisibilityTest, LosingKeyEndsTheExtraWaitImmediately) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  window_.probeKey = YES;
  [window_ probePost:NSWindowWillEnterFullScreenNotification];
  [window_ probeReportVisible:NO];
  Wait(WindowVisibility::kWindowShownLimit);
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  window_.probeKey = NO;
  [window_ probePost:NSWindowDidResignKeyNotification];
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
}

TEST_P(PageVisibilityTest, LeavingTheActiveSpaceEndsTheExtraWaitImmediately) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  window_.probeKey = YES;
  [window_ probePost:NSWindowWillEnterFullScreenNotification];
  [window_ probeReportVisible:NO];
  Wait(WindowVisibility::kWindowShownLimit);
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  window_.probeOnOtherSpace = YES;
  PostToWorkspace(NSWorkspaceActiveSpaceDidChangeNotification);
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
}

TEST_P(PageVisibilityTest, MinimizingDuringTheExtraWaitHidesThePage) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  window_.probeKey = YES;
  [window_ probePost:NSWindowWillEnterFullScreenNotification];
  [window_ probeReportVisible:NO];
  Wait(WindowVisibility::kWindowShownLimit);
  [window_ probeMinimize];
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
  Wait(base::Seconds(1));
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
}

TEST_P(PageVisibilityTest, FullscreenChangeThatNeverEndsStopsCounting) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  [window_ probePost:NSWindowWillEnterFullScreenNotification];
  [window_ probeReportVisible:NO];
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  Wait(WindowVisibility::kWindowShownLimit);
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
}

// Delayed steps.

TEST_P(PageVisibilityTest, ShownLimitEndsWhenTheWindowIsReportedVisible) {
  PageViewHost host(kFrame, window_);
  Show(host, web_contents());
  [window_ probeOrderInReportedVisible:NO];
  Changes changes(web_contents());
  Wait(base::Seconds(1));
  [window_ probeReportVisible:YES];
  Wait(base::Seconds(5));
  EXPECT_THAT(changes.seen, IsEmpty());
}

TEST_P(PageVisibilityTest, ShownLimitEndsWhenTheWindowIsMinimized) {
  PageViewHost host(kFrame, window_);
  Show(host, web_contents());
  [window_ probeOrderInReportedVisible:NO];
  Changes changes(web_contents());
  Wait(base::Seconds(1));
  [window_ probeMinimize];
  Wait(base::Seconds(5));
  EXPECT_THAT(changes.seen, ElementsAre(Visibility::HIDDEN));
}

TEST_P(PageVisibilityTest, ShownLimitStartsAgainWhenTheWindowIsShownAgain) {
  PageViewHost host(kFrame, window_);
  Show(host, web_contents());
  [window_ probeOrderInReportedVisible:NO];
  Wait(base::Seconds(1.5));
  [window_ probeOrderOut];
  [window_ probeOrderInReportedVisible:NO];
  Wait(base::Seconds(1));
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  Wait(base::Seconds(1));
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
}

TEST_P(PageVisibilityTest, ShownLimitReadsTheWindowAgain) {
  PageViewHost host(kFrame, window_);
  Show(host, web_contents());
  [window_ probeOrderInReportedVisible:NO];
  Changes changes(web_contents());
  // The answer changes, but the notification is lost.
  window_.probeOcclusion = NSWindowOcclusionStateVisible;
  Wait(base::Seconds(5));
  EXPECT_THAT(changes.seen, IsEmpty());
}

// Popups.

TEST_P(PageVisibilityTest, AcceptedPopupNeverSeesHiddenBeforeItIsShown) {
  PageViewHost host(kFrame, window_);
  Load(web_contents());
  PageSide page(web_contents());
  Changes changes(web_contents());
  host.ExpectPopup(web_contents());
  // Chromium puts the page into its own hidden window, then lets go of it.
  ShaarVisibilityProbeWindow* browser_window =
      [ShaarVisibilityProbeWindow probeWindow];
  NSView* view = ViewOf(web_contents());
  [browser_window.contentView addSubview:view];
  Wait(base::Milliseconds(300));
  view.hidden = YES;
  [view removeFromSuperview];
  Wait(base::Milliseconds(300));
  Show(host, web_contents());
  Wait(base::Milliseconds(300));
  [window_ probeOrderInReportedVisible:NO];
  Wait(base::Milliseconds(250));
  [window_ probeReportVisible:YES];
  Wait(base::Seconds(5));

  EXPECT_FALSE(page.WasEverHidden());
  EXPECT_THAT(changes.seen, ElementsAre(Visibility::VISIBLE));

  // The recorder does see a hidden page.
  [window_ probeOrderOut];
  EXPECT_TRUE(page.WasEverHidden());
}

TEST_P(PageVisibilityTest, PopupPageThatArrivesAfterItsWindowIsNeverHidden) {
  PageViewHost host(kFrame, window_);
  host.ExpectPopup(nullptr);
  Load(web_contents());
  PageSide page(web_contents());
  Show(host, web_contents());
  [window_ probeOrderInReportedVisible:NO];
  EXPECT_FALSE(page.WasEverHidden());
  [window_ probeOrderOut];
  EXPECT_TRUE(page.WasEverHidden());
}

TEST_P(PageVisibilityTest, PopupWindowThatIsNeverShownHidesItsPage) {
  PageViewHost host(kFrame, window_);
  host.ExpectPopup(web_contents());
  Show(host, web_contents());
  Wait(WindowVisibility::kWindowShownLimit - kInstant);
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  Wait(kInstant);
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
}

TEST_P(PageVisibilityTest, PopupPageThatIsNeverAttachedEndsHidden) {
  PageViewHost host(kFrame, window_);
  host.ExpectPopup(web_contents());
  [window_ probeOrderInReportedVisible:YES];
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  Wait(PageVisibility::kPlaceLostLimit);
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
}

// The page's place in the window.

TEST_P(PageVisibilityTest, MovingBetweenParentsNeverHidesThePage) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  Changes changes(web_contents());
  NSView* container = [[NSView alloc] initWithFrame:kFrame];
  [host.view() addSubview:container];
  for (NSView* parent : {container, host.view(), container}) {
    [ViewOf(web_contents()) removeFromSuperview];
    Wait(PageVisibility::kPlaceLostLimit - kInstant);
    [parent addSubview:ViewOf(web_contents())];
    Wait(base::Seconds(1));
  }
  EXPECT_THAT(changes.seen, IsEmpty());
}

TEST_P(PageVisibilityTest, PageWithoutAPlaceHidesAfterAShortTime) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  [ViewOf(web_contents()) removeFromSuperview];
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  Wait(PageVisibility::kPlaceLostLimit);
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
  [host.view() addSubview:ViewOf(web_contents())];
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
}

TEST_P(PageVisibilityTest, WindowChangeCountsWhileAPageHasNoPlace) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  Changes changes(web_contents());
  [ViewOf(web_contents()) removeFromSuperview];
  [window_ probeMinimize];
  EXPECT_THAT(changes.seen, ElementsAre(Visibility::HIDDEN));
  Wait(base::Seconds(1));
  EXPECT_THAT(changes.seen, ElementsAre(Visibility::HIDDEN));
}

TEST_P(PageVisibilityTest, MovingToAnotherWindowNeverHidesThePage) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  ShaarVisibilityProbeWindow* other = [ShaarVisibilityProbeWindow probeWindow];
  PageViewHost other_host(kFrame, other);
  [other probeOrderInReportedVisible:YES];
  Changes changes(web_contents());
  Show(other_host, web_contents());
  EXPECT_THAT(changes.seen, IsEmpty());
  // Only the window that shows the page now counts.
  [window_ probeOrderOut];
  Wait(base::Seconds(1));
  EXPECT_THAT(changes.seen, IsEmpty());
  [other probeOrderOut];
  EXPECT_THAT(changes.seen, ElementsAre(Visibility::HIDDEN));
}

TEST_P(PageVisibilityTest, SwitchingTabsHidesTheOldPageAtOnce) {
  std::unique_ptr<content::WebContents> second = CreateTestWebContents();
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  Show(host, second.get());
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
  EXPECT_EQ(second->GetVisibility(), Visibility::VISIBLE);
}

TEST_P(PageVisibilityTest, HidingAKeptViewHidesItsPageAtOnce) {
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  ViewOf(web_contents()).hidden = YES;
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
  ViewOf(web_contents()).hidden = NO;
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
}

TEST_P(PageVisibilityTest, DetachingAndClosingHideThePageAtOnce) {
  auto host = std::make_unique<PageViewHost>(kFrame, window_);
  ShowOnScreen(*host, window_, web_contents());
  host->Detach(ViewOf(web_contents()));
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
  Show(*host, web_contents());
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  host.reset();
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
}

TEST_P(PageVisibilityTest, BothPanesOfASplitFollowTheWindow) {
  std::unique_ptr<content::WebContents> pane = CreateTestWebContents();
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  // The app borrows the view of the second pane and places it itself.
  PageVisibility::Own(pane.get());
  [host.view() addSubview:ViewOf(pane.get())];
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  EXPECT_EQ(pane->GetVisibility(), Visibility::VISIBLE);

  [window_ probeReportVisible:NO];
  FinishChromiumDelay(pane.get());
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
  EXPECT_EQ(pane->GetVisibility(), Visibility::OCCLUDED);
  [window_ probeReportVisible:YES];
  EXPECT_EQ(pane->GetVisibility(), Visibility::VISIBLE);

  ViewOf(pane.get()).hidden = YES;
  EXPECT_EQ(pane->GetVisibility(), Visibility::HIDDEN);
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
}

// The app shows every pane in a container of its own. It fills a new container
// before the container is in the window.
TEST_P(PageVisibilityTest, OpeningASplitKeepsTheSelectedPageVisible) {
  std::unique_ptr<content::WebContents> beside = CreateTestWebContents();
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, beside.get());
  Show(host, web_contents());
  EXPECT_EQ(beside->GetVisibility(), Visibility::HIDDEN);
  Changes changes(web_contents());

  for (content::WebContents* contents : {web_contents(), beside.get()}) {
    NSView* container = [[NSView alloc] initWithFrame:kFrame];
    [ViewOf(contents) removeFromSuperview];
    [container addSubview:ViewOf(contents)];
    [host.view() addSubview:container];
  }
  Wait(base::Seconds(5));
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  EXPECT_EQ(beside->GetVisibility(), Visibility::VISIBLE);
  EXPECT_THAT(changes.seen, IsEmpty());
}

// Selecting a pane takes the other page's view out of the window for a moment.
TEST_P(PageVisibilityTest, BothPanesStayVisibleWhenTheOtherOneIsSelected) {
  std::unique_ptr<content::WebContents> beside = CreateTestWebContents();
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  NSView* left = [[NSView alloc] initWithFrame:kFrame];
  NSView* right = [[NSView alloc] initWithFrame:kFrame];
  [host.view() addSubview:left];
  [host.view() addSubview:right];
  PageVisibility::Own(beside.get());
  auto place_both = [&] {
    [left addSubview:ViewOf(web_contents())];
    [right addSubview:ViewOf(beside.get())];
  };
  place_both();

  for (content::WebContents* selected :
       {beside.get(), web_contents(), beside.get()}) {
    Show(host, selected);
    EXPECT_NE(visibility(), beside->GetVisibility());
    place_both();
    Wait(base::Seconds(5));
    EXPECT_EQ(visibility(), Visibility::VISIBLE);
    EXPECT_EQ(beside->GetVisibility(), Visibility::VISIBLE);
  }
}

// A page can fill the screen in a window of its own and then return.
TEST_P(PageVisibilityTest, PaneIsVisibleAgainAfterItsOwnFullscreenWindow) {
  std::unique_ptr<content::WebContents> beside = CreateTestWebContents();
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  PageVisibility::Own(beside.get());
  [host.view() addSubview:ViewOf(beside.get())];
  ShaarVisibilityProbeWindow* fullscreen =
      [ShaarVisibilityProbeWindow probeWindow];
  PageViewHost fullscreen_host(kFrame, fullscreen);
  [fullscreen probeOrderInReportedVisible:YES];

  [fullscreen_host.view() addSubview:ViewOf(web_contents())];
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  EXPECT_EQ(beside->GetVisibility(), Visibility::VISIBLE);

  [host.view() addSubview:ViewOf(web_contents())];
  [fullscreen probeOrderOut];
  Wait(base::Seconds(5));
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  EXPECT_EQ(beside->GetVisibility(), Visibility::VISIBLE);
}

TEST_P(PageVisibilityTest, ClosedPaneHidesWithoutAnotherEvent) {
  std::unique_ptr<content::WebContents> pane = CreateTestWebContents();
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  PageVisibility::Own(pane.get());
  [host.view() addSubview:ViewOf(pane.get())];
  [ViewOf(pane.get()) removeFromSuperview];
  Wait(PageVisibility::kPlaceLostLimit);
  EXPECT_EQ(pane->GetVisibility(), Visibility::HIDDEN);
}

TEST_P(PageVisibilityTest, SettlingEndsTheWaitForAPlace) {
  std::unique_ptr<content::WebContents> pane = CreateTestWebContents();
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  PageVisibility::Own(pane.get());
  [host.view() addSubview:ViewOf(pane.get())];
  [ViewOf(pane.get()) removeFromSuperview];
  // A tab that is put to sleep must not count as visible.
  SettlePageVisibility(pane.get());
  EXPECT_EQ(pane->GetVisibility(), Visibility::HIDDEN);
}

// Holds and developer tools.

TEST_P(PageVisibilityTest, HoldKeepsAHiddenPageVisible) {
  PageViewHost host(kFrame, window_);
  Show(host, web_contents());
  base::ScopedClosureRunner hold = HoldPageVisible(web_contents());
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  host.RefreshVisibility();
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  hold.RunAndReset();
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
}

TEST_P(PageVisibilityTest, EndOfAHoldDecidesFromTheWindowNow) {
  PageViewHost host(kFrame, window_);
  Show(host, web_contents());
  base::ScopedClosureRunner hold = HoldPageVisible(web_contents());
  [window_ probeOrderInReportedVisible:YES];
  Changes changes(web_contents());
  hold.RunAndReset();
  EXPECT_THAT(changes.seen, IsEmpty());

  hold = HoldPageVisible(web_contents());
  [window_ probeReportVisible:NO];
  EXPECT_EQ(visibility(), Visibility::VISIBLE);
  hold.RunAndReset();
  EXPECT_EQ(visibility(), Visibility::OCCLUDED);
}

TEST_P(PageVisibilityTest, HoldIsNullForAPageShaarDoesNotPresent) {
  EXPECT_FALSE(HoldPageVisible(web_contents()));
}

TEST_P(PageVisibilityTest, DockedDeveloperToolsFollowTheWindowUntilUndocked) {
  std::unique_ptr<content::WebContents> tools = CreateTestWebContents();
  PageViewHost host(kFrame, window_);
  ShowOnScreen(host, window_, web_contents());
  host.SetDevToolsContents(tools.get());
  EXPECT_EQ(tools->GetVisibility(), Visibility::VISIBLE);
  [window_ probeReportVisible:NO];
  FinishChromiumDelay(tools.get());
  EXPECT_EQ(tools->GetVisibility(), Visibility::OCCLUDED);
  [window_ probeReportVisible:YES];
  [window_ probeMinimize];
  EXPECT_EQ(tools->GetVisibility(), Visibility::HIDDEN);
  [window_ probeRestoreReportedVisible:YES];
  EXPECT_EQ(tools->GetVisibility(), Visibility::VISIBLE);

  host.SetDevToolsContents(nullptr);
  EXPECT_EQ(tools->GetVisibility(), Visibility::HIDDEN);
  EXPECT_EQ(PageVisibility::Get(tools.get()), nullptr);
  // Chromium decides again, for a window that Shaar does not host.
  ShaarVisibilityProbeWindow* undocked =
      [ShaarVisibilityProbeWindow probeWindow];
  [undocked.contentView addSubview:ViewOf(tools.get())];
  EXPECT_EQ(tools->GetVisibility(), Visibility::VISIBLE);
}

class KeyChangeDuringClose final : public content::WebContentsObserver {
 public:
  KeyChangeDuringClose(content::WebContents* closing, NSWindow* other)
      : WebContentsObserver(closing), other_(other) {}

  void WebContentsDestroyed() override {
    called = true;
    ASSERT_TRUE(web_contents()->IsBeingDestroyed());
    [NSNotificationCenter.defaultCenter
        postNotificationName:NSWindowDidBecomeKeyNotification
                      object:other_];
    EXPECT_EQ(PageVisibility::Get(web_contents()), nullptr);
    EXPECT_FALSE(HasHiddenNativeWindow(web_contents()));
  }

  bool called = false;

 private:
  __strong NSWindow* other_;
};

TEST_P(PageVisibilityTest, KeyChangeSkipsClosingPageAndUpdatesOtherWindow) {
  ShaarDeferringVisibilityProbeWindow* other =
      [[ShaarDeferringVisibilityProbeWindow alloc]
          initWithContentRect:kFrame
                    styleMask:NSWindowStyleMaskTitled
                      backing:NSBackingStoreBuffered
                        defer:YES];
  other.releasedWhenClosed = NO;
  PageViewHost other_host(kFrame, other);
  ShowOnScreen(other_host, other, web_contents());
  PageViewHost closing_host(kFrame, window_);
  auto closing = CreateTestWebContents();
  ShowOnScreen(closing_host, window_, closing.get());
  KeyChangeDuringClose observer(closing.get(), other);
  other.shaarDeferVisibilityUpdates = YES;
  [other probeOrderOut];
  ASSERT_EQ(visibility(), Visibility::VISIBLE);
  other.shaarDeferVisibilityUpdates = NO;
  closing.reset();
  EXPECT_TRUE(observer.called);
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
}

TEST_P(PageVisibilityTest, DeferVisibilityUpdatesSkipsRefreshDuringOrderOut) {
  ShaarDeferringVisibilityProbeWindow* probe =
      [[ShaarDeferringVisibilityProbeWindow alloc]
          initWithContentRect:kFrame
                    styleMask:NSWindowStyleMaskTitled
                      backing:NSBackingStoreBuffered
                        defer:YES];
  probe.releasedWhenClosed = NO;
  PageViewHost host(kFrame, probe);
  ShowOnScreen(host, probe, web_contents());
  ASSERT_EQ(visibility(), Visibility::VISIBLE);

  Changes changes(web_contents());
  probe.shaarDeferVisibilityUpdates = YES;
  [probe probeOrderOut];
  [NSNotificationCenter.defaultCenter
      postNotificationName:NSWindowDidResignKeyNotification
                    object:probe];
  [NSNotificationCenter.defaultCenter
      postNotificationName:NSWindowDidResignMainNotification
                    object:probe];
  [NSNotificationCenter.defaultCenter
      postNotificationName:NSWindowDidChangeOcclusionStateNotification
                    object:probe];
  EXPECT_THAT(changes.seen, IsEmpty());
  EXPECT_EQ(visibility(), Visibility::VISIBLE);

  probe.shaarDeferVisibilityUpdates = NO;
  [NSNotificationCenter.defaultCenter
      postNotificationName:kPageHostWindowOrderedNotification
                    object:probe];
  EXPECT_EQ(visibility(), Visibility::HIDDEN);
}

}  // namespace
}  // namespace shaar::windows_tabs
