// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Probe-only Sparkle user driver for scripts/probe-sparkle-relaunch.py. The runner compiles it
// into a disposable dylib and loads it with DYLD_INSERT_LIBRARIES into an ad-hoc fixture copy
// of Shaar.app; it never ships. It stands in for SPUStandardUserDriver so the update alert's
// "Install Update" and "Install and Relaunch" choices are made without UI, then logs what
// Sparkle and the app do afterwards. When a page asks before it unloads, it answers Shaar's
// update sheet through the sheet's accessibility buttons, as a click would. Everything else,
// including the app's SPUUpdaterDelegate and its quit path, is the unmodified production code.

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
static NSString *const kInstallAndRelaunch = @"Install and Relaunch";
static NSString *const kNotNow = @"Not Now";
static FILE *gLog;
static id gUpdater;
static BOOL gStandardInterface;
static NSMutableSet<NSString *> *gPressed;
// The answer for Shaar's update sheet: "install", "not-now", or nil when no page asks.
static NSString *gUpdateSheetAnswer;

static void AnswerUpdateSheetSoon(void);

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
  AnswerUpdateSheetSoon();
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

static NSString *AccessibleTitle(id element) {
  NSString *title = [element respondsToSelector:@selector(accessibilityTitle)]
      ? [element accessibilityTitle] : nil;
  if (title.length == 0 && [element respondsToSelector:@selector(accessibilityLabel)]) {
    title = [element accessibilityLabel];
  }
  return title;
}

// A button in the window's accessibility tree, which also covers SwiftUI's buttons; the
// in-process tree needs no Accessibility permission.
static id FindAccessibleButton(id element, NSString *title, NSUInteger depth) {
  if (!element || depth > 40) return nil;
  if ([element respondsToSelector:@selector(accessibilityRole)] &&
      [[element accessibilityRole] isEqualToString:NSAccessibilityButtonRole] &&
      [AccessibleTitle(element) isEqualToString:title]) {
    return element;
  }
  NSArray *children = [element respondsToSelector:@selector(accessibilityChildren)]
      ? [element accessibilityChildren] : nil;
  for (id child in children) {
    id found = FindAccessibleButton(child, title, depth + 1);
    if (found) return found;
  }
  return nil;
}

static void CollectButtonTitles(id element, NSUInteger depth, NSMutableArray<NSString *> *titles) {
  if (!element || depth > 40) return;
  if ([element respondsToSelector:@selector(accessibilityRole)] &&
      [[element accessibilityRole] isEqualToString:NSAccessibilityButtonRole]) {
    [titles addObject:AccessibleTitle(element) ?: @"?"];
  }
  NSArray *children = [element respondsToSelector:@selector(accessibilityChildren)]
      ? [element accessibilityChildren] : nil;
  for (id child in children) CollectButtonTitles(child, depth + 1, titles);
}

static NSArray<NSWindow *> *WindowsAndSheets(void) {
  NSMutableArray<NSWindow *> *windows = [NSMutableArray array];
  for (NSWindow *window in NSApp.windows) {
    if (![windows containsObject:window]) [windows addObject:window];
    NSWindow *sheet = window.attachedSheet;
    if (sheet && ![windows containsObject:sheet]) [windows addObject:sheet];
  }
  return windows;
}

// Shaar's update sheet: a window that offers both Install and Relaunch and Not Now. Sparkle's
// own windows never offer Not Now.
static id UpdateSheetButton(NSString *title, NSWindow **owner) {
  for (NSWindow *window in WindowsAndSheets()) {
    if (!FindAccessibleButton(window, kNotNow, 0)) continue;
    id button = FindAccessibleButton(window, title, 0);
    if (!button) continue;
    if (owner) *owner = window;
    return button;
  }
  return nil;
}

static NSUInteger VisibleSparkleWindows(void) {
  NSUInteger count = 0;
  for (NSWindow *window in NSApp.windows) {
    NSString *name = NSStringFromClass(window.class);
    NSString *controller = window.windowController ? NSStringFromClass(window.windowController.class)
                                                   : @"";
    BOOL sparkle = [name hasPrefix:@"SU"] || [name hasPrefix:@"SPU"] ||
                   [controller hasPrefix:@"SU"] || [controller hasPrefix:@"SPU"];
    if (sparkle && window.isVisible) count++;
  }
  return count;
}

// Shaar's question takes no yes in its first half second, so a press waits until it has passed.
static void PressAfterHalfSecond(id button, NSString *message, void (^then)(void)) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   ProbeLog(@"%@", message);
                   [button accessibilityPerformPress];
                   if (then) then();
                 });
}

// After Not Now the user quits later; the page asks again with its ordinary prompt.
static void LeaveOnPagePrompt(int attempt) {
  for (NSWindow *window in WindowsAndSheets()) {
    id leave = FindAccessibleButton(window, @"Leave", 0);
    if (!leave) continue;
    PressAfterHalfSecond(leave, [NSString stringWithFormat:@"driver page-prompt pressed \"Leave\" in %@",
                                                         NSStringFromClass(window.class)], nil);
    return;
  }
  if (attempt >= 1200) return;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   LeaveOnPagePrompt(attempt + 1);
                 });
}

static void ReportAfterNotNow(void) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   // Runs on the main queue, so it also proves the run loop is not stuck.
                   ProbeLog(@"driver after-not-now alive sparkle-windows=%lu",
                            (unsigned long)VisibleSparkleWindows());
                   LeaveOnPagePrompt(0);
                 });
}

static void AnswerUpdateSheet(int attempt) {
  BOOL install = [gUpdateSheetAnswer isEqualToString:@"install"];
  NSString *title = install ? kInstallAndRelaunch : kNotNow;
  NSWindow *owner = nil;
  id button = UpdateSheetButton(title, &owner);
  if (button) {
    PressAfterHalfSecond(button, [NSString stringWithFormat:@"driver update-sheet pressed \"%@\" in %@",
                                                          title, NSStringFromClass(owner.class)], ^{
      if (!install) ReportAfterNotNow();
    });
    return;
  }
  if (attempt >= 120) {
    BOOL pagePrompt = NO;
    for (NSWindow *window in WindowsAndSheets()) {
      if (FindAccessibleButton(window, @"Leave", 0)) pagePrompt = YES;
    }
    ProbeLog(@"driver update-sheet missing page-prompt=%d", pagePrompt);
    for (NSWindow *window in WindowsAndSheets()) {
      NSMutableArray<NSString *> *titles = [NSMutableArray array];
      CollectButtonTitles(window, 0, titles);
      ProbeLog(@"driver window %@ visible=%d sheet=%d buttons=[%@]", NSStringFromClass(window.class),
               window.isVisible, window.isSheet, [titles componentsJoinedByString:@", "]);
    }
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   AnswerUpdateSheet(attempt + 1);
                 });
}

// SwiftUI builds its accessibility tree only for an assistive client. These are the attributes
// such a client sets on the application; without them SwiftUI's sheets show no buttons.
static void EnableAccessibilityTree(void) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  [NSApp accessibilitySetValue:@YES forAttribute:@"AXManualAccessibility"];
  [NSApp accessibilitySetValue:@YES forAttribute:@"AXEnhancedUserInterface"];
#pragma clang diagnostic pop
}

// The page's question reaches the app only after Sparkle's quit event, so look for the sheet
// once Install and Relaunch is chosen, for up to 30 seconds.
static void AnswerUpdateSheetSoon(void) {
  if (!gUpdateSheetAnswer) return;
  EnableAccessibilityTree();
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   AnswerUpdateSheet(0);
                 });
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
      if ([title isEqualToString:kInstallAndRelaunch]) {
        ProbeLog(@"driver install-and-relaunch");
        AnswerUpdateSheetSoon();
      }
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
  SEL skipSelector = NSSelectorFromString(@"quitWithoutBeforeUnloadPrompts");
  Method skip = runtime ? class_getInstanceMethod(runtime, skipSelector) : NULL;
  if (skip) {
    BOOL (*original)(id, SEL) = (BOOL (*)(id, SEL))method_getImplementation(skip);
    method_setImplementation(skip, imp_implementationWithBlock(^BOOL(id instance) {
      BOOL started = original(instance, skipSelector);
      ProbeLog(@"app runtime-quit-without-beforeunload started=%d", started);
      return started;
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
  const char *answer = getenv("SHAAR_RELAUNCH_PROBE_UPDATE_SHEET");
  if (answer && (strcmp(answer, "install") == 0 || strcmp(answer, "not-now") == 0)) {
    gUpdateSheetAnswer = @(answer);
  }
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
