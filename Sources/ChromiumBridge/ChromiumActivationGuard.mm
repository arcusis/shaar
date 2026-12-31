// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <atomic>
#include <cmath>

#import "ChromiumBridge.h"

// Chromium lets a page call window.focus() for five seconds after a click.
static constexpr NSTimeInterval kClickCounts = 5;
static constexpr NSTimeInterval kAgentInputCounts = 6;

using ActivationIndependenceIMP = bool (*)(id, SEL);
using NotificationResponseIMP = void (*)(id, SEL, id, id, id);

static BOOL ShaarOrNotificationIsInFront(void) {
  if (NSApp.isActive) return YES;
  NSString *front = NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier;
  return [front isEqualToString:@"com.apple.notificationcenterui"];
}

@implementation ARCActivationGuard {
  NSTimeInterval (^_clock)(void);
  BOOL (^_isInFront)(void);
  std::atomic<NSTimeInterval> _leftAt;
  // macOS may report this on a queue of its own.
  std::atomic<NSTimeInterval> _notificationUsedAt;
  std::atomic<NSTimeInterval> _agentInputAt;
  std::atomic<bool> _hasActiveAgentTabs;
}

- (instancetype)init {
  return [self initWithClock:^{ return NSProcessInfo.processInfo.systemUptime; }
                   isInFront:^{ return ShaarOrNotificationIsInFront(); }];
}

- (instancetype)initWithClock:(NSTimeInterval (^)(void))clock isInFront:(BOOL (^)(void))isInFront {
  if ((self = [super init])) {
    _clock = [clock copy];
    _isInFront = [isInFront copy];
    _leftAt = -INFINITY;
    _notificationUsedAt = -INFINITY;
    _agentInputAt = -INFINITY;
    _hasActiveAgentTabs = false;
  }
  return self;
}

- (void)watchApplicationWithCenter:(NSNotificationCenter *)center {
  [center addObserver:self selector:@selector(applicationResigned:)
                 name:NSApplicationDidResignActiveNotification object:nil];
}

- (void)applicationResigned:(NSNotification *)notification {
  _leftAt = _clock();
}

- (void)notificationUsed {
  _notificationUsedAt = _clock();
}

- (void)recordAgentInput {
  _agentInputAt = _clock();
}

- (void)clearAgentInput {
  _agentInputAt = -INFINITY;
}

- (void)setHasActiveAgentTabs:(BOOL)hasActiveAgentTabs {
  _hasActiveAgentTabs = hasActiveAgentTabs;
}

- (BOOL)hasRecentNotificationClick {
  return (_clock() - _notificationUsedAt) < kClickCounts;
}

- (BOOL)keepsShaarBehind {
  const NSTimeInterval now = _clock();
  if (now - _notificationUsedAt < kClickCounts) return NO;
  if (_hasActiveAgentTabs.load()) return !_isInFront();
  if (now - _agentInputAt < kAgentInputCounts) return !_isInFront();
  if (now - _leftAt >= kClickCounts) return NO;
  return !_isInFront();
}

- (void)guardWindowClass:(Class)windowClass {
  const SEL selector = NSSelectorFromString(@"activationIndependence");
  Method method = class_getInstanceMethod(windowClass, selector);
  if (!method) return;
  auto original = reinterpret_cast<ActivationIndependenceIMP>(method_getImplementation(method));
  IMP replacement = imp_implementationWithBlock(^bool(id window) {
    return self.keepsShaarBehind || original(window, selector);
  });
  // Adds the method to this class. The class that it comes from, and its other windows, stay as they are.
  class_replaceMethod(windowClass, selector, replacement, method_getTypeEncoding(method));
}

- (void)watchNotificationDelegateClass:(Class)delegateClass {
  const SEL selector = NSSelectorFromString(
      @"userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:");
  Method method = class_getInstanceMethod(delegateClass, selector);
  if (!method) return;
  auto original = reinterpret_cast<NotificationResponseIMP>(method_getImplementation(method));
  IMP replacement = imp_implementationWithBlock(^(id delegate, id center, id response, id completion) {
    [self notificationUsed];
    original(delegate, selector, center, response, completion);
  });
  class_replaceMethod(delegateClass, selector, replacement, method_getTypeEncoding(method));
}

@end
