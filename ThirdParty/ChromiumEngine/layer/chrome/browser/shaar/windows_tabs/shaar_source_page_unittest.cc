// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#include "content/public/browser/web_contents.h"
#include "content/public/test/test_renderer_host.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "url/gurl.h"

namespace shaar::windows_tabs {
namespace {

using SourcePageTest = content::RenderViewHostTestHarness;

TEST_F(SourcePageTest, NamesTheWebsiteOfItsSource) {
  NavigateAndCommit(GURL("view-source:https://site.test/page?a=1"));
  EXPECT_EQ(WebsiteOfSourcePage(*web_contents()),
            GURL("https://site.test/page?a=1"));
}

TEST_F(SourcePageTest, AnOrdinaryPageIsNoSource) {
  EXPECT_TRUE(WebsiteOfSourcePage(*web_contents()).is_empty());
  NavigateAndCommit(GURL("https://site.test/page"));
  EXPECT_TRUE(WebsiteOfSourcePage(*web_contents()).is_empty());
}

TEST_F(SourcePageTest, TheSourceOfALocalFileIsNotShown) {
  NavigateAndCommit(GURL("view-source:file:///tmp/document.html"));
  EXPECT_TRUE(WebsiteOfSourcePage(*web_contents()).is_empty());
}

// Extensions open tabs without the menu command.
TEST(SourcePageDecisionTest, OnlyThePageMenuOpensASource) {
  const GURL source("view-source:https://site.test/");
  for (const auto kind : {SHAAR_WINDOW_REGULAR, SHAAR_WINDOW_PRIVATE}) {
    EXPECT_EQ(DecideEngineCreatedTabAction(kind, source,
                                           GURL("https://site.test/"), true,
                                           true, true),
              TabAdoptionAction::kCloseImmediately);
  }
}

}  // namespace
}  // namespace shaar::windows_tabs
