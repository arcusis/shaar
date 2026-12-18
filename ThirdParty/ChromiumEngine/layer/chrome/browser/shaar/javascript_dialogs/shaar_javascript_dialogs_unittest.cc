// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/javascript_dialogs/shaar_javascript_dialogs.h"

#include <optional>
#include <string>

#include "base/functional/bind.h"
#include "base/functional/callback.h"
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

TEST(ShaarJavaScriptDialogTest, DevToolsAnswerClosesOnlyThatPagesPrompts) {
  auto* engine = reinterpret_cast<shaar_engine*>(0x51);
  auto* answered = reinterpret_cast<content::WebContents*>(0x61);
  auto* other = reinterpret_cast<content::WebContents*>(0x62);
  std::optional<bool> answered_result;
  std::optional<bool> other_result;
  AddPendingDialogForTesting(
      engine, answered, true,
      base::BindOnce([](std::optional<bool>* out, bool accepted,
                        const std::u16string&) { *out = accepted; },
                     &answered_result));
  AddPendingDialogForTesting(
      engine, other, true,
      base::BindOnce([](std::optional<bool>* out, bool accepted,
                        const std::u16string&) { *out = accepted; },
                     &other_result));

  Manager manager;
  EXPECT_TRUE(manager.HandleJavaScriptDialog(answered, false, nullptr));
  EXPECT_EQ(answered_result, std::optional<bool>(false));
  EXPECT_FALSE(other_result.has_value());
  // The answered prompt is gone, so a second DevTools answer finds nothing.
  EXPECT_FALSE(manager.HandleJavaScriptDialog(answered, true, nullptr));

  manager.CancelDialogs(other, false);
  EXPECT_EQ(other_result, std::optional<bool>(false));
}

TEST(ShaarJavaScriptDialogTest, DevToolsAnswerPassesAcceptAndPromptText) {
  auto* contents = reinterpret_cast<content::WebContents*>(0x63);
  std::optional<bool> accepted;
  std::u16string input;
  AddPendingDialogForTesting(
      reinterpret_cast<shaar_engine*>(0x51), contents, false,
      base::BindOnce(
          [](std::optional<bool>* accepted_out, std::u16string* input_out,
             bool value, const std::u16string& text) {
            *accepted_out = value;
            *input_out = text;
          },
          &accepted, &input));
  const std::u16string prompt = u"typed by DevTools";
  EXPECT_TRUE(Manager().HandleJavaScriptDialog(contents, true, &prompt));
  EXPECT_EQ(accepted, std::optional<bool>(true));
  EXPECT_EQ(input, prompt);
}

TEST(ShaarJavaScriptDialogTest, DevToolsAnswerWithoutPromptIsNotHandled) {
  EXPECT_FALSE(Manager().HandleJavaScriptDialog(nullptr, true, nullptr));
  EXPECT_FALSE(ClosePendingDialogs(
      reinterpret_cast<content::WebContents*>(0x64), false, {}));
}

TEST(ShaarJavaScriptDialogTest, RegistersTheTypedReplyOperation) {
  ShaarModuleRegistry registry;
  Register(&registry);
  EXPECT_NE(registry.Find(SHAAR_OP_JAVASCRIPT_DIALOG_REPLY), nullptr);
}

}  // namespace shaar::javascript_dialogs
