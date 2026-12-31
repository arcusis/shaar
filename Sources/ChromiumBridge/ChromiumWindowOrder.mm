// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "include/ChromiumBridge.h"
#import <objc/message.h>
#import <objc/runtime.h>

// ShaarPageHostWindow in shaar_page_view_host.mm calls postOrdered immediately
// after super's orderWindow:relativeTo:. Its visibility observer can wait for
// renderer IPC before AppKit commits the order. Only coalesce that notification
// during a closing host's orderOut. All AppKit notifications still run normally.
namespace {
using PostOrdered = void (*)(NSWindow *, SEL);
using SetDeferVisibility = void (*)(NSWindow *, SEL, BOOL);
static char closingHostKey;

PostOrdered InstallOrderDeferral(Class host, SEL selector) {
  static PostOrdered original = nullptr;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    Method method = class_getInstanceMethod(host, selector);
    if (!method || method == class_getInstanceMethod(class_getSuperclass(host), selector) ||
        method_getNumberOfArguments(method) != 2)
      return;
    const char *types = method_getTypeEncoding(method);
    if (!types || types[0] != 'v') return;
    original = reinterpret_cast<PostOrdered>(method_getImplementation(method));
    IMP replacement = imp_implementationWithBlock(^(NSWindow *window) {
      if (objc_getAssociatedObject(window, &closingHostKey)) {
        objc_setAssociatedObject(window, &closingHostKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
      }
      original(window, selector);
    });
    method_setImplementation(method, replacement);
  });
  return original;
}

BOOL SetVisibilityDeferral(NSWindow *window, BOOL defer) {
  SEL selector = NSSelectorFromString(@"setShaarDeferVisibilityUpdates:");
  if (![window respondsToSelector:selector]) return NO;
  reinterpret_cast<SetDeferVisibility>(objc_msgSend)(window, selector, defer);
  return YES;
}
}  // namespace

void ARCPrepareClosingWindowOrderDeferral(NSWindow *window) {
  Class host = NSClassFromString(@"ShaarPageHostWindow");
  if (!host || ![window isKindOfClass:host]) return;
  InstallOrderDeferral(host, NSSelectorFromString(@"postOrdered"));
}

void (^ARCOrderOutClosingWindow(NSWindow *window))(void) {
  Class host = NSClassFromString(@"ShaarPageHostWindow");
  SEL selector = NSSelectorFromString(@"postOrdered");
  PostOrdered post = host && [window isKindOfClass:host]
                         ? InstallOrderDeferral(host, selector)
                         : nullptr;
  if (!post || objc_getAssociatedObject(window, &closingHostKey)) {
    [window orderOut:nil];
    return nil;
  }
  objc_setAssociatedObject(window, &closingHostKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  BOOL deferredVisibility = SetVisibilityDeferral(window, YES);
  BOOL pending = NO;
  @try {
    [window orderOut:nil];
    pending = [objc_getAssociatedObject(window, &closingHostKey) boolValue];
  } @finally {
    if (deferredVisibility) SetVisibilityDeferral(window, NO);
    objc_setAssociatedObject(window, &closingHostKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  if (!pending && !deferredVisibility) return nil;
  __weak NSWindow *weakWindow = window;
  return ^{
    NSWindow *current = weakWindow;
    if (current && !current.isVisible) post(current, selector);
  };
}
