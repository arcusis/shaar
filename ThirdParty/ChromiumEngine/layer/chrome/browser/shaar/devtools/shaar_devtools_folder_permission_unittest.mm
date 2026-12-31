// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/devtools/shaar_devtools_folder_permission.h"

#include <optional>

#include "base/functional/bind.h"
#include "content/public/test/browser_task_environment.h"
#include "testing/gtest/include/gtest/gtest.h"

namespace shaar::devtools {
namespace {

TEST(ShaarDevToolsFolderPermissionTest, AllowsVisibleWindowWithoutSheet) {
  EXPECT_TRUE(CanPromptForDirectoryPermission({
      .has_window = true,
      .window_visible = true,
      .window_miniaturized = false,
      .has_attached_sheet = false,
  }));
}

TEST(ShaarDevToolsFolderPermissionTest, RefusesHiddenMinimizedOrBusyHost) {
  EXPECT_FALSE(CanPromptForDirectoryPermission({}));
  EXPECT_FALSE(CanPromptForDirectoryPermission({
      .has_window = true,
      .window_visible = false,
  }));
  EXPECT_FALSE(CanPromptForDirectoryPermission({
      .has_window = true,
      .window_visible = true,
      .window_miniaturized = true,
  }));
  EXPECT_FALSE(CanPromptForDirectoryPermission({
      .has_window = true,
      .window_visible = true,
      .has_attached_sheet = true,
  }));
}

TEST(ShaarDevToolsFolderPermissionTest, NullWebContentsDeniesImmediately) {
  content::BrowserTaskEnvironment task_environment;
  std::optional<bool> allowed;
  ConfirmDirectoryPermission(
      nullptr, u"Let DevTools edit files?",
      u"DevTools will be able to edit files in project", u"Allow", u"Deny",
      base::BindOnce([](std::optional<bool>* out, bool value) { *out = value; },
                     &allowed));
  ASSERT_TRUE(allowed.has_value());
  EXPECT_FALSE(*allowed);
}

}  // namespace
}  // namespace shaar::devtools
