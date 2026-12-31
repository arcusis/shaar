// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/devtools/shaar_devtools_folder_permission.h"

#import <AppKit/AppKit.h>

#include <optional>

#include "base/functional/bind.h"
#include "content/public/test/browser_task_environment.h"
#include "testing/gtest/include/gtest/gtest.h"

@interface ShaarFolderPermissionTestWindow : NSWindow
@property(nonatomic) BOOL testVisible;
@property(nonatomic) BOOL testMiniaturized;
@property(nonatomic, strong) NSWindow* testAttachedSheet;
@end

@implementation ShaarFolderPermissionTestWindow
- (BOOL)isVisible {
  return self.testVisible;
}
- (BOOL)isMiniaturized {
  return self.testMiniaturized;
}
- (NSWindow*)attachedSheet {
  return self.testAttachedSheet;
}
@end

namespace shaar::devtools {
namespace {

TEST(ShaarDevToolsFolderPermissionTest, AllowsVisibleWindowEvenWithClosingSheet) {
  ShaarFolderPermissionTestWindow* host = [[ShaarFolderPermissionTestWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, 400, 300)
                styleMask:NSWindowStyleMaskTitled
                  backing:NSBackingStoreBuffered
                    defer:YES];
  NSWindow* chooser_sheet = [[NSWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, 300, 200)
                styleMask:NSWindowStyleMaskTitled
                  backing:NSBackingStoreBuffered
                    defer:YES];
  host.testVisible = YES;
  host.testMiniaturized = NO;
  host.testAttachedSheet = chooser_sheet;
  ASSERT_NE(host.attachedSheet, nil);

  EXPECT_TRUE(CanPromptForDirectoryPermission({
      .has_window = host != nil,
      .window_visible = static_cast<bool>(host.visible),
      .window_miniaturized = static_cast<bool>(host.miniaturized),
  }));
}

TEST(ShaarDevToolsFolderPermissionTest, RefusesHiddenOrMinimizedHost) {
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
