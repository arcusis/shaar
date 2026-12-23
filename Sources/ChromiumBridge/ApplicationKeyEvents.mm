// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import <AppKit/AppKit.h>
#import <objc/runtime.h>

#import "ChromiumBridge.h"

using SendEventIMP = void (*)(id, SEL, NSEvent *);

void ARCHandleKeysBeforeAppKit(Class applicationClass, BOOL (^handler)(NSEvent *)) {
  const SEL selector = @selector(sendEvent:);
  Method method = class_getInstanceMethod(applicationClass, selector);
  if (!method) return;
  auto original = reinterpret_cast<SendEventIMP>(method_getImplementation(method));
  IMP replacement = imp_implementationWithBlock(^(id application, NSEvent *event) {
    if (event.type == NSEventTypeKeyDown && handler(event)) return;
    original(application, selector, event);
  });
  // Adds the method to this class. The class that it comes from stays as it is.
  class_replaceMethod(applicationClass, selector, replacement, method_getTypeEncoding(method));
}
