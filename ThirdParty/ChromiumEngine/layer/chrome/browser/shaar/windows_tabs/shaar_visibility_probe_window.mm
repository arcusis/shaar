// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "chrome/browser/shaar/windows_tabs/shaar_visibility_probe_window.h"

#include "chrome/browser/shaar/windows_tabs/shaar_page_visibility.h"

static NSArray<NSWindow*>* g_ordered_windows = nil;

@interface ShaarOrderedWindowsProbe : NSObject
@end

@implementation ShaarOrderedWindowsProbe
- (NSArray<NSWindow*>*)orderedWindows { return g_ordered_windows; }
@end

@implementation ShaarVisibilityProbeWindow

+ (instancetype)probeWindow {
  ShaarVisibilityProbeWindow* window =
      [[self alloc] initWithContentRect:NSMakeRect(0, 0, 800, 600)
                              styleMask:NSWindowStyleMaskBorderless
                                backing:NSBackingStoreBuffered
                                  defer:YES];
  window.releasedWhenClosed = NO;
  return window;
}

- (BOOL)isVisible { return self.probeVisible; }
- (BOOL)inLiveResize { return self.probeLiveResize; }
- (BOOL)isMiniaturized { return self.probeMiniaturized; }
- (NSWindowOcclusionState)occlusionState { return self.probeOcclusion; }
- (BOOL)isKeyWindow { return self.probeKey; }
- (BOOL)isOnActiveSpace { return !self.probeOnOtherSpace; }

- (void)probeSetVisible:(BOOL)visible reported:(BOOL)reported {
  self.probeVisible = visible;
  self.probeOcclusion = reported ? NSWindowOcclusionStateVisible : 0;
}

- (void)probeOrderInReportedVisible:(BOOL)visible {
  [self probeSetVisible:YES reported:visible];
  [self probePost:shaar::windows_tabs::kPageHostWindowOrderedNotification];
}

- (void)probeOrderOut {
  [self probeSetVisible:NO reported:NO];
  [self probePost:shaar::windows_tabs::kPageHostWindowOrderedNotification];
}

- (void)probeMinimize {
  self.probeMiniaturized = YES;
  [self probeSetVisible:NO reported:NO];
  [self probePost:NSWindowDidMiniaturizeNotification];
}

- (void)probeRestoreReportedVisible:(BOOL)visible {
  self.probeMiniaturized = NO;
  [self probeSetVisible:YES reported:visible];
  [self probePost:NSWindowDidDeminiaturizeNotification];
}

- (void)probeReportVisible:(BOOL)visible {
  [self probeSetVisible:self.probeVisible reported:visible];
  [self probePost:NSWindowDidChangeOcclusionStateNotification];
}

- (void)probePost:(NSNotificationName)name {
  [NSNotificationCenter.defaultCenter postNotificationName:name object:self];
}

@end

namespace shaar::windows_tabs {

ScopedOrderedWindows::ScopedOrderedWindows(NSArray<NSWindow*>* windows)
    : swizzler_(NSApplication.class,
                ShaarOrderedWindowsProbe.class,
                @selector(orderedWindows)) {
  Set(windows);
}

ScopedOrderedWindows::~ScopedOrderedWindows() {
  Set(nil);
}

void ScopedOrderedWindows::Set(NSArray<NSWindow*>* windows) {
  g_ordered_windows = windows;
}

}  // namespace shaar::windows_tabs
