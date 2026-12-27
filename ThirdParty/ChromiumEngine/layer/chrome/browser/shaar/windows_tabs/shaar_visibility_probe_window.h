// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_VISIBILITY_PROBE_WINDOW_H_
#define CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_VISIBILITY_PROBE_WINDOW_H_

#import <AppKit/AppKit.h>

#include "base/apple/scoped_objc_class_swizzler.h"

// A window for tests that never appears on screen. It answers with the state
// that the test sets.
@interface ShaarVisibilityProbeWindow : NSWindow
@property(nonatomic) BOOL probeVisible;
@property(nonatomic) BOOL probeLiveResize;
@property(nonatomic) BOOL probeMiniaturized;
@property(nonatomic) NSWindowOcclusionState probeOcclusion;
@property(nonatomic) BOOL probeKey;
@property(nonatomic) BOOL probeOnOtherSpace;

+ (instancetype)probeWindow;
// Changes the answers and tells observers, as AppKit does.
- (void)probeOrderInReportedVisible:(BOOL)visible;
- (void)probeOrderOut;
- (void)probeMinimize;
- (void)probeRestoreReportedVisible:(BOOL)visible;
- (void)probeReportVisible:(BOOL)visible;
- (void)probePost:(NSNotificationName)name;
@end

namespace shaar::windows_tabs {

// Makes the app list `windows`, front to back.
class ScopedOrderedWindows {
 public:
  explicit ScopedOrderedWindows(NSArray<NSWindow*>* windows);
  ~ScopedOrderedWindows();

  void Set(NSArray<NSWindow*>* windows);

 private:
  base::apple::ScopedObjCClassSwizzler swizzler_;
};

}  // namespace shaar::windows_tabs

#endif  // CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_VISIBILITY_PROBE_WINDOW_H_
