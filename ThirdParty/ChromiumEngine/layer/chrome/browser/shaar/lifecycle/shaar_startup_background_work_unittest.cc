// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include <string>
#include <vector>

#include "base/command_line.h"
#include "base/test/scoped_command_line.h"
#include "base/test/task_environment.h"
#include "base/time/time.h"
#include "chrome/browser/after_startup_task_utils.h"
#include "chrome/browser/shaar/lifecycle/shaar_lifecycle.h"
#include "components/performance_manager/graph/page_node_impl.h"
#include "components/performance_manager/test_support/graph_test_harness.h"
#include "testing/gtest/include/gtest/gtest.h"

namespace {

using performance_manager::PageNode;
using performance_manager::PageNodeImpl;

// Chromium holds back updates of extensions and other background work until the
// first page has loaded. Shaar starts it without a window and opens the window
// itself, which Chromium must not take for a start that shows no page at all.
class ShaarStartupBackgroundWorkTest
    : public performance_manager::GraphTestHarness {
 public:
  ShaarStartupBackgroundWorkTest()
      : GraphTestHarness(base::test::TaskEnvironment::TimeSource::MOCK_TIME) {}

  void SetUp() override {
    GraphTestHarness::SetUp();
    AfterStartupTaskUtils::UnsafeResetForTesting();
    const std::vector<std::string> arguments =
        shaar::lifecycle::ChromeMainArguments("/test/Shaar", "/tmp/data", "en",
                                              /*testing=*/false);
    command_line_.GetProcessCommandLine()->InitFromArgv(arguments);
  }

  void TearDown() override {
    AfterStartupTaskUtils::UnsafeResetForTesting();
    GraphTestHarness::TearDown();
  }

 protected:
  bool BackgroundWorkMayRun() {
    task_env().FastForwardBy(base::Milliseconds(1));
    return AfterStartupTaskUtils::IsBrowserStartupComplete();
  }

 private:
  base::test::ScopedCommandLine command_line_;
};

TEST_F(ShaarStartupBackgroundWorkTest, WaitsForTheFirstPage) {
  AfterStartupTaskUtils::BeginMonitoringStartupCompletionForTesting(graph());
  EXPECT_FALSE(BackgroundWorkMayRun());

  auto page = CreateNode<PageNodeImpl>();
  page->SetType(performance_manager::PageType::kTab);
  page->SetIsVisible(true);
  EXPECT_FALSE(BackgroundWorkMayRun());

  page->SetLoadingState(PageNode::LoadingState::kLoadedIdle);
  EXPECT_TRUE(BackgroundWorkMayRun());
}

}  // namespace
