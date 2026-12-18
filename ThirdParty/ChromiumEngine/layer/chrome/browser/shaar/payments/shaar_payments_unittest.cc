// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/payments/shaar_payments.h"

#include "testing/gtest/include/gtest/gtest.h"

namespace shaar::payments {

TEST(ShaarPaymentsTest, AllowsSheetOverVisiblePageOfVisibleWindow) {
  EXPECT_TRUE(AllowsPaymentSheet({.window_visible = true,
                                  .window_miniaturized = false,
                                  .page_visibility =
                                      content::Visibility::VISIBLE}));
}

TEST(ShaarPaymentsTest, RefusesHiddenMinimizedAndBackgroundPages) {
  EXPECT_FALSE(AllowsPaymentSheet({.window_visible = false,
                                   .page_visibility =
                                       content::Visibility::VISIBLE}));
  EXPECT_FALSE(AllowsPaymentSheet({.window_visible = true,
                                   .window_miniaturized = true,
                                   .page_visibility =
                                       content::Visibility::VISIBLE}));
  EXPECT_FALSE(AllowsPaymentSheet({.window_visible = true,
                                   .page_visibility =
                                       content::Visibility::HIDDEN}));
  EXPECT_FALSE(AllowsPaymentSheet({.window_visible = true,
                                   .page_visibility =
                                       content::Visibility::OCCLUDED}));
  EXPECT_FALSE(AllowsPaymentSheet({}));
}

TEST(ShaarPaymentsTest, SheetIsCentredAtTheTopOfThePage) {
  EXPECT_EQ(gfx::Rect(450, 100, 300, 400),
            SheetBounds(gfx::Rect(200, 100, 800, 600), gfx::Size(300, 400)));
}

TEST(ShaarPaymentsTest, SheetNeverExceedsThePage) {
  EXPECT_EQ(gfx::Rect(10, 20, 200, 150),
            SheetBounds(gfx::Rect(10, 20, 200, 150), gfx::Size(500, 900)));
  EXPECT_EQ(gfx::Rect(110, 20, 0, 0),
            SheetBounds(gfx::Rect(10, 20, 200, 150), gfx::Size(-5, -5)));
}

TEST(ShaarPaymentsTest, PagesWithoutContentsAreNotShaarHosted) {
  EXPECT_FALSE(HostsPage(nullptr));
  EXPECT_FALSE(IsHostWindowActive(nullptr));
}

}  // namespace shaar::payments
