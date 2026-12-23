// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/javascript_dialogs/shaar_javascript_dialogs.h"

#include <cstdint>
#include <optional>
#include <string>

#include "base/functional/bind.h"
#include "base/functional/callback.h"
#include "base/functional/callback_helpers.h"
#include "chrome/browser/shaar/lifecycle/shaar_lifecycle.h"
#include "chrome/browser/shaar/public/shaar_engine.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#include "content/public/test/test_renderer_host.h"
#include "testing/gtest/include/gtest/gtest.h"

namespace shaar::javascript_dialogs {
namespace {

content::JavaScriptDialogManager::DialogClosedCallback WriteTo(
    std::optional<bool>* answer) {
  return base::BindOnce([](std::optional<bool>* out, bool accepted,
                           const std::u16string&) { *out = accepted; },
                        answer);
}

// A page in a tab of a window that exists only for the test.
class ClosingWindowTest : public content::RenderViewHostTestHarness {
 protected:
  static constexpr char kWindow[] = "closing-window";
  static constexpr char kOtherWindow[] = "other-window";

  void SetUp() override {
    content::RenderViewHostTestHarness::SetUp();
    static constexpr char kDataRoot[] = ".";
    shaar_config config = {};
    config.size = sizeof(config);
    config.requested_major = SHAAR_ENGINE_ABI_MAJOR;
    config.requested_minor = SHAAR_ENGINE_ABI_MINOR;
    config.data_root = {kDataRoot, sizeof(kDataRoot) - 1};
    config.on_event = [](void*, const shaar_event*) {};
    ASSERT_EQ(shaar_engine_create(&config, &engine_, &error_), SHAAR_OK);
    ASSERT_EQ(shaar_window_open(engine_, SHAAR_WINDOW_REGULAR, nullptr,
                                {kWindow, sizeof(kWindow) - 1}, &window_,
                                &error_),
              SHAAR_OK);
    tab_ = windows_tabs::RegisterTabForTesting(engine_, window_, "profile",
                                               "tab", web_contents());
    ASSERT_NE(tab_, 0u);
  }

  void TearDown() override {
    windows_tabs::CleanupTabForTesting(tab_);
    window_ = nullptr;
    shaar_engine_release(engine_);
    engine_ = nullptr;
    content::RenderViewHostTestHarness::TearDown();
  }

  std::optional<bool> AnswerToTheQuestionOfThePage() {
    std::optional<bool> answer;
    Manager().RunBeforeUnloadDialog(web_contents(), nullptr, false,
                                    WriteTo(&answer));
    return answer;
  }

  shaar_engine* engine_ = nullptr;
  shaar_window* window_ = nullptr;
  uint64_t tab_ = 0;
  shaar_error error_ = {.size = sizeof(shaar_error)};
};

TEST_F(ClosingWindowTest, APageThatAsksWhileItsWindowClosesLeaves) {
  EXPECT_FALSE(windows_tabs::WindowOfPageIsClosing(web_contents()));
  EXPECT_EQ(AnswerToTheQuestionOfThePage(), std::optional<bool>(false));
  ASSERT_EQ(shaar_window_close(window_, &error_), SHAAR_OK);
  EXPECT_TRUE(windows_tabs::WindowOfPageIsClosing(web_contents()));
  EXPECT_FALSE(windows_tabs::WindowOfPageIsClosing(nullptr));
  EXPECT_EQ(AnswerToTheQuestionOfThePage(), std::optional<bool>(true));
}

TEST_F(ClosingWindowTest, OnlyTheOpenQuestionsOfTheWindowAreAnswered) {
  auto* other = reinterpret_cast<content::WebContents*>(0x65);
  std::optional<bool> question;
  std::optional<bool> confirm;
  std::optional<bool> elsewhere;
  AddPendingDialogForTesting(engine_, web_contents(), true, WriteTo(&question),
                             kWindow);
  AddPendingDialogForTesting(engine_, web_contents(), false, WriteTo(&confirm),
                             kWindow);
  AddPendingDialogForTesting(engine_, other, true, WriteTo(&elsewhere),
                             kOtherWindow);
  ASSERT_EQ(shaar_window_close(window_, &error_), SHAAR_OK);
  EXPECT_EQ(question, std::optional<bool>(true));
  EXPECT_FALSE(confirm.has_value());
  EXPECT_FALSE(elsewhere.has_value());
  EXPECT_TRUE(ClosePendingDialogs(web_contents(), false, {}));
  EXPECT_TRUE(ClosePendingDialogs(other, false, {}));
}

// The answer ends the last page, and its window with it.
TEST_F(ClosingWindowTest, TheWindowMayEndWithTheAnswer) {
  AddPendingDialogForTesting(
      engine_, web_contents(), true,
      base::BindOnce(
          [](uint64_t tab, shaar_window* window, bool, const std::u16string&) {
            windows_tabs::CleanupTabForTesting(tab);
            windows_tabs::FinalizeWindowForTesting(window);
          },
          tab_, window_),
      kWindow);
  EXPECT_EQ(shaar_window_close(window_, &error_), SHAAR_OK);
  EXPECT_EQ(shaar_window_close(window_, &error_), SHAAR_NOT_FOUND);
}

}  // namespace

TEST(ShaarJavaScriptDialogTest, OnlyOwnedRegularTabsReachTheHost) {
  EXPECT_FALSE(DialogMayBePresented(false, true, false));
  EXPECT_FALSE(DialogMayBePresented(true, false, false));
  EXPECT_FALSE(DialogMayBePresented(false, false, false));
  EXPECT_TRUE(DialogMayBePresented(true, true, false));
}

TEST(ShaarJavaScriptDialogTest, EveryOwnedTabCanAskWhetherToLeave) {
  EXPECT_TRUE(DialogMayBePresented(true, true, true));
  EXPECT_TRUE(DialogMayBePresented(true, false, true));
  EXPECT_FALSE(DialogMayBePresented(false, true, true));
  EXPECT_FALSE(DialogMayBePresented(false, false, true));
}

TEST(ShaarJavaScriptDialogTest, OnlyTheSessionOfThePageMayAnswer) {
  EXPECT_TRUE(DialogBelongsToScope("", false, ""));
  EXPECT_TRUE(DialogBelongsToScope("session-1", true, "session-1"));
  EXPECT_FALSE(DialogBelongsToScope("session-1", true, "session-2"));
  EXPECT_FALSE(DialogBelongsToScope("session-1", false, ""));
  EXPECT_FALSE(DialogBelongsToScope("", true, "session-1"));
  EXPECT_FALSE(DialogBelongsToScope("", true, ""));
}

TEST(ShaarJavaScriptDialogTest, SuppressedDialogsUseSafeDefaults) {
  EXPECT_TRUE(SuppressedDialogAccepted(content::JAVASCRIPT_DIALOG_TYPE_ALERT));
  EXPECT_FALSE(SuppressedDialogAccepted(content::JAVASCRIPT_DIALOG_TYPE_CONFIRM));
  EXPECT_FALSE(SuppressedDialogAccepted(content::JAVASCRIPT_DIALOG_TYPE_PROMPT));
}

TEST(ShaarJavaScriptDialogTest, LeavingWithNoPendingPromptDoesNothing) {
  LeavePendingBeforeUnload(nullptr);
  LeavePendingBeforeUnload(reinterpret_cast<shaar_engine*>(0x51));
  EXPECT_FALSE(lifecycle::QuitSkipsBeforeUnload(
      reinterpret_cast<shaar_engine*>(0x51)));
}

TEST(ShaarJavaScriptDialogTest, HiddenDialogsLeaveRoomForTheTabInFront) {
  auto* engine = reinterpret_cast<shaar_engine*>(0x51);
  auto tab = [](uintptr_t number) {
    return reinterpret_cast<content::WebContents*>(0x1000 + 0x10 * number);
  };
  auto wait_in = [&](uintptr_t number) {
    AddPendingDialogForTesting(engine, tab(number), false, base::DoNothing());
  };
  for (uintptr_t number = 0; number < 8; ++number)
    wait_in(number);
  EXPECT_TRUE(HasRoomFor(tab(8), false));
  EXPECT_FALSE(HasRoomFor(tab(0), false));

  for (uintptr_t number = 8; number < 64; ++number)
    wait_in(number);
  EXPECT_FALSE(HasRoomFor(tab(64), false));
  EXPECT_TRUE(HasRoomFor(tab(64), true));
  EXPECT_TRUE(HasRoomFor(tab(0), true));

  for (uintptr_t number = 0; number < 64; ++number)
    EXPECT_TRUE(ClosePendingDialogs(tab(number), false, {}));
  EXPECT_TRUE(HasRoomFor(tab(0), false));
}

TEST(ShaarJavaScriptDialogTest, QuestionsWhetherToLeaveTakeNoRoom) {
  auto* engine = reinterpret_cast<shaar_engine*>(0x51);
  auto* contents = reinterpret_cast<content::WebContents*>(0x64);
  AddPendingDialogForTesting(engine, contents, true, base::DoNothing());
  EXPECT_TRUE(HasRoomFor(contents, false));
  EXPECT_TRUE(ClosePendingDialogs(contents, false, {}));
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
