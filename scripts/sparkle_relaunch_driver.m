// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Probe-only Sparkle user driver for scripts/probe-sparkle-relaunch.py. The runner compiles it
// into a disposable dylib and loads it with DYLD_INSERT_LIBRARIES into an ad-hoc fixture copy
// of Shaar.app; it never ships. It stands in for SPUStandardUserDriver so the update alert's
// "Install Update" and "Install and Relaunch" choices are made without UI, then logs what
// Sparkle and the app do afterwards. Everything else, including the app's SPUUpdaterDelegate
// and its quit path, is the unmodified production code.

#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

static const NSInteger kChoiceInstall = 1;  // SPUUserUpdateChoiceInstall
static FILE *gLog;
static id gUpdater;
static BOOL gStandardInterface;
static NSMutableSet<NSString *> *gPressed;

static void ProbeLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void ProbeLog(NSString *format, ...) {
  if (!gLog) return;
  va_list arguments;
  va_start(arguments, format);
  NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
  va_end(arguments);
  struct timeval now;
  gettimeofday(&now, NULL);
  fprintf(gLog, "%ld.%03d pid=%d %s\n", (long)now.tv_sec, (int)(now.tv_usec / 1000), getpid(),
          message.UTF8String);
  fflush(gLog);
}

static void LogErrorChain(NSString *label, NSError *error) {
  NSError *cursor = error;
  for (NSUInteger depth = 0; cursor != nil && depth < 8; depth++) {
    ProbeLog(@"%@ error %ld (%@): %@", label, (long)cursor.code, cursor.domain,
             cursor.localizedDescription);
    cursor = cursor.userInfo[NSUnderlyingErrorKey];
  }
}

@interface ShaarRelaunchProbeDriver : NSObject
@end

@implementation ShaarRelaunchProbeDriver

- (void)showUpdatePermissionRequest:(id)request reply:(void (^)(id))reply {
  ProbeLog(@"driver permission-request");
  Class response = NSClassFromString(@"SUUpdatePermissionResponse");
  SEL initializer = NSSelectorFromString(@"initWithAutomaticUpdateChecks:sendSystemProfile:");
  id (*make)(id, SEL, BOOL, BOOL) = (id (*)(id, SEL, BOOL, BOOL))objc_msgSend;
  reply(make([response alloc], initializer, NO, NO));
}

- (void)showUserInitiatedUpdateCheckWithCancellation:(void (^)(void))cancellation {
  ProbeLog(@"driver checking");
}

- (void)showUpdateFoundWithAppcastItem:(id)item state:(id)state reply:(void (^)(NSInteger))reply {
  ProbeLog(@"driver update-found version=%@ choice=install", [item valueForKey:@"versionString"]);
  reply(kChoiceInstall);
}

- (void)showUpdateReleaseNotesWithDownloadData:(id)downloadData {
}

- (void)showUpdateReleaseNotesFailedToDownloadWithError:(NSError *)error {
}

- (void)showUpdateNotFoundWithError:(NSError *)error acknowledgement:(void (^)(void))acknowledgement {
  LogErrorChain(@"driver update-not-found", error);
  acknowledgement();
}

- (void)showUpdaterError:(NSError *)error acknowledgement:(void (^)(void))acknowledgement {
  LogErrorChain(@"driver updater-error", error);
  acknowledgement();
}

- (void)showDownloadInitiatedWithCancellation:(void (^)(void))cancellation {
  ProbeLog(@"driver download-started");
}

- (void)showDownloadDidReceiveExpectedContentLength:(uint64_t)expectedContentLength {
}

- (void)showDownloadDidReceiveDataOfLength:(uint64_t)length {
}

- (void)showDownloadDidStartExtractingUpdate {
  ProbeLog(@"driver extracting");
}

- (void)showExtractionReceivedProgress:(double)progress {
}

- (void)showReadyToInstallAndRelaunch:(void (^)(NSInteger))reply {
  ProbeLog(@"driver install-and-relaunch");
  reply(kChoiceInstall);
}

- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)applicationTerminated
                      retryTerminatingApplication:(void (^)(void))retryTerminatingApplication {
  // The alert's single click is the whole request; the driver never retries the quit.
  ProbeLog(@"driver installing applicationTerminated=%d", applicationTerminated);
}

- (void)showUpdateInstalledAndRelaunched:(BOOL)relaunched
                         acknowledgement:(void (^)(void))acknowledgement {
  ProbeLog(@"driver installed relaunched=%d", relaunched);
  acknowledgement();
}

- (void)showUpdateInFocus {
}

- (void)dismissUpdateInstallation {
  ProbeLog(@"driver dismissed");
}

@end

static void CheckWhenReady(int attempt) {
  BOOL (*canCheck)(id, SEL) = (BOOL (*)(id, SEL))objc_msgSend;
  if (gUpdater && canCheck(gUpdater, NSSelectorFromString(@"canCheckForUpdates"))) {
    ProbeLog(@"driver check-for-updates");
    ((void (*)(id, SEL))objc_msgSend)(gUpdater, NSSelectorFromString(@"checkForUpdates"));
    return;
  }
  if (attempt >= 120) {
    ProbeLog(@"driver updater-never-ready");
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   CheckWhenReady(attempt + 1);
                 });
}

static void InstallTerminateLog(void);
static void InstallRuntimeLog(void);
static void ObserveLifecycle(void);

// Gives the selected page sticky user activation, as a click in it would, so its
// beforeunload handler may ask to stay when the app quits.
static void ActivateSelectedPage(int attempt) {
  for (NSWindow *window in NSApp.windows) {
    NSRect bounds = window.contentView.bounds;
    NSPoint point = NSMakePoint(NSMaxX(bounds) - 200, NSMidY(bounds));
    NSView *view = [window.contentView hitTest:point];
    if (![NSStringFromClass(view.class) containsString:@"RenderWidgetHostView"]) continue;
    NSPoint location = [window.contentView convertPoint:point toView:nil];
    const NSEventType types[] = {NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp};
    for (size_t index = 0; index < 2; index++) {
      NSEvent *event = [NSEvent mouseEventWithType:types[index] location:location modifierFlags:0
                                         timestamp:NSProcessInfo.processInfo.systemUptime
                                      windowNumber:window.windowNumber context:nil eventNumber:0
                                        clickCount:1 pressure:1];
      [window sendEvent:event];
    }
    ProbeLog(@"driver activate-page view=%@", NSStringFromClass(view.class));
    return;
  }
  if (attempt >= 60) {
    ProbeLog(@"driver activate-page no-web-view");
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   ActivateSelectedPage(attempt + 1);
                 });
}

static NSButton *FindButton(NSView *view, NSString *title) {
  if ([view isKindOfClass:NSButton.class] && [((NSButton *)view).title isEqualToString:title]) {
    return (NSButton *)view;
  }
  for (NSView *child in view.subviews) {
    NSButton *found = FindButton(child, title);
    if (found) return found;
  }
  return nil;
}

// The standard interface: press the alert's buttons in process, as the user's click does.
static void PressStandardButtons(void) {
  for (NSString *title in @[ @"Install Update", @"Install and Relaunch" ]) {
    if ([gPressed containsObject:title]) continue;
    for (NSWindow *window in NSApp.windows) {
      NSButton *button = window.isVisible ? FindButton(window.contentView, title) : nil;
      if (!button || !button.isEnabled) continue;
      [gPressed addObject:title];
      ProbeLog(@"driver press \"%@\" in %@", title, NSStringFromClass(window.class));
      if ([title isEqualToString:@"Install and Relaunch"]) ProbeLog(@"driver install-and-relaunch");
      [button performClick:nil];
      break;
    }
  }
  if (gPressed.count < 2) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                     PressStandardButtons();
                   });
  }
}

static void HideApplication(void) {
  // Keep the fixture's windows off screen, as the verification harness does.
  [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
  [NSApp hide:nil];
}

static void InstallUpdaterHook(void) {
  Class updater = objc_getClass("SPUUpdater");
  SEL selector = NSSelectorFromString(@"initWithHostBundle:applicationBundle:userDriver:delegate:");
  Method method = updater ? class_getInstanceMethod(updater, selector) : NULL;
  if (!method) {
    ProbeLog(@"driver hook-missing");
    return;
  }
  typedef id (*Initializer)(id, SEL, id, id, id, id);
  Initializer original = (Initializer)method_getImplementation(method);
  Protocol *protocol = objc_getProtocol("SPUUserDriver");
  if (protocol) class_addProtocol(ShaarRelaunchProbeDriver.class, protocol);
  id (^replacement)(id, id, id, id, id) = ^id(id instance, id host, id application, id driver,
                                              id delegate) {
    id chosen = driver;
    if (gStandardInterface) {
      ProbeLog(@"driver kept %@", NSStringFromClass([driver class]));
      gPressed = [NSMutableSet set];
      PressStandardButtons();
    } else {
      ProbeLog(@"driver replaced %@", NSStringFromClass([driver class]));
      chosen = [ShaarRelaunchProbeDriver new];
      HideApplication();
    }
    if (getenv("SHAAR_RELAUNCH_PROBE_ACTIVATE")) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                     dispatch_get_main_queue(), ^{
                       ActivateSelectedPage(0);
                     });
    }
    id created = original(instance, selector, host, application, chosen, delegate);
    gUpdater = created;
    InstallTerminateLog();
    InstallRuntimeLog();
    ObserveLifecycle();
    // Leave the restored window time to settle, like a user reading the alert.
    double delay = getenv("SHAAR_RELAUNCH_PROBE_ACTIVATE") ? 10 : 4;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                     CheckWhenReady(0);
                   });
    return created;
  };
  method_setImplementation(method, imp_implementationWithBlock(replacement));
  ProbeLog(@"driver hook-installed");
}

static void InstallTerminateLog(void) {
  Class application = NSApp ? [NSApp class] : Nil;
  Method method = application ? class_getInstanceMethod(application, @selector(terminate:)) : NULL;
  if (!method) return;
  typedef void (*Terminate)(id, SEL, id);
  Terminate original = (Terminate)method_getImplementation(method);
  void (^replacement)(id, id) = ^(id instance, id sender) {
    ProbeLog(@"app terminate: sender=%@", sender ? NSStringFromClass([sender class]) : @"nil");
    original(instance, @selector(terminate:), sender);
    ProbeLog(@"app terminate: returned");
  };
  method_setImplementation(method, imp_implementationWithBlock(replacement));
}

// Logs the app's own quit request and the engine's lifecycle and prompt events, unchanged.
static void InstallRuntimeLog(void) {
  Class runtime = objc_getClass("ARCShaarRuntime");
  Method quit = runtime ? class_getInstanceMethod(runtime, @selector(quit)) : NULL;
  if (quit) {
    void (*original)(id, SEL) = (void (*)(id, SEL))method_getImplementation(quit);
    method_setImplementation(quit, imp_implementationWithBlock(^(id instance) {
      ProbeLog(@"app runtime-quit");
      original(instance, @selector(quit));
    }));
  }
  SEL engineSelector = NSSelectorFromString(@"handleEngineEvent:payload:");
  Method engine = runtime ? class_getInstanceMethod(runtime, engineSelector) : NULL;
  if (engine) {
    void (*original)(id, SEL, id, id) = (void (*)(id, SEL, id, id))method_getImplementation(engine);
    method_setImplementation(engine, imp_implementationWithBlock(^(id instance, id kind, id payload) {
      ProbeLog(@"engine %@", kind);
      original(instance, engineSelector, kind, payload);
    }));
  }
  SEL promptSelector = NSSelectorFromString(@"handlePromptEvent:kind:");
  Method prompt = runtime ? class_getInstanceMethod(runtime, promptSelector) : NULL;
  if (prompt) {
    void (*original)(id, SEL, const void *, id) =
        (void (*)(id, SEL, const void *, id))method_getImplementation(prompt);
    method_setImplementation(prompt, imp_implementationWithBlock(^(id instance, const void *event,
                                                                   id kind) {
      ProbeLog(@"engine prompt %@", kind);
      original(instance, promptSelector, event, kind);
    }));
  }
}

static void ObserveLifecycle(void) {
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center addObserverForName:@"SUUpdaterWillRestartNotificationName" object:nil queue:nil
                  usingBlock:^(NSNotification *note) {
                    ProbeLog(@"sparkle will-relaunch");
                  }];
  [center addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil
                  usingBlock:^(NSNotification *note) {
                    ProbeLog(@"app will-terminate");
                  }];
}

static void LogExit(void) {
  ProbeLog(@"process exit");
}

__attribute__((constructor)) static void ShaarRelaunchProbeLoad(void) {
  // Chromium helpers inherit the environment; only the browser process takes the driver.
  unsetenv("DYLD_INSERT_LIBRARIES");
  const char *path = getenv("SHAAR_RELAUNCH_PROBE_LOG");
  if (!path) return;
  gLog = fopen(path, "a");
  unsetenv("SHAAR_RELAUNCH_PROBE_LOG");
  const char *interface = getenv("SHAAR_RELAUNCH_PROBE_INTERFACE");
  gStandardInterface = interface && strcmp(interface, "standard") == 0;
  ProbeLog(@"driver loaded");
  atexit(LogExit);
  if (objc_getClass("SPUUpdater")) {
    InstallUpdaterHook();
  } else {
    dispatch_async(dispatch_get_main_queue(), ^{
      InstallUpdaterHook();
    });
  }
}
