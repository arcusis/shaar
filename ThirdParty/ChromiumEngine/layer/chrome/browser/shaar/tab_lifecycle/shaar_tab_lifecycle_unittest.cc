// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/tab_lifecycle/shaar_tab_lifecycle.h"

#include "content/browser/renderer_host/page_lifecycle_state_manager.h"
#include "content/browser/renderer_host/render_view_host_impl.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/visibility.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/test/test_renderer_host.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "third_party/blink/public/mojom/page/page.mojom.h"

namespace shaar::tab_lifecycle {
namespace {

class TabLifecyclePageTest : public content::RenderViewHostTestHarness {};

class HideCounter final : public content::WebContentsObserver {
 public:
  explicit HideCounter(content::WebContents* contents)
      : WebContentsObserver(contents) {}

  void OnVisibilityChanged(content::Visibility visibility) override {
    count += visibility == content::Visibility::HIDDEN;
  }

  int count = 0;
};

TabSleepSignals Audible() {
  TabSleepSignals signals;
  signals.audible = true;
  return signals;
}

TEST(TabLifecycleTest, FreezeBlocksVisibleAudibleCaptureAndFormEntry) {
  TabSleepSignals visible;
  visible.visible = true;
  EXPECT_STREQ("visible tab stays awake", TabSleepBlock(visible));

  EXPECT_STREQ("audible tab stays awake", TabSleepBlock(Audible()));

  TabSleepSignals capturing;
  capturing.capturing = true;
  EXPECT_STREQ("capturing tab stays awake", TabSleepBlock(capturing));

  TabSleepSignals form_entry;
  form_entry.form_entry = true;
  EXPECT_STREQ("a tab with unsaved form entry stays awake",
               TabSleepBlock(form_entry));

  TabSleepSignals document;
  document.document_picture_in_picture = true;
  EXPECT_STREQ("a tab with a picture-in-picture document stays awake",
               TabSleepBlock(document));
  EXPECT_EQ(nullptr, TabSleepBlock(TabSleepSignals()));
}

// The state that Chromium sends to the renderer of a page.
blink::mojom::PageLifecycleStatePtr RendererState(
    content::WebContents* contents) {
  return static_cast<content::RenderViewHostImpl*>(
             contents->GetPrimaryMainFrame()->GetRenderViewHost())
      ->GetPageLifecycleStateManager()
      ->CalculatePageLifecycleState();
}

TEST_F(TabLifecyclePageTest, WakingAHiddenPageEndsItsFreezeAndKeepsItHidden) {
  web_contents()->WasHidden();
  web_contents()->SetPageFrozen(true);
  ASSERT_TRUE(RendererState(web_contents())->is_frozen);

  WakePage(web_contents());
  EXPECT_FALSE(RendererState(web_contents())->is_frozen);
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::HIDDEN);

  web_contents()->WasShown();
  EXPECT_EQ(RendererState(web_contents())->visibility,
            blink::mojom::PageVisibilityState::kVisible);
}

TEST_F(TabLifecyclePageTest, WakingACoveredPageEndsItsFreeze) {
  web_contents()->WasOccluded();
  web_contents()->SetPageFrozen(true);
  ASSERT_TRUE(RendererState(web_contents())->is_frozen);

  WakePage(web_contents());
  EXPECT_FALSE(RendererState(web_contents())->is_frozen);
}

TEST_F(TabLifecyclePageTest, ShowingAFrozenPageEndsItsFreezeWithoutAnotherHide) {
  web_contents()->WasHidden();
  web_contents()->SetPageFrozen(true);
  ASSERT_TRUE(RendererState(web_contents())->is_frozen);

  web_contents()->WasShown();
  EXPECT_FALSE(RendererState(web_contents())->is_frozen);
  HideCounter hides(web_contents());
  WakePage(web_contents());
  EXPECT_EQ(hides.count, 0);
  EXPECT_FALSE(RendererState(web_contents())->is_frozen);
  EXPECT_EQ(web_contents()->GetVisibility(), content::Visibility::VISIBLE);

  // It can sleep and wake again.
  web_contents()->WasHidden();
  EXPECT_FALSE(RendererState(web_contents())->is_frozen);
  web_contents()->SetPageFrozen(true);
  EXPECT_TRUE(RendererState(web_contents())->is_frozen);
  WakePage(web_contents());
  EXPECT_FALSE(RendererState(web_contents())->is_frozen);
}

TEST(TabLifecycleTest, DiscardAllowsOnlyProactiveAndUrgent) {
  const TabSleepSignals clear;
  EXPECT_EQ(nullptr, TabDiscardBlock(TabDiscardReason::kProactive, clear));
  EXPECT_EQ(nullptr, TabDiscardBlock(TabDiscardReason::kUrgent, clear));
  EXPECT_STREQ("discard reason is not available to the app",
               TabDiscardBlock(TabDiscardReason::kExternal, clear));
  EXPECT_STREQ("discard reason is not available to the app",
               TabDiscardBlock(TabDiscardReason::kSuggested, clear));
  EXPECT_STREQ(
      "discard reason is not available to the app",
      TabDiscardBlock(TabDiscardReason::kFrozenWithGrowingMemory, clear));
  EXPECT_STREQ("audible tab stays awake",
               TabDiscardBlock(TabDiscardReason::kUrgent, Audible()));

  TabSleepSignals visible;
  visible.visible = true;
  EXPECT_STREQ("visible tab stays awake",
               TabDiscardBlock(TabDiscardReason::kProactive, visible));
}

}  // namespace
}  // namespace shaar::tab_lifecycle
