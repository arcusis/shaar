// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/javascript_dialogs/shaar_javascript_dialogs.h"

#include "chrome/browser/shaar/lifecycle/shaar_lifecycle.h"

#include "testing/gtest/include/gtest/gtest.h"

namespace shaar::javascript_dialogs {

TEST(ShaarJavaScriptDialogTest, SuppressesBackgroundAndPrivateTabs) {
  EXPECT_FALSE(DialogMayBePresented(false, true));
  EXPECT_FALSE(DialogMayBePresented(true, false));
  EXPECT_TRUE(DialogMayBePresented(true, true));
  EXPECT_FALSE(DialogMayBePresented(false, true, true));
  EXPECT_TRUE(DialogMayBePresented(true, true, true));
  EXPECT_FALSE(DialogMayBePresented(false, false, true));
}

TEST(ShaarJavaScriptDialogTest, SuppressedDialogsUseSafeDefaults) {
  EXPECT_TRUE(SuppressedDialogAccepted(content::JAVASCRIPT_DIALOG_TYPE_ALERT));
  EXPECT_FALSE(SuppressedDialogAccepted(content::JAVASCRIPT_DIALOG_TYPE_CONFIRM));
  EXPECT_FALSE(SuppressedDialogAccepted(content::JAVASCRIPT_DIALOG_TYPE_PROMPT));
}

TEST(ShaarJavaScriptDialogTest, BeforeUnloadReplyRemainsBoundToLiveOwnedTab) {
  EXPECT_TRUE(DialogReplyMayBeAccepted(true, true, false));
  EXPECT_TRUE(DialogReplyMayBeAccepted(true, true, true));
  EXPECT_FALSE(DialogReplyMayBeAccepted(true, false, false));
  EXPECT_FALSE(DialogReplyMayBeAccepted(true, false, true));
  EXPECT_FALSE(DialogReplyMayBeAccepted(false, true, false));
  EXPECT_TRUE(DialogReplyMayBeAccepted(false, true, true));
}

TEST(ShaarJavaScriptDialogTest, LeavingWithNoPendingPromptDoesNothing) {
  LeavePendingBeforeUnload(nullptr);
  LeavePendingBeforeUnload(reinterpret_cast<shaar_engine*>(0x51));
  EXPECT_FALSE(lifecycle::QuitSkipsBeforeUnload(
      reinterpret_cast<shaar_engine*>(0x51)));
}

TEST(ShaarJavaScriptDialogTest, RegistersTheTypedReplyOperation) {
  ShaarModuleRegistry registry;
  Register(&registry);
  EXPECT_NE(registry.Find(SHAAR_OP_JAVASCRIPT_DIALOG_REPLY), nullptr);
}

}  // namespace shaar::javascript_dialogs
