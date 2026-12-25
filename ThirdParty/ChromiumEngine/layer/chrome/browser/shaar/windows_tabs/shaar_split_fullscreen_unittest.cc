// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include <memory>

#include "base/command_line.h"
#include "base/memory/raw_ptr.h"
#include "base/test/test_future.h"
#include "base/test/scoped_command_line.h"
#include "chrome/browser/ui/exclusive_access/exclusive_access_context.h"
#include "chrome/browser/ui/exclusive_access/exclusive_access_manager.h"
#include "chrome/browser/ui/exclusive_access/fullscreen_controller.h"
#include "chrome/test/base/testing_profile.h"
#include "content/browser/renderer_host/render_frame_host_impl.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_delegate.h"
#include "content/public/test/test_renderer_host.h"
#include "content/public/test/web_contents_tester.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "third_party/blink/public/mojom/frame/fullscreen.mojom.h"
#include "url/gurl.h"

namespace shaar::windows_tabs {
namespace {

// A window whose active tab is the page in the left pane.
class LeftPaneIsActive final : public ExclusiveAccessContext {
 public:
  explicit LeftPaneIsActive(content::WebContents* active) : active_(active) {}

  Profile* GetProfile() override {
    return Profile::FromBrowserContext(active_->GetBrowserContext());
  }
  bool IsFullscreen() const override { return false; }
  void EnterFullscreen(const url::Origin&,
                       ExclusiveAccessBubbleType,
                       FullscreenTabParams) override {}
  void ExitFullscreen() override {}
  void UpdateExclusiveAccessBubble(const ExclusiveAccessBubbleParams&,
                                   ExclusiveAccessBubbleHideCallback) override {
  }
  bool IsExclusiveAccessBubbleDisplayed() const override { return false; }
  void OnExclusiveAccessUserInput() override {}
  content::WebContents* GetWebContentsForExclusiveAccess() override {
    return active_;
  }
  bool CanUserEnterFullscreen() const override { return true; }
  bool CanUserExitFullscreen() const override { return true; }

 private:
  const raw_ptr<content::WebContents> active_;
};

// Counts the requests that Chromium passes on to the window, and refuses them.
class CountsRequests final : public content::WebContentsDelegate {
 public:
  bool CanEnterFullscreenModeForTab(content::RenderFrameHost*) override {
    ++requests_;
    return false;
  }
  int requests() const { return requests_; }

 private:
  int requests_ = 0;
};

class SplitFullscreenTest : public content::RenderViewHostTestHarness {
 protected:
  void SetUp() override {
    content::RenderViewHostTestHarness::SetUp();
    command_line_.GetProcessCommandLine()->AppendSwitch("shaar-embedder");
    NavigateAndCommit(GURL("https://left.test/"));
    right_ = CreateTestWebContents();
    content::WebContentsTester::For(right_.get())
        ->NavigateAndCommit(GURL("https://right.test/"));
    right_->WasShown();
    context_ = std::make_unique<LeftPaneIsActive>(web_contents());
    manager_ = std::make_unique<ExclusiveAccessManager>(context_.get());
  }

  void TearDown() override {
    manager_.reset();
    context_.reset();
    right_.reset();
    content::RenderViewHostTestHarness::TearDown();
  }

  std::unique_ptr<content::BrowserContext> CreateBrowserContext() override {
    return std::make_unique<TestingProfile>();
  }

  FullscreenController* controller() {
    return manager_->fullscreen_controller();
  }
  bool MayEnter(content::WebContents* page) {
    return controller()->CanEnterFullscreenModeForTab(
        page->GetPrimaryMainFrame());
  }

  base::test::ScopedCommandLine command_line_;
  std::unique_ptr<content::WebContents> right_;
  std::unique_ptr<LeftPaneIsActive> context_;
  std::unique_ptr<ExclusiveAccessManager> manager_;
};

TEST_F(SplitFullscreenTest, ThePageInTheOtherPaneMayEnter) {
  EXPECT_TRUE(MayEnter(web_contents()));
  ASSERT_TRUE(MayEnter(right_.get()));
  controller()->EnterFullscreenModeForTab(right_->GetPrimaryMainFrame(), {});
  EXPECT_EQ(controller()->GetFullscreenState(right_.get()).target_mode,
            content::FullscreenMode::kContent);
  EXPECT_EQ(controller()->GetFullscreenState(web_contents()).target_mode,
            content::FullscreenMode::kWindowed);
}

TEST_F(SplitFullscreenTest, ATabInTheBackgroundMayNot) {
  right_->WasHidden();
  EXPECT_FALSE(MayEnter(right_.get()));
}

TEST_F(SplitFullscreenTest, NoPageTakesTheScreenFromAnother) {
  controller()->EnterFullscreenModeForTab(main_rfh(), {});
  EXPECT_FALSE(MayEnter(right_.get()));
}

// Chromium asks for a click before it asks the window, whichever tab is active.
TEST_F(SplitFullscreenTest, APageThatNobodyClickedMayNot) {
  CountsRequests window;
  right_->SetDelegate(&window);
  auto* const frame = static_cast<content::RenderFrameHostImpl*>(
      right_->GetPrimaryMainFrame());
  base::test::TestFuture<bool> granted;
  frame->EnterFullscreen(blink::mojom::FullscreenOptions::New(),
                         granted.GetCallback());
  EXPECT_FALSE(granted.Take());
  EXPECT_EQ(window.requests(), 0);

  content::RenderFrameHostTester::For(frame)->SimulateUserActivation();
  frame->EnterFullscreen(blink::mojom::FullscreenOptions::New(),
                         granted.GetCallback());
  EXPECT_FALSE(granted.Take());
  EXPECT_EQ(window.requests(), 1);
  right_->SetDelegate(nullptr);
}

TEST_F(SplitFullscreenTest, ChromiumItselfAsksTheActiveTabOnly) {
  command_line_.GetProcessCommandLine()->RemoveSwitch("shaar-embedder");
  EXPECT_FALSE(MayEnter(right_.get()));
}

}  // namespace
}  // namespace shaar::windows_tabs
