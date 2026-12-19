// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import <AppKit/AppKit.h>

#include <memory>
#include <optional>
#include <utility>

#include "base/files/file_path.h"
#include "base/functional/bind.h"
#include "base/run_loop.h"
#include "base/test/scoped_command_line.h"
#include "chrome/browser/ui/bookmarks/bookmark_tab_helper.h"
#include "chrome/browser/ui/cocoa/tab_contents/web_drag_bookmark_handler_mac.h"
#include "chrome/browser/ui/views/tab_contents/chrome_web_contents_view_delegate_views_mac.h"
#include "chrome/test/base/testing_profile.h"
#include "content/browser/web_contents/web_contents_impl.h"
#include "content/browser/web_contents/web_drag_dest_mac.h"
#include "content/common/web_contents_ns_view_bridge.mojom.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_delegate.h"
#include "content/public/browser/web_drag_dest_delegate.h"
#include "content/public/common/drop_data.h"
#include "content/public/test/test_renderer_host.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "ui/base/clipboard/file_info.h"
#include "ui/gfx/geometry/point_f.h"

@interface ShaarDropHostProbeWindow : NSWindow
@property(nonatomic) BOOL probeVisible;
@property(nonatomic) BOOL probeMiniaturized;
@property(nonatomic) int makeKeyAndOrderFrontCount;
@end

@implementation ShaarDropHostProbeWindow
- (BOOL)isVisible {
  return self.probeVisible;
}
- (BOOL)isMiniaturized {
  return self.probeMiniaturized;
}
- (void)makeKeyAndOrderFront:(id)sender {
  self.makeKeyAndOrderFrontCount += 1;
}
@end

namespace shaar::windows_tabs {
namespace {

class DragEndTrackingDelegate final : public content::WebContentsDelegate {
 public:
  void HandleDragEnded() override { ++handle_drag_ended_count; }

  int handle_drag_ended_count = 0;
};

class DropOrderTrackingDragDelegate final : public content::WebDragDestDelegate {
 public:
  explicit DropOrderTrackingDragDelegate(WebDragDest* drag_dest)
      : drag_dest_(drag_dest) {}

  void DragInitialize(content::WebContents* contents) override {}
  void OnDragOver() override {}
  void OnDragEnter() override {}
  void OnDragLeave() override {}
  void OnDrop() override {
    ++drop_count;
    drop_data_was_cleared_before_on_drop =
        ([drag_dest_ currentDropData] == nullptr);
  }

  int drop_count = 0;
  bool drop_data_was_cleared_before_on_drop = false;

 private:
  WebDragDest* __weak drag_dest_;
};

class ShaarFinderDropTest : public content::RenderViewHostTestHarness {
 protected:
  std::unique_ptr<content::BrowserContext> CreateBrowserContext() override {
    return std::make_unique<TestingProfile>();
  }
};

// Patch 0192: ungoogled-chromium stripped HandleOnPerformingDrop when
// disabling Safe Browsing, dropping both document_is_handling_drag = true and
// HandleDragEnded(). Verify OnPerformingDrop restores both so Blink never
// forces a default action over a page's drop handler.
TEST_F(ShaarFinderDropTest,
       OnPerformingDropSetsDocumentIsHandlingDragAndEndsDrag) {
  DragEndTrackingDelegate contents_delegate;
  web_contents()->SetDelegate(&contents_delegate);
  ChromeWebContentsViewDelegateViewsMac view_delegate(web_contents());

  content::DropData input;
  input.filenames.emplace_back(base::FilePath("/tmp/example.txt"),
                               base::FilePath("example.txt"));
  input.document_is_handling_drag = false;

  std::optional<content::DropData> output;
  view_delegate.OnPerformingDrop(
      input, base::BindOnce(
                 [](std::optional<content::DropData>* target,
                    std::optional<content::DropData> result) {
                   *target = std::move(result);
                 },
                 &output));

  ASSERT_TRUE(output.has_value());
  EXPECT_TRUE(output->document_is_handling_drag);
  ASSERT_EQ(output->filenames.size(), 1u);
  EXPECT_EQ(output->filenames[0].path, base::FilePath("/tmp/example.txt"));
  EXPECT_EQ(output->filenames[0].display_name, base::FilePath("example.txt"));
  EXPECT_EQ(contents_delegate.handle_drag_ended_count, 1);

  web_contents()->SetDelegate(nullptr);
}

// Patch 0192: Under --shaar-embedder, WebDragBookmarkHandlerMac::OnDrop()
// must focus the page's visible host NSWindow instead of calling
// BrowserWindow::Show() on Chromium's hidden BrowserNativeWidgetWindow.
TEST_F(ShaarFinderDropTest,
       WebDragBookmarkHandlerOnDropFocusesOnlyVisibleHostWindowInShaar) {
  base::test::ScopedCommandLine command_line;
  command_line.GetProcessCommandLine()->AppendSwitch("shaar-embedder");

  BookmarkTabHelper::CreateForWebContents(web_contents());
  WebDragBookmarkHandlerMac handler;
  handler.DragInitialize(web_contents());

  ShaarDropHostProbeWindow* host_window = [[ShaarDropHostProbeWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, 800, 600)
                styleMask:NSWindowStyleMaskBorderless
                  backing:NSBackingStoreBuffered
                    defer:YES];
  NSView* page_view = web_contents()->GetNativeView().GetNativeNSView();
  [host_window.contentView addSubview:page_view];

  host_window.probeVisible = NO;
  host_window.probeMiniaturized = NO;
  handler.OnDrop();
  EXPECT_EQ(host_window.makeKeyAndOrderFrontCount, 0);

  host_window.probeVisible = YES;
  host_window.probeMiniaturized = YES;
  handler.OnDrop();
  EXPECT_EQ(host_window.makeKeyAndOrderFrontCount, 0);

  host_window.probeMiniaturized = NO;
  handler.OnDrop();
  EXPECT_EQ(host_window.makeKeyAndOrderFrontCount, 1);

  [page_view removeFromSuperview];
}

// Patch 0192: WebDragDest must clear cached drop state before notifying
// OnPerformingDrop / WebDragDestDelegate::OnDrop so synchronous activation
// cannot trigger a stale DragTargetDragLeave.
TEST_F(ShaarFinderDropTest,
       WebDragDestClearsCachedDropDataBeforeDelegateOnDrop) {
  WebDragDest* drag_dest = [[WebDragDest alloc]
      initWithWebContentsImpl:static_cast<content::WebContentsImpl*>(
                                  web_contents())];
  DropOrderTrackingDragDelegate tracking_delegate(drag_dest);
  [drag_dest setDragDelegate:&tracking_delegate];

  ChromeWebContentsViewDelegateViewsMac view_delegate(web_contents());

  content::DropData drop_data;
  drop_data.filenames.emplace_back(base::FilePath("/tmp/example.txt"),
                                   base::FilePath("example.txt"));
  drop_data.document_is_handling_drag = false;
  [drag_dest setDropData:drop_data];

  remote_cocoa::mojom::DraggingInfo info;
  info.location_in_view = gfx::PointF(10, 10);
  info.location_in_screen = gfx::PointF(100, 100);
  info.operation_mask = NSDragOperationCopy;

  [drag_dest draggingEntered:&info];
  base::RunLoop().RunUntilIdle();
  ASSERT_NE([drag_dest currentDropData], nullptr);

  BOOL accepted = [drag_dest performDragOperation:&info
                      withWebContentsViewDelegate:&view_delegate];
  EXPECT_TRUE(accepted);
  base::RunLoop().RunUntilIdle();

  EXPECT_EQ(tracking_delegate.drop_count, 1);
  EXPECT_TRUE(tracking_delegate.drop_data_was_cleared_before_on_drop);
  EXPECT_EQ([drag_dest currentDropData], nullptr);
}

}  // namespace
}  // namespace shaar::windows_tabs
