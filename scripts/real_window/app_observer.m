// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Loaded into the app for a diagnosis only, with DYLD_INSERT_LIBRARIES. Writes one JSON line for
// each mouse event and each change of the active app or the key window to SHAAR_OBSERVER_LOG.
// With SHAAR_HOLD_PAIRED_DEVICES it also leaves out the one IOBluetooth call that asks for
// permission, as an engine does that does not ask before a person needs Bluetooth.

#import <AppKit/AppKit.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <dlfcn.h>
#import <objc/runtime.h>

static FILE *observerLog;

static void note(NSString *event, NSDictionary *details) {
  NSMutableDictionary *line = [details mutableCopy];
  line[@"event"] = event;
  line[@"time"] = @(NSDate.date.timeIntervalSince1970);
  NSData *data = [NSJSONSerialization dataWithJSONObject:line options:NSJSONWritingSortedKeys error:nil];
  @synchronized(NSProcessInfo.processInfo) {
    fwrite(data.bytes, 1, data.length, observerLog);
    fputc('\n', observerLog);
    fflush(observerLog);
  }
}

static NSDictionary *describe(NSWindow *window) {
  return @{
    @"window" : @(window.windowNumber),
    @"title" : window.title ?: @"",
    @"key" : @(window.isKeyWindow),
    @"ignoresMouse" : @(window.ignoresMouseEvents),
    @"alpha" : @(window.alphaValue),
    @"level" : @(window.level),
    @"active" : @(NSApp.isActive),
  };
}

static NSString *hitView(NSEvent *event) {
  NSView *frame = event.window.contentView.superview;
  NSView *hit = [frame hitTest:[frame.superview convertPoint:event.locationInWindow fromView:nil]];
  return hit ? NSStringFromClass(hit.class) : @"none";
}

static void observeInput(void) {
  NSEventMask mouse = NSEventMaskLeftMouseDown | NSEventMaskLeftMouseUp | NSEventMaskLeftMouseDragged;
  [NSEvent addLocalMonitorForEventsMatchingMask:mouse
                                       handler:^NSEvent *(NSEvent *event) {
                                         NSMutableDictionary *details = [describe(event.window) mutableCopy];
                                         details[@"type"] = @(event.type);
                                         details[@"x"] = @(event.locationInWindow.x);
                                         details[@"y"] = @(event.locationInWindow.y);
                                         details[@"view"] = hitView(event);
                                         note(@"mouse", details);
                                         return event;
                                       }];
  for (NSNotificationName name in @[
         NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification,
         NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification, NSWindowWillCloseNotification
       ]) {
    [NSNotificationCenter.defaultCenter
        addObserverForName:name
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification *notification) {
                  BOOL window = [notification.object isKindOfClass:NSWindow.class];
                  note(name, window ? describe(notification.object) : @{});
                }];
  }
}

static void holdPairedDevices(void) {
  dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_NOW);
  Method method = class_getClassMethod(NSClassFromString(@"IOBluetoothDevice"), @selector(pairedDevices));
  id (*original)(id, SEL) = (id (*)(id, SEL))method_getImplementation(method);
  method_setImplementation(method, imp_implementationWithBlock(^id(id owner) {
    BOOL undecided = CBCentralManager.authorization == CBManagerAuthorizationNotDetermined;
    note(@"pairedDevices", @{@"held" : @(undecided), @"mainThread" : @(NSThread.isMainThread)});
    return undecided ? nil : original(owner, @selector(pairedDevices));
  }));
}

__attribute__((constructor)) static void start(void) {
  const char *path = getenv("SHAAR_OBSERVER_LOG");
  // Helper processes inherit the environment; only the app itself is observed.
  if (!path || ![NSBundle.mainBundle.bundlePath.pathExtension isEqual:@"app"] ||
      ![NSProcessInfo.processInfo.processName isEqual:@"ArcusisBrowser"]) {
    return;
  }
  observerLog = fopen(path, "a");
  if (!observerLog) return;
  note(@"loaded", @{@"pid" : @(getpid())});
  if (getenv("SHAAR_HOLD_PAIRED_DEVICES")) holdPairedDevices();
  dispatch_async(dispatch_get_main_queue(), ^{
    observeInput();
  });
}
