// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import <AppKit/AppKit.h>

#include <vector>

#include "chrome/browser/shaar/windows_tabs/shaar_page_view_host.h"
#include "chrome/browser/shaar/windows_tabs/shaar_page_view_binding.h"
#import "chrome/browser/shaar/windows_tabs/shaar_visibility_probe_window.h"
#include "chrome/browser/shaar/public/shaar_engine.h"
#include "content/browser/renderer_host/render_widget_host_impl.h"
#include "content/public/browser/render_widget_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/test/test_renderer_host.h"
#include "content/public/test/web_contents_tester.h"
#include "content/test/test_render_view_host.h"
#include "testing/gmock/include/gmock/gmock.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "ui/gfx/geometry/size.h"
#include "url/gurl.h"

@interface ShaarFocusProbeWindow : NSWindow
@property(nonatomic, strong) NSResponder* acceptedResponder;
@property(nonatomic) BOOL rejectFirstResponder;
@end

@implementation ShaarFocusProbeWindow
- (BOOL)isKeyWindow { return YES; }
- (BOOL)makeFirstResponder:(NSResponder*)responder {
  self.acceptedResponder = responder;
  return !self.rejectFirstResponder;
}
@end

namespace shaar::windows_tabs {
namespace {

class ShaarTabVisibilityTest : public content::RenderViewHostTestHarness {};

// RenderViewHostTestHarness has no renderer process to execute DOM listeners.
// Observe Chromium's browser-side notifications, including OCCLUDED, which
// does not have its own document.visibilityState.
class VisibilityObserver final : public content::WebContentsObserver {
 public:
  explicit VisibilityObserver(content::WebContents* contents)
      : WebContentsObserver(contents) {}

  void OnVisibilityChanged(content::Visibility visibility) override {
    changes.push_back(visibility);
  }

  std::vector<content::Visibility> changes;
};

// TestRenderWidgetHostView ignores Focus() and always returns true from
// HasFocus(). Model the native first-responder boundary only. Chromium owns
// the page focus state and WebContents notifications.
class FocusProbeView final : public content::TestRenderWidgetHostView {
 public:
  FocusProbeView(content::RenderWidgetHost* widget, NSWindow* window)
      : TestRenderWidgetHostView(widget) {
    resign_observer_ = [NSNotificationCenter.defaultCenter
        addObserverForName:NSWindowDidResignKeyNotification
                    object:window queue:nil usingBlock:^(NSNotification*) {
      if (HasFocus())
        host()->LostFocus();
    }];
  }

  ~FocusProbeView() override {
    [NSNotificationCenter.defaultCenter removeObserver:resign_observer_];
  }

  bool HasFocus() override { return host()->is_focused(); }

  void Focus() override {
    ++focus_requests;
    if (!HasFocus())
      host()->GotFocus();
  }

  int focus_requests = 0;

 private:
  __strong id resign_observer_ = nil;
};

FocusProbeView* InstallFocusProbe(content::WebContents* contents) {
  auto* view = static_cast<content::RenderWidgetHostViewBase*>(
      contents->GetRenderWidgetHostView());
  auto* widget = view->GetRenderWidgetHost();
  view->DestroyOrDefer();
  // TestRenderWidgetHostView registers itself and self-deletes on teardown.
  return new FocusProbeView(widget,
                            contents->GetNativeView().GetNativeNSView().window);
}

class FocusObserver final : public content::WebContentsObserver {
 public:
  explicit FocusObserver(content::WebContents* contents)
      : WebContentsObserver(contents) {}

  void OnWebContentsFocused(content::RenderWidgetHost*) override { ++focused; }
  void OnWebContentsLostFocus(content::RenderWidgetHost*) override { ++blurred; }

  int focused = 0;
  int blurred = 0;
};

TEST_F(ShaarTabVisibilityTest, SelectionShowsRendererAndDeselectionHidesIt) {
  web_contents()->WasHidden();
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::HIDDEN);
  ShowSelectedWebContents(nullptr, web_contents());
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::VISIBLE);
  ShowSelectedWebContents(web_contents(), nullptr);
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::HIDDEN);
}

TEST_F(ShaarTabVisibilityTest, FallbackSelectionTracksOwningWindowVisibility) {
  ShaarVisibilityProbeWindow* window = [[ShaarVisibilityProbeWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, 800, 600)
              styleMask:NSWindowStyleMaskBorderless
                backing:NSBackingStoreBuffered
                  defer:YES];
  [window.contentView addSubview:web_contents()->GetNativeView().GetNativeNSView()];
  ShowSelectedWebContents(nullptr, web_contents());
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::HIDDEN);
  window.probeVisible = YES;
  window.probeOcclusion = NSWindowOcclusionStateVisible;
  ShowSelectedWebContents(nullptr, web_contents());
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::VISIBLE);
  window.probeOcclusion = 0;
  ShowSelectedWebContents(nullptr, web_contents());
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::OCCLUDED);
  window.probeMiniaturized = YES;
  ShowSelectedWebContents(nullptr, web_contents());
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::HIDDEN);
}

TEST_F(ShaarTabVisibilityTest, HiddenStoreOriginRendersAndLeavingItHidesAgain) {
  web_contents()->WasHidden();
  ShaarVisibilityProbeWindow* window = [[ShaarVisibilityProbeWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, 800, 600)
              styleMask:NSWindowStyleMaskBorderless
                backing:NSBackingStoreBuffered
                  defer:YES];
  PageViewHost host(NSMakeRect(0, 0, 800, 600), window);
  ASSERT_TRUE(host.Attach(web_contents()->GetNativeView().GetNativeNSView()));
  host.SetSelectedWebContents(web_contents());
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::HIDDEN);

  auto* tester = content::WebContentsTester::For(web_contents());
  tester->NavigateAndCommit(GURL("https://chromewebstore.google.com/detail/example"));
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::VISIBLE);
  tester->NavigateAndCommit(GURL("https://example.com/"));
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::HIDDEN);
  tester->NavigateAndCommit(GURL("https://chromewebstore.google.com:8443/"));
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::HIDDEN);
  tester->NavigateAndCommit(GURL("http://chromewebstore.google.com/"));
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::HIDDEN);
}

TEST_F(ShaarTabVisibilityTest, FallbackSelectionDeliversOnlyRealVisibilityChanges) {
  ShaarVisibilityProbeWindow* window = [[ShaarVisibilityProbeWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, 800, 600)
              styleMask:NSWindowStyleMaskBorderless
                backing:NSBackingStoreBuffered
                  defer:YES];
  [window.contentView addSubview:web_contents()->GetNativeView().GetNativeNSView()];
  // Attaching the native view can change its visibility. Establish the hidden
  // baseline after attachment, before counting selection notifications.
  web_contents()->WasHidden();
  ASSERT_EQ(web_contents()->GetVisibility(), content::Visibility::HIDDEN);
  VisibilityObserver observer(web_contents());

  ShowSelectedWebContents(nullptr, web_contents());
  EXPECT_TRUE(observer.changes.empty());

  window.probeVisible = YES;
  window.probeOcclusion = NSWindowOcclusionStateVisible;
  ShowSelectedWebContents(nullptr, web_contents());
  EXPECT_THAT(observer.changes, testing::ElementsAre(content::Visibility::VISIBLE));
  ShowSelectedWebContents(nullptr, web_contents());
  EXPECT_THAT(observer.changes, testing::ElementsAre(content::Visibility::VISIBLE));
}

TEST_F(ShaarTabVisibilityTest, HostTracksWindowOcclusionWithoutOrderingIt) {
  web_contents()->WasHidden();
  ShaarVisibilityProbeWindow* window = [[ShaarVisibilityProbeWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, 800, 600)
              styleMask:NSWindowStyleMaskBorderless
                backing:NSBackingStoreBuffered
                  defer:YES];
  PageViewHost host(NSMakeRect(0, 0, 800, 600), window);
  ASSERT_TRUE(host.Attach(web_contents()->GetNativeView().GetNativeNSView()));
  host.SetSelectedWebContents(web_contents());
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::HIDDEN);
  VisibilityObserver observer(web_contents());
  window.probeVisible = YES;
  window.probeOcclusion = NSWindowOcclusionStateVisible;
  host.RefreshVisibility();
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::VISIBLE);
  EXPECT_THAT(observer.changes, testing::ElementsAre(content::Visibility::VISIBLE));
  window.probeOcclusion = 0;
  host.RefreshVisibility();
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::OCCLUDED);
  window.probeMiniaturized = YES;
  host.RefreshVisibility();
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::HIDDEN);
  EXPECT_THAT(observer.changes,
              testing::ElementsAre(content::Visibility::VISIBLE,
                                   content::Visibility::OCCLUDED,
                                   content::Visibility::HIDDEN));
}

TEST(ShaarPageViewHostTest, DockedFrontendResizesAndClosesWithoutClosingHost) {
  PageViewHost host(NSMakeRect(0, 0, 800, 600));
  NSView* page = [[NSView alloc] initWithFrame:NSZeroRect];
  NSView* frontend = [[NSView alloc] initWithFrame:NSZeroRect];
  ASSERT_TRUE(host.Attach(page));
  host.SetDevToolsView(frontend);
  EXPECT_EQ(page.window, host.window());
  EXPECT_EQ(frontend.window, host.window());
  EXPECT_EQ(page.frame.size.width, 480);
  EXPECT_EQ(frontend.frame.origin.x, 0);
  EXPECT_EQ(frontend.frame.size.width, 800);
  EXPECT_GT([host.view().subviews indexOfObject:page],
            [host.view().subviews indexOfObject:frontend]);
  EXPECT_FALSE(host.window().isVisible);
  host.SetDevToolsPageBounds(gfx::Rect(0, 0, 530, 600));
  EXPECT_EQ(page.frame.size.width, 530);
  shaar_devtools_geometry geometry = {.size = sizeof(geometry)};
  ASSERT_TRUE(host.GetDevToolsGeometry(&geometry));
  EXPECT_DOUBLE_EQ(geometry.inspected_page_right,
                   geometry.frontend_placeholder_right);
  EXPECT_DOUBLE_EQ(geometry.frontend_width, geometry.container_width);
  host.Resize(NSMakeSize(1000, 700));
  EXPECT_EQ(frontend.frame.size.width, 1000);
  EXPECT_EQ(frontend.frame.size.height, 700);
  // DevTools sends new inspected-page bounds after a window resize and after
  // its divider is dragged. Both must move the page with its placeholder.
  host.SetDevToolsPageBounds(gfx::Rect(0, 0, 620, 700));
  EXPECT_EQ(page.frame.size.width, 620);
  host.SetDevToolsPageBounds(gfx::Rect(0, 0, 410, 700));
  EXPECT_EQ(page.frame.size.width, 410);
  ASSERT_TRUE(host.GetDevToolsGeometry(&geometry));
  EXPECT_DOUBLE_EQ(geometry.inspected_page_right,
                   geometry.frontend_placeholder_right);
  host.SetDevToolsView(nil);
  EXPECT_EQ(frontend.superview, nil);
  EXPECT_EQ(page.frame.size.width, 1000);
  EXPECT_EQ(page.window, host.window());
  EXPECT_FALSE(host.window().isVisible);
}

TEST(ShaarPageViewHostTest, DockFollowsBorrowedPageContainerAndSurvivesAppLayout) {
  PageViewHost host(NSMakeRect(0, 0, 1000, 700));
  NSView* page = [[NSView alloc] initWithFrame:NSZeroRect];
  NSView* frontend = [[NSView alloc] initWithFrame:NSZeroRect];
  NSView* app = [[NSView alloc] initWithFrame:NSMakeRect(200, 80, 800, 620)];
  [host.view() addSubview:app];
  ASSERT_TRUE(host.Attach(page));
  [app addSubview:page];
  host.SetDevToolsView(frontend);
  EXPECT_EQ(frontend.superview, app);
  EXPECT_EQ(page.frame.size.width, 480);
  EXPECT_EQ(frontend.frame.origin.x, 0);
  EXPECT_EQ(frontend.frame.size.width, 800);
  page.frame = app.bounds;  // Simulate ChromiumPage's SwiftUI layout callback.
  EXPECT_EQ(page.frame.size.width, 480);
  EXPECT_EQ(frontend.frame.size.width, 800);
  app.frame = NSMakeRect(200, 80, 600, 500);
  page.frame = app.bounds;
  EXPECT_EQ(page.frame.size.width, 360);
  EXPECT_EQ(frontend.frame.size.width, 600);
  host.SetDevToolsView(nil);
  EXPECT_EQ(page.frame.size.width, 600);
  EXPECT_EQ(frontend.superview, nil);
  EXPECT_FALSE(host.window().isVisible);
}

TEST(ShaarPageViewHostTest, ReplacingSelectionDetachesOldViewAndResizesNewView) {
  PageViewHost host(NSMakeRect(0, 0, 800, 600));
  NSView* first = [[NSView alloc] initWithFrame:NSZeroRect];
  NSView* second = [[NSView alloc] initWithFrame:NSZeroRect];

  EXPECT_TRUE(host.Attach(first));
  EXPECT_EQ(first.superview, host.view());
  EXPECT_TRUE(host.Attach(second));
  EXPECT_EQ(first.superview, nil);
  EXPECT_EQ(second.superview, host.view());

  host.Resize(NSMakeSize(500, 300));
  EXPECT_TRUE(NSEqualRects(second.frame, NSMakeRect(0, 0, 500, 300)));
  EXPECT_FALSE(host.Detach(first));
  EXPECT_TRUE(host.Detach(second));
  EXPECT_EQ(second.superview, nil);
}

// A window with two containers of the app beside each other, and every size that
// the page on the right gets.
class PaneTest : public testing::Test {
 protected:
  PaneTest() {
    for (NSView* pane in @[ left_, right_ ])
      [host_.view() addSubview:pane];
    observer_ = [NSNotificationCenter.defaultCenter
        addObserverForName:NSViewFrameDidChangeNotification object:page_ queue:nil
                usingBlock:^(NSNotification*) { sizes_.push_back(Size(page_)); }];
    page_.postsFrameChangedNotifications = YES;
  }
  ~PaneTest() override {
    [NSNotificationCenter.defaultCenter removeObserver:observer_];
  }

  static gfx::Size Size(NSView* view) {
    return gfx::Size(NSWidth(view.frame), NSHeight(view.frame));
  }

  // What the app does with the page of a container.
  static void Show(NSView* page, NSView* pane) {
    [page removeFromSuperview];
    [pane addSubview:page];
    page.frame = pane.bounds;
  }

  // Chromium takes the page into its own window while it selects the tab, and
  // Shaar takes it back.
  bool SelectInChromium() {
    [page_ removeFromSuperview];
    return host_.Attach(page_);
  }

  PageViewHost host_{NSMakeRect(0, 0, 1024, 677)};
  NSView* left_ = [[NSView alloc] initWithFrame:NSMakeRect(208, 8, 398, 594)];
  NSView* right_ = [[NSView alloc] initWithFrame:NSMakeRect(616, 8, 400, 594)];
  NSView* other_ = [[NSView alloc] initWithFrame:NSZeroRect];
  NSView* page_ = [[NSView alloc] initWithFrame:NSZeroRect];
  std::vector<gfx::Size> sizes_;
  __strong id observer_ = nil;
};

TEST_F(PaneTest, SelectingThePageOfAPaneNeverChangesItsSize) {
  ASSERT_TRUE(host_.Attach(other_));
  Show(other_, left_);
  Show(page_, right_);
  sizes_.clear();
  ASSERT_TRUE(host_.Attach(page_));
  EXPECT_EQ(page_.superview, right_);
  EXPECT_TRUE(NSEqualRects(page_.frame, right_.bounds));
  ASSERT_TRUE(SelectInChromium());
  EXPECT_TRUE(NSEqualRects(page_.frame, right_.frame));
  Show(page_, right_);
  // The page moved, but it was never told another size.
  EXPECT_THAT(sizes_, testing::Each(gfx::Size(400, 594)));
}

TEST_F(PaneTest, PageFromElsewhereFillsTheWindow) {
  // Never shown.
  ASSERT_TRUE(host_.Attach(page_));
  EXPECT_EQ(Size(page_), gfx::Size(1024, 677));
  // From a pane of another window.
  PageViewHost destination(NSMakeRect(0, 0, 800, 600));
  Show(page_, right_);
  ASSERT_TRUE(destination.Attach(page_));
  EXPECT_EQ(Size(page_), gfx::Size(800, 600));
  // And back again, without a place left over from the first time.
  ASSERT_TRUE(host_.Attach(page_));
  EXPECT_EQ(Size(page_), gfx::Size(1024, 677));
}

TEST_F(PaneTest, ContainerWithoutASizeGivesNone) {
  right_.frame = NSZeroRect;
  Show(page_, right_);
  ASSERT_TRUE(host_.Attach(page_));
  EXPECT_EQ(page_.superview, right_);
  EXPECT_EQ(Size(page_), gfx::Size(0, 0));
}

TEST_F(PaneTest, WindowThatChangesItsSizeEndsTheWait) {
  Show(page_, right_);
  ASSERT_TRUE(host_.Attach(page_));
  host_.Resize(NSMakeSize(1200, 780));
  EXPECT_EQ(page_.superview, right_);
  EXPECT_EQ(Size(page_), gfx::Size(400, 594));
  // In its pane the page follows the pane only.
  Show(page_, right_);
  host_.Resize(NSMakeSize(1300, 800));
  EXPECT_EQ(Size(page_), gfx::Size(400, 594));
  // The old place of the pane is not used again.
  ASSERT_TRUE(SelectInChromium());
  EXPECT_EQ(Size(page_), gfx::Size(1300, 800));
}

TEST_F(PaneTest, FullscreenPageReturnsToItsPane) {
  Show(page_, right_);
  ASSERT_TRUE(host_.Attach(page_));
  Show(page_, right_);
  const NSRect pane = right_.frame;
  host_.Resize(NSMakeSize(1440, 900));
  right_.frame = host_.view().bounds;
  page_.frame = right_.bounds;
  EXPECT_EQ(Size(page_), gfx::Size(1440, 900));
  host_.Resize(NSMakeSize(1024, 677));
  right_.frame = pane;
  page_.frame = right_.bounds;
  EXPECT_EQ(Size(page_), gfx::Size(400, 594));
  // Selecting it again keeps that size.
  ASSERT_TRUE(host_.Attach(other_));
  Show(page_, right_);
  ASSERT_TRUE(host_.Attach(page_));
  EXPECT_EQ(Size(page_), gfx::Size(400, 594));
}

TEST_F(PaneTest, PageFillsTheWindowAfterItsSplitCloses) {
  Show(page_, right_);
  ASSERT_TRUE(host_.Attach(page_));
  [right_ removeFromSuperview];
  left_.frame = NSMakeRect(208, 8, 808, 629);
  Show(page_, left_);
  EXPECT_EQ(Size(page_), gfx::Size(808, 629));
  // The next selection starts from the new place.
  ASSERT_TRUE(host_.Attach(other_));
  Show(page_, left_);
  ASSERT_TRUE(host_.Attach(page_));
  EXPECT_EQ(Size(page_), gfx::Size(808, 629));
}

TEST_F(PaneTest, DockedDevToolsStayInThePaneWhileThePageWaits) {
  Show(page_, right_);
  ASSERT_TRUE(host_.Attach(page_));
  host_.SetDevToolsView(other_);
  host_.SetDevToolsPageBounds(gfx::Rect(100, 0, 300, 594));
  EXPECT_EQ(other_.superview, right_);
  EXPECT_TRUE(NSEqualRects(other_.frame, right_.bounds));
  EXPECT_TRUE(NSEqualRects(page_.frame, NSMakeRect(100, 0, 300, 594)));
}

TEST(ShaarPageViewHostTest, WindowStartsHiddenAndRejectsForeignFocus) {
  PageViewHost host(NSMakeRect(0, 0, 800, 600));
  NSView* tab = [[NSView alloc] initWithFrame:NSZeroRect];

  EXPECT_FALSE(host.window().isVisible);
  EXPECT_FALSE(host.Focus(tab));
  EXPECT_TRUE(host.Attach(tab));
  EXPECT_EQ(tab.window, host.window());
  EXPECT_FALSE(host.window().isVisible);
  host.Resize(NSMakeSize(640, 480));
  EXPECT_FALSE(host.window().isVisible);
  EXPECT_FALSE(host.Focus([[NSView alloc] initWithFrame:NSZeroRect]));
}

TEST(ShaarPageViewHostTest, FocusUsesTheAttachedViewsKeyWindow) {
  PageViewHost host(NSMakeRect(0, 0, 800, 600));
  NSView* tab = [[NSView alloc] initWithFrame:NSZeroRect];
  ASSERT_TRUE(host.Attach(tab));
  ShaarFocusProbeWindow* target = [[ShaarFocusProbeWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, 800, 600)
              styleMask:NSWindowStyleMaskBorderless
                backing:NSBackingStoreBuffered
                  defer:YES];
  target.releasedWhenClosed = NO;
  target.contentView = tab;
  EXPECT_FALSE(target.isVisible);
  EXPECT_TRUE(host.Focus(tab));
  EXPECT_EQ(target.acceptedResponder, tab);
  host.Detach(tab);
  [target close];
}

TEST_F(ShaarTabVisibilityTest, FocusForwardsToSelectedWebContents) {
  PageViewHost host(NSMakeRect(0, 0, 800, 600));
  NSView* tab = web_contents()->GetNativeView().GetNativeNSView();
  ASSERT_TRUE(host.Attach(tab));
  host.SetSelectedWebContents(web_contents());
  ShaarFocusProbeWindow* target = [[ShaarFocusProbeWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, 800, 600)
              styleMask:NSWindowStyleMaskBorderless
                backing:NSBackingStoreBuffered
                  defer:YES];
  target.releasedWhenClosed = NO;
  target.contentView = tab;
  web_contents()->WasShown();
  auto* probe = InstallFocusProbe(web_contents());
  FocusObserver observer(web_contents());
  ASSERT_FALSE(probe->HasFocus());

  ASSERT_TRUE(host.Focus(tab));
  EXPECT_EQ(target.acceptedResponder, tab);
  EXPECT_EQ(probe->focus_requests, 1);
  EXPECT_TRUE(probe->HasFocus());
  EXPECT_EQ(observer.focused, 1);
  EXPECT_EQ(observer.blurred, 0);
  [[NSNotificationCenter defaultCenter]
      postNotificationName:NSWindowDidResignKeyNotification
                    object:target];
  EXPECT_FALSE(probe->HasFocus());
  EXPECT_EQ(observer.blurred, 1);
  host.Detach(tab);
  [target close];
}

TEST_F(ShaarTabVisibilityTest, RejectedNativeFocusDoesNotFocusWebContents) {
  PageViewHost host(NSMakeRect(0, 0, 800, 600));
  NSView* tab = web_contents()->GetNativeView().GetNativeNSView();
  ASSERT_TRUE(host.Attach(tab));
  host.SetSelectedWebContents(web_contents());
  ShaarFocusProbeWindow* target = [[ShaarFocusProbeWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, 800, 600)
              styleMask:NSWindowStyleMaskBorderless
                backing:NSBackingStoreBuffered
                  defer:YES];
  target.releasedWhenClosed = NO;
  target.rejectFirstResponder = YES;
  target.contentView = tab;
  web_contents()->WasShown();
  auto* probe = InstallFocusProbe(web_contents());

  EXPECT_FALSE(host.Focus(tab));
  EXPECT_EQ(probe->focus_requests, 0);
  EXPECT_FALSE(probe->HasFocus());
  EXPECT_EQ(target.acceptedResponder, tab);
  host.Detach(tab);
  [target close];
}

TEST_F(ShaarTabVisibilityTest, RepeatedNativeFocusKeepsPageFocusEventIdempotent) {
  PageViewHost host(NSMakeRect(0, 0, 800, 600));
  NSView* tab = web_contents()->GetNativeView().GetNativeNSView();
  ASSERT_TRUE(host.Attach(tab));
  host.SetSelectedWebContents(web_contents());
  ShaarFocusProbeWindow* target = [[ShaarFocusProbeWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, 800, 600)
              styleMask:NSWindowStyleMaskBorderless
                backing:NSBackingStoreBuffered
                  defer:YES];
  target.releasedWhenClosed = NO;
  target.contentView = tab;
  web_contents()->WasShown();
  auto* probe = InstallFocusProbe(web_contents());
  FocusObserver observer(web_contents());

  ASSERT_TRUE(host.Focus(tab));
  EXPECT_EQ(probe->focus_requests, 1);
  EXPECT_TRUE(probe->HasFocus());
  ASSERT_TRUE(host.Focus(tab));
  EXPECT_EQ(target.acceptedResponder, tab);
  EXPECT_EQ(probe->focus_requests, 2);
  EXPECT_TRUE(probe->HasFocus());
  EXPECT_EQ(observer.focused, 1);
  EXPECT_EQ(observer.blurred, 0);
  host.Detach(tab);
  [target close];
}

TEST_F(ShaarTabVisibilityTest, UnselectedNativeViewDoesNotFocusSelectedWebContents) {
  PageViewHost host(NSMakeRect(0, 0, 800, 600));
  NSView* tab = web_contents()->GetNativeView().GetNativeNSView();
  ASSERT_TRUE(host.Attach(tab));
  host.SetSelectedWebContents(web_contents());
  ShaarFocusProbeWindow* target = [[ShaarFocusProbeWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, 800, 600)
              styleMask:NSWindowStyleMaskBorderless
                backing:NSBackingStoreBuffered
                  defer:YES];
  target.releasedWhenClosed = NO;
  target.contentView = tab;
  NSView* unselected = [[NSView alloc] initWithFrame:NSZeroRect];
  [tab addSubview:unselected];
  web_contents()->WasShown();
  auto* probe = InstallFocusProbe(web_contents());

  EXPECT_FALSE(host.Focus(unselected));
  EXPECT_EQ(probe->focus_requests, 0);
  EXPECT_FALSE(probe->HasFocus());
  ASSERT_TRUE(host.Focus(tab));
  EXPECT_EQ(probe->focus_requests, 1);
  EXPECT_TRUE(probe->HasFocus());
  host.Detach(tab);
  [target close];
}

TEST(ShaarPageViewHostTest, ReattachesSelectionAfterItsPreviousPresenterDetaches) {
  PageViewHost host(NSMakeRect(0, 0, 800, 600));
  NSView* tab = [[NSView alloc] initWithFrame:NSZeroRect];
  ASSERT_TRUE(host.Attach(tab));
  [tab removeFromSuperview];
  ASSERT_EQ(tab.window, nil);
  ASSERT_TRUE(host.Attach(tab));
  EXPECT_EQ(tab.window, host.window());
  EXPECT_EQ(tab.superview, host.view());
}

TEST(ShaarPageViewHostTest, AttachClearsChromiumDetachHiddenFlagWithoutShowingWindow) {
  PageViewHost host(NSMakeRect(0, 0, 800, 600));
  NSView* tab = [[NSView alloc] initWithFrame:NSZeroRect];
  // WebContentsViewMac::ViewsHostableDetach leaves the borrowed NSView hidden.
  tab.hidden = YES;
  ASSERT_TRUE(host.Attach(tab));
  EXPECT_FALSE(tab.hidden);
  EXPECT_FALSE(tab.isHiddenOrHasHiddenAncestor);
  EXPECT_FALSE(host.window().isVisible);
  // A repeated BrowserView presentation/detach must also be repaired even
  // when the native view is already in the right Shaar window.
  tab.hidden = YES;
  ASSERT_TRUE(host.Attach(tab));
  EXPECT_FALSE(tab.hidden);
  EXPECT_FALSE(host.window().isVisible);
}

TEST(ShaarPageViewHostTest, MovingViewLeavesPreviousHostEmpty) {
  PageViewHost source(NSMakeRect(0, 0, 800, 600));
  PageViewHost destination(NSMakeRect(0, 0, 400, 300));
  NSView* tab = [[NSView alloc] initWithFrame:NSZeroRect];
  ASSERT_TRUE(source.Attach(tab));

  EXPECT_TRUE(destination.Attach(tab));
  EXPECT_EQ(source.selected_view(), nil);
  EXPECT_EQ(destination.selected_view(), tab);
  EXPECT_EQ(tab.superview, destination.view());
}

TEST(ShaarPageViewHostTest, ClosingHiddenWindowSurvivesAutoreleaseDrain) {
  @autoreleasepool {
    PageViewHost host(NSMakeRect(0, 0, 800, 600));
    EXPECT_FALSE(host.window().isVisible);
  }
}

TEST(ShaarPageViewHostTest, PublicABIRejectsUnregisteredHandles) {
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* tab = reinterpret_cast<shaar_tab*>(3);
  shaar_error error = {};
  error.size = sizeof(error);

  EXPECT_EQ(shaar_window_host_view(window), nullptr);
  EXPECT_EQ(shaar_tab_host_view(tab), nullptr);
  shaar_scope scope{sizeof(shaar_scope), reinterpret_cast<shaar_profile *>(4),
                    nullptr};
  EXPECT_EQ(shaar_devtools_frontend_view(engine, scope, window, tab), nullptr);
  EXPECT_EQ(shaar_tab_view_attach(engine, window, tab, &error),
            SHAAR_NOT_FOUND);
  EXPECT_EQ(error.code, SHAAR_NOT_FOUND);
  shaar_tab_probe_state state = {};
  state.size = sizeof(state);
  state.live_web_contents = 1;
  state.selected_native_tab = 1;
  state.displayed_native_web_contents = 1;
  state.context_is_private = 1;
  state.scope_owns_tab = 1;
  EXPECT_EQ(shaar_tab_get_probe_state(engine, scope, window, tab, &state, &error),
            SHAAR_NOT_FOUND);
  EXPECT_EQ(error.code, SHAAR_NOT_FOUND);
  EXPECT_EQ(state.live_web_contents, 0);
  EXPECT_EQ(state.selected_native_tab, 0);
  EXPECT_EQ(state.displayed_native_web_contents, 0);
  EXPECT_EQ(state.context_is_private, 0);
  EXPECT_EQ(state.scope_owns_tab, 0);
  shaar_scope ambiguous{sizeof(shaar_scope),
                        reinterpret_cast<shaar_profile *>(4),
                        reinterpret_cast<shaar_private_session *>(5)};
  EXPECT_EQ(shaar_tab_get_probe_state(engine, ambiguous, window, tab, &state,
                                     &error), SHAAR_INVALID_ARGUMENT);
  state.size = sizeof(state) - 1;
  EXPECT_EQ(shaar_tab_get_probe_state(engine, scope, window, tab, &state, &error),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(error.code, SHAAR_INVALID_ARGUMENT);
}

}  // namespace
}  // namespace shaar::windows_tabs
