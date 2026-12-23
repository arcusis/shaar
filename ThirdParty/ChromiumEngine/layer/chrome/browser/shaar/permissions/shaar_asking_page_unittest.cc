// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/permissions/shaar_asking_page.h"

#include <memory>

#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "chrome/browser/shaar/local_network/shaar_local_network_rule.h"
#include "chrome/browser/shaar/permissions/shaar_asking_page_test_support.h"
#include "content/public/browser/render_frame_host.h"
#include "testing/gtest/include/gtest/gtest.h"

namespace shaar::permissions {
namespace {

using AskingPageBindingTest = AskingPageTest;

TEST_F(AskingPageBindingTest, StaysWithTheDocumentWhenTheAddressChanges) {
  auto page = AskingPage::For(main_rfh(), base::DoNothing());
  ASSERT_TRUE(page);
  ChangeAddress("https://site.test/call/room-2");
  EXPECT_TRUE(page->IsStillAsking());
}

TEST_F(AskingPageBindingTest, EndsWithTheDocument) {
  int left = 0;
  auto page = AskingPage::For(
      main_rfh(), base::BindOnce([](int* left) { ++*left; }, &left));
  ASSERT_TRUE(page);
  Load("https://other.test/");
  EXPECT_FALSE(page->IsStillAsking());
  task_environment()->RunUntilIdle();
  EXPECT_EQ(left, 1);
}

TEST_F(AskingPageBindingTest, IsSeenOnlyWithItsTab) {
  auto page = AskingPage::For(main_rfh(), base::DoNothing());
  ASSERT_TRUE(page);
  EXPECT_TRUE(page->IsShown());
  tab().selected = false;
  EXPECT_FALSE(page->IsShown());
  EXPECT_TRUE(page->IsStillAsking());
}

TEST_F(AskingPageBindingTest, StaysAwayWhenThePersonGoesBack) {
  int left = 0;
  auto page = AskingPage::For(
      main_rfh(), base::BindOnce([](int* left) { ++*left; }, &left));
  ASSERT_TRUE(page);
  Load("https://other.test/");
  content::NavigationSimulator::GoBack(web_contents());
  EXPECT_FALSE(page->IsStillAsking());
  task_environment()->RunUntilIdle();
  EXPECT_EQ(left, 1);
}

TEST_F(AskingPageBindingTest, EndsWithACrash) {
  auto page = AskingPage::For(main_rfh(), base::DoNothing());
  ASSERT_TRUE(page);
  process()->SimulateCrash();
  EXPECT_FALSE(page->IsStillAsking());
  EXPECT_FALSE(AskingPage::For(main_rfh(), base::DoNothing()));
}

TEST_F(AskingPageBindingTest, EndsWhenTheTabMovesOrGoesAway) {
  auto page = AskingPage::For(main_rfh(), base::DoNothing());
  ASSERT_TRUE(page);
  tab().window = nullptr;
  EXPECT_FALSE(page->IsStillAsking());
  DeleteContents();
  EXPECT_FALSE(page->IsStillAsking());
  EXPECT_FALSE(page->IsShown());
  EXPECT_EQ(page->Ask("question", "1", {}), SHAAR_NOT_FOUND);
}

TEST_F(AskingPageBindingTest, IsInAWindowWithoutASession) {
  auto page = AskingPage::For(main_rfh(), base::DoNothing());
  ASSERT_TRUE(page);
  tab().session_id = "session-1";
  EXPECT_FALSE(page->IsStillAsking());
  EXPECT_FALSE(AskingPage::For(main_rfh(), base::DoNothing()));
}

TEST_F(AskingPageBindingTest, NamesTheSiteOfTheAskingFrame) {
  auto page =
      AskingPage::For(AddFrame("https://embedded.test/widget"), base::DoNothing());
  ASSERT_TRUE(page);
  EXPECT_EQ(page->Ask("question", "1", {}), SHAAR_OK);
  EXPECT_EQ(sent().back().Text("origin"), "https://embedded.test/");
  EXPECT_EQ(sent().back().Text("pageURL"), kSite);
  EXPECT_EQ(sent().back().tab_id, kAskingTab);
}

TEST_F(AskingPageBindingTest, WaitsForTheNextClick) {
  AskingPage::For(main_rfh(), base::DoNothing())->WaitForClick();
  EXPECT_FALSE(AskingPage::For(main_rfh(), base::DoNothing()));
  EXPECT_FALSE(
      AskingPage::For(AddFrame("https://site.test/frame"), base::DoNothing()));
  LoadFromPage(kSite);
  EXPECT_FALSE(AskingPage::For(main_rfh(), base::DoNothing()));
  Click();
  EXPECT_TRUE(AskingPage::For(main_rfh(), base::DoNothing()));

  AskingPage::For(main_rfh(), base::DoNothing())->WaitForClick();
  Load(kSite);
  EXPECT_TRUE(AskingPage::For(main_rfh(), base::DoNothing()));
}

TEST_F(AskingPageBindingTest, WaitsForAFreshClickInAFloatingWindow) {
  AskingPage::For(main_rfh(), base::DoNothing())->WaitForClick();
  auto* frame = content::RenderFrameHostTester::For(main_rfh());
  // The click that opened the question does not count.
  frame->SimulateUserActivation();
  EXPECT_FALSE(AskingPage::For(main_rfh(), base::DoNothing()));
  task_environment()->FastForwardBy(base::Seconds(10));
  EXPECT_FALSE(AskingPage::For(main_rfh(), base::DoNothing()));
  frame->SimulateUserActivation();
  EXPECT_TRUE(AskingPage::For(main_rfh(), base::DoNothing()));
}

TEST_F(AskingPageBindingTest, IsNoTabOfAnAgent) {
  auto page = AskingPage::For(main_rfh(), base::DoNothing());
  ASSERT_TRUE(page);
  ASSERT_TRUE(local_network::SetRefused(web_contents(), true));
  EXPECT_FALSE(page->IsStillAsking());
  EXPECT_FALSE(AskingPage::For(main_rfh(), base::DoNothing()));
  // An old question does not come back without the mark.
  ASSERT_TRUE(local_network::SetRefused(web_contents(), false));
  EXPECT_FALSE(page->IsStillAsking());
  EXPECT_TRUE(AskingPage::For(main_rfh(), base::DoNothing()));
}

TEST_F(AskingPageBindingTest, IsAWebPageInATab) {
  Load("about:blank");
  EXPECT_FALSE(AskingPage::For(main_rfh(), base::DoNothing()));
  EXPECT_FALSE(AskingPage::For(nullptr, base::DoNothing()));
  auto without_a_tab = CreateTestWebContents();
  EXPECT_FALSE(AskingPage::For(without_a_tab->GetPrimaryMainFrame(),
                               base::DoNothing()));
}

}  // namespace
}  // namespace shaar::permissions
