// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "include/ChromiumBridgeVerification.h"
#import "ChromiumProbeRoot.h"
#import "../ChromiumBridge/ChromiumRuntimeInternal.h"
#import "../ChromiumBridge/ChromiumShaarExtensionsInternal.h"
#import "../ChromiumBridge/ChromiumMediaSession.h"
#import "../ChromiumBridge/ChromiumShaarActivation.h"
#import "../ChromiumBridge/ChromiumShaarPrivateSupport.h"
#import "../ChromiumBridge/ChromiumShaarRuntimeInternal.h"
#import <objc/runtime.h>

#include <cstdlib>
#include <cmath>
#include <climits>
#include <cstring>
#include <dlfcn.h>
#include <string>

BOOL ARCPrepareLaunchLocalState(NSURL *userDataDirectory);

BOOL ARCProbePrepareLaunchLocalState(NSURL *directory) {
  return ARCPrepareLaunchLocalState(directory);
}

BOOL ARCProbeShouldIgnoreHostTabActivationForTesting(NSString *source, NSString *tabID,
                                                      NSString *hostTargetTabID) {
  return ARCShouldIgnoreHostTabActivation(source, tabID, hostTargetTabID);
}

NSMutableDictionary *ARCProbePrivateShaarStateForTesting(ARCShaarRuntime *runtime) {
  return ARCPrivateShaarState(runtime);
}

#include "../../ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h"
#import "../ChromiumBridge/ChromiumShaarReplyRegistry.h"

NSDictionary *ARCProbeShaarPayloadObjectForTesting(NSData *payload) {
  shaar_result result = {};
  result.size = sizeof(result);
  result.payload_json = {static_cast<const char *>(payload.bytes), payload.length};
  return ARCShaarRepliesInternal::ShaarPayloadObject(&result);
}

@interface ARCShaarRuntime (WebShareWindowProbe)
- (void)finishWindowID:(NSString *)windowID;
@end

@interface ARCShaarRuntime (DesktopCaptureProbeResolution)
- (void)resolveDesktopCaptureRequestID:(NSString *)requestID sourceID:(NSString *)sourceID;
@end

@interface ARCDesktopCaptureProbeRuntime : ARCShaarRuntime
@property(nonatomic, copy) NSString *resolvedCapturePromptID;
@property(nonatomic, copy) NSString *resolvedCaptureSourceID;
@property(nonatomic) NSUInteger captureResolutionCount;
@end

@implementation ARCDesktopCaptureProbeRuntime
- (void)resolveDesktopCaptureRequestID:(NSString *)requestID sourceID:(NSString *)sourceID {
  self.captureResolutionCount += 1;
  self.resolvedCapturePromptID = requestID;
  self.resolvedCaptureSourceID = sourceID;
}
@end

@interface ARCDialogProbeRuntime : ARCShaarRuntime
@property(nonatomic, readonly) NSMutableArray<NSDictionary *> *answers;
@end

@implementation ARCDialogProbeRuntime
- (instancetype)init {
  if ((self = [super init])) _answers = [NSMutableArray array];
  return self;
}
- (shaar_tab *)engineTabForID:(NSString *)tabID windowID:(NSString *)windowID {
  return (shaar_tab *)2;
}
- (shaar_error_code)submitScope:(shaar_scope)scope window:(shaar_window *)window
                            tab:(shaar_tab *)tab operation:(shaar_operation)operation
                           json:(NSData *)json reply:(id)reply error:(shaar_error *)error {
  if (operation == SHAAR_OP_JAVASCRIPT_DIALOG_REPLY)
    [_answers addObject:[NSJSONSerialization JSONObjectWithData:json options:0 error:nil]];
  return SHAAR_OK;
}
@end

@interface ARCPrivateMediaProbeRuntime : ARCShaarRuntime
@end

@implementation ARCPrivateMediaProbeRuntime
- (shaar_engine *)privateEngineHandle { return (shaar_engine *)1; }
- (shaar_profile *)privateProfileHandleForID:(NSString *)profileID {
  return (shaar_profile *)1;
}
@end

@interface ARCShaarRuntime (MediaEventProbe)
- (void)receiveEvent:(const shaar_event *)event;
@end

namespace {
thread_local std::string gProbeShareReplyID;
thread_local int gProbeShareReplyOutcome = -1;

shaar_error_code ProbeShareReply(const char *requestID, int shared) {
  gProbeShareReplyID = requestID ? requestID : "";
  gProbeShareReplyOutcome = shared;
  return SHAAR_OK;
}

shaar_error_code ProbeConsentReply(const char *requestID, int accepted) {
  gProbeShareReplyID = requestID ? requestID : "";
  gProbeShareReplyOutcome = accepted;
  return SHAAR_OK;
}

BOOL ProbeCaptureAllowed(void) {
  const char *testing = std::getenv("SHAAR_ENGINE_TESTING");
  if (!testing || std::strcmp(testing, "1") != 0) return NO;
  NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
  NSUInteger index = [arguments indexOfObject:@"--probe-data-dir"];
  if (index == NSNotFound || index + 1 >= arguments.count) return NO;
  return ARCProbeRootIsOwned([NSURL fileURLWithPath:arguments[index + 1]]);
}

void LogTrustedInputFailure(const char *stage) {
  const char *testing = std::getenv("SHAAR_ENGINE_TESTING");
  if (testing && std::strcmp(testing, "1") == 0 && ProbeCaptureAllowed()) {
    NSLog(@"Trusted probe text: trusted input failed at %s", stage);
  }
}

void LogTrustedInputTrace(const char *stage) {
  const char *testing = std::getenv("SHAAR_ENGINE_TESTING");
  if (testing && std::strcmp(testing, "1") == 0 && ProbeCaptureAllowed()) {
    NSLog(@"Trusted probe text: trace: %s", stage);
  }
}

static NSWindow *gProbeHiddenWindow = nil;
static int gProbeVisibilityHolds = 0;

BOOL ProbeTrustedInputSurfaceAllowed(NSView *view) {
  NSWindow *pageWindow = view.window;
  if (!pageWindow) return NO;
  BOOL transparentVerificationWindow =
      [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.arcusis.browser.verification"] &&
      pageWindow.isVisible && !pageWindow.isMiniaturized &&
      !pageWindow.isKeyWindow && pageWindow.alphaValue == 0 && pageWindow.ignoresMouseEvents;
  // The metrics sample is ordered off-screen at alpha 0 and is not key. It still
  // reports visible so Chromium can record LCP and layout shift.
  BOOL probeMetricsWindow = gProbeVisibilityHolds > 0 && pageWindow == gProbeHiddenWindow &&
      pageWindow.alphaValue == 0 && !pageWindow.isKeyWindow && !pageWindow.isMiniaturized;
  if (pageWindow.isVisible && !transparentVerificationWindow && !probeMetricsWindow) return NO;
  for (NSWindow *window in NSApp.windows) {
    if (!window.isVisible) continue;
    if ((transparentVerificationWindow || probeMetricsWindow) && window == pageWindow) continue;
    return NO;
  }
  return YES;
}

void HideOwnedProbePictureInPictureWindow(NSWindow *window) {
  if (!window || !ProbeCaptureAllowed()) return;
  window.alphaValue = 0;
  window.ignoresMouseEvents = YES;
}

__attribute__((constructor)) void InstallProbePictureInPictureWindowObserver() {
  ARCSetPictureInPictureWindowObserver(HideOwnedProbePictureInPictureWindow);
}

NSDictionary *ProbeTable(ARCShaarRuntime *runtime, const char *name) {
  Ivar field = class_getInstanceVariable(runtime.class, name);
  return field ? object_getIvar(runtime, field) : nil;
}

bool NativeProbeState(ARCShaarRuntime *runtime, shaar_scope scope, shaar_window *window,
                      shaar_tab *tab, shaar_tab_probe_state *state) {
  auto probe = reinterpret_cast<decltype(&shaar_tab_get_probe_state)>(
      dlsym(RTLD_DEFAULT, "shaar_tab_get_probe_state"));
  if (!probe || !window || !tab || !state) return false;
  state->size = sizeof(*state);
  shaar_error error = ARCPrivateShaarEmptyError();
  return probe([runtime privateEngineHandle], scope, window, tab, state, &error) == SHAAR_OK;
}

NSDictionary *PrivateContext(ARCShaarRuntime *runtime, NSString *contextID) {
  return ARCPrivateShaarState(runtime)[@"contexts"][contextID];
}

NSDictionary *PrivateWindow(ARCShaarRuntime *runtime, NSString *windowID) {
  return ARCPrivateShaarState(runtime)[@"windows"][windowID];
}

NSDictionary *PrivateTab(ARCShaarRuntime *runtime, NSString *tabID) {
  return ARCPrivateShaarState(runtime)[@"tabs"][tabID];
}

NSDictionary *ProbeViewHierarchy(NSView *view, NSWindow *expectedWindow) {
  NSMutableArray *ancestors = [NSMutableArray array];
  for (NSView *ancestor = view; ancestor; ancestor = ancestor.superview) {
    [ancestors addObject:@{
        @"class": NSStringFromClass(ancestor.class),
        @"address": [NSString stringWithFormat:@"%p", ancestor],
        @"hidden": @(ancestor.isHidden),
        @"hiddenOrHasHiddenAncestor": @(ancestor.isHiddenOrHasHiddenAncestor),
        @"frame": NSStringFromRect(ancestor.frame),
        @"bounds": NSStringFromRect(ancestor.bounds),
        @"windowNumber": @(ancestor.window ? ancestor.window.windowNumber : -1)}];
  }
  return @{@"exists": @(view != nil),
      @"hasWindow": @(view.window != nil),
      @"inExpectedWindow": @(expectedWindow && view.window == expectedWindow),
      @"expectedWindowNumber": @(expectedWindow ? expectedWindow.windowNumber : -1),
      @"windowVisible": @(view.window.isVisible),
      @"hidden": @(view.isHidden),
      @"hiddenOrHasHiddenAncestor": @(view.isHiddenOrHasHiddenAncestor),
      @"ancestors": ancestors};
}

bool PrivateTabState(ARCShaarRuntime *runtime, NSString *tabID,
                     NSString *windowID, NSString *contextID,
                     shaar_tab_probe_state *state) {
  if (!tabID.length || !windowID.length || !contextID.length ||
      ![runtime privateTabOwned:tabID windowID:windowID contextID:contextID])
    return false;
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.private_session = (shaar_private_session *)[
      PrivateContext(runtime, contextID)[@"session"] pointerValue];
  return NativeProbeState(runtime, scope,
      (shaar_window *)[PrivateWindow(runtime, windowID)[@"handle"] pointerValue],
      (shaar_tab *)[PrivateTab(runtime, tabID)[@"handle"] pointerValue], state);
}

}  // namespace

NSDictionary *ARCProbeShaarMediaPublicState(NSDictionary *native) {
  return ARCShaarMediaPublicState(native);
}

NSDictionary *ARCProbeShaarMediaEventDispatch(NSDictionary *payload, BOOL validOwner) {
  ARCShaarRuntime *runtime = [ARCShaarRuntime new];
  NSMutableArray *media = [NSMutableArray array];
  NSMutableArray *pip = [NSMutableArray array];
  NSMutableArray *access = [NSMutableArray array];
  runtime.onMediaSessionChanged = ^(NSString *tabID, NSDictionary *state) {
    [media addObject:state ?: NSNull.null];
  };
  runtime.onPictureInPictureChanged = ^(NSString *tabID, BOOL active) {
    [pip addObject:@(active)];
  };
  runtime.onMediaAccess = ^(NSString *tabID, NSDictionary *state) {
    [access addObject:state];
  };
  NSString *tabID = @"OWNED-TAB";
  NSString *profileID = @"OWNED-PROFILE";
  NSString *windowID = @"OWNED-WINDOW";
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabs"),
                 [@{tabID: [NSValue valueWithPointer:(void *)1]} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabProfiles"),
                 [@{tabID: profileID} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabWindows"),
                 [@{tabID: windowID} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarCaptureRequests"),
                 [NSMutableDictionary dictionary]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarShareRequests"),
                 [NSMutableDictionary dictionary]);
  NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
  NSString *eventWindow = validOwner ? windowID : @"FOREIGN-WINDOW";
  shaar_event event = {};
  event.size = sizeof(event);
  event.kind = SHAAR_EVENT_MEDIA;
  event.profile_id = {profileID.UTF8String, profileID.length};
  event.window_id = {eventWindow.UTF8String, eventWindow.length};
  event.tab_id = {tabID.UTF8String, tabID.length};
  event.payload_json = {(const char *)data.bytes, data.length};
  [runtime receiveEvent:&event];
  return @{@"mediaCount": @(media.count), @"pipCount": @(pip.count),
           @"accessCount": @(access.count)};
}

NSDictionary *ARCProbePrivateShaarMediaEventDispatch(NSDictionary *payload) {
  ARCPrivateMediaProbeRuntime *runtime = [ARCPrivateMediaProbeRuntime new];
  __block NSUInteger accessCount = 0;
  runtime.onPrivateMediaAccess = ^(NSString *contextID, NSString *windowID,
                                   NSString *tabID, NSDictionary *state) {
    accessCount += 1;
  };
  NSString *contextID = @"PRIVATE-CONTEXT";
  NSString *profileID = @"PRIVATE-PROFILE";
  NSString *windowID = @"PRIVATE-WINDOW";
  NSString *tabID = @"PRIVATE-TAB";
  NSMutableDictionary *state = ARCPrivateShaarState(runtime);
  state[@"contexts"] = [@{contextID: @{
    @"sourceProfileID": profileID,
    @"windows": [NSMutableArray arrayWithObject:windowID],
    @"session": [NSValue valueWithPointer:(void *)1],
  }} mutableCopy];
  state[@"windows"] = [@{windowID: @{
    @"contextID": contextID, @"tabs": [NSMutableArray arrayWithObject:tabID],
  }} mutableCopy];
  state[@"tabs"] = [@{tabID: @{
    @"contextID": contextID, @"windowID": windowID,
  }} mutableCopy];
  NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
  shaar_event event = {};
  event.size = sizeof(event);
  event.kind = SHAAR_EVENT_MEDIA;
  event.profile_id = {profileID.UTF8String, profileID.length};
  event.session_id = {contextID.UTF8String, contextID.length};
  event.window_id = {windowID.UTF8String, windowID.length};
  event.tab_id = {tabID.UTF8String, tabID.length};
  event.payload_json = {(const char *)data.bytes, data.length};
  [runtime receivePrivateEvent:&event payload:payload];
  return @{@"accessCount": @(accessCount)};
}

NSDictionary *ARCProbeShaarSavePromptDispatch(
    NSArray<NSDictionary *> *payloads, NSString *tabID, BOOL abiReady) {
  ARCShaarRuntime *runtime = [ARCShaarRuntime new];
  Ivar available = class_getInstanceVariable(runtime.class, "_shaarSavePromptsAvailable");
  if (available) {
    void *address = (__bridge void *)runtime;
    *reinterpret_cast<BOOL *>(static_cast<uint8_t *>(address) + ivar_getOffset(available)) = abiReady;
  }
  NSMutableArray *requests = [NSMutableArray array];
  NSMutableArray *dismissals = [NSMutableArray array];
  runtime.onSavePromptRequest = ^(NSDictionary *request) { [requests addObject:request ?: @{}]; };
  runtime.onSavePromptDismissed = ^(NSString *requestID) { [dismissals addObject:requestID ?: @""]; };
  NSString *ownedTab = @"OWNED-TAB", *profileID = @"OWNED-PROFILE", *windowID = @"OWNED-WINDOW";
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabs"),
                 [@{ownedTab: [NSValue valueWithPointer:(void *)1]} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabProfiles"),
                 [@{ownedTab: profileID} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabWindows"),
                 [@{ownedTab: windowID} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarSavePrompts"),
                 [NSMutableDictionary dictionary]);
  for (NSDictionary *payload in payloads) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!data) continue;
    NSString *eventTab = tabID.length ? tabID : ownedTab;
    shaar_event event = {};
    event.size = sizeof(event);
    event.kind = SHAAR_EVENT_SAVE_PROMPT;
    event.profile_id = {profileID.UTF8String, profileID.length};
    event.window_id = {windowID.UTF8String, windowID.length};
    event.tab_id = {eventTab.UTF8String, eventTab.length};
    event.payload_json = {(const char *)data.bytes, data.length};
    [runtime receiveEvent:&event];
  }
  return @{@"requestCount": @(requests.count), @"dismissCount": @(dismissals.count),
           @"id": requests.count ? requests.firstObject[@"id"] ?: @"" : @""};
}

NSDictionary *ARCProbeJavaScriptDialogDispatch(NSString *tabID, NSString *windowID) {
  ARCDialogProbeRuntime *runtime = [ARCDialogProbeRuntime new];
  Ivar available = class_getInstanceVariable(runtime.class, "_shaarJavaScriptDialogsAvailable");
  if (available) {
    void *address = (__bridge void *)runtime;
    *reinterpret_cast<BOOL *>(static_cast<uint8_t *>(address) + ivar_getOffset(available)) = YES;
  }
  __block NSUInteger requests = 0;
  runtime.onJavaScriptDialogRequest = ^(NSDictionary *request) { requests += 1; };
  NSString *ownedTab = @"OWNED-TAB", *profileID = @"OWNED-PROFILE", *ownedWindow = @"OWNED-WINDOW";
  NSValue *handle = [NSValue valueWithPointer:(void *)1];
  NSDictionary<NSString *, NSDictionary *> *state = @{
    @"_shaarTabs": @{ownedTab: handle}, @"_shaarTabProfiles": @{ownedTab: profileID},
    @"_shaarTabWindows": @{ownedTab: ownedWindow}, @"_shaarProfiles": @{profileID: handle},
    @"_shaarWindows": @{ownedWindow: handle, @"OTHER-WINDOW": handle},
    @"_shaarJavaScriptDialogRequests": @{},
  };
  for (NSString *name in state)
    object_setIvar(runtime, class_getInstanceVariable(runtime.class, name.UTF8String),
                   [state[name] mutableCopy]);
  NSData *data = [NSJSONSerialization dataWithJSONObject:@{
    @"schemaVersion": @1, @"kind": @"javascriptDialogRequested", @"id": @"question",
    @"dialogType": @"confirm",
  } options:0 error:nil];
  shaar_event event = {};
  event.size = sizeof(event);
  event.kind = SHAAR_EVENT_JAVASCRIPT_DIALOG;
  event.profile_id = {profileID.UTF8String, profileID.length};
  event.window_id = {windowID.UTF8String, windowID.length};
  event.tab_id = {tabID.UTF8String, tabID.length};
  event.payload_json = {(const char *)data.bytes, data.length};
  [runtime receiveEvent:&event];
  return @{@"requestCount": @(requests), @"answers": runtime.answers};
}

NSDictionary *ARCProbeDesktopCaptureEventDispatch(NSDictionary *payload, BOOL validOwner) {
  ARCDesktopCaptureProbeRuntime *runtime = [ARCDesktopCaptureProbeRuntime new];
  __block NSDictionary *received = nil;
  runtime.onDesktopCaptureRequest = ^(NSDictionary *request) { received = request; };
  NSString *tabID = NSUUID.UUID.UUIDString;
  NSString *profileID = NSUUID.UUID.UUIDString;
  NSString *windowID = NSUUID.UUID.UUIDString;
  Ivar available = class_getInstanceVariable(runtime.class, "_shaarDesktopCaptureAvailable");
  if (available) {
    void *runtimeAddress = (__bridge void *)runtime;
    *reinterpret_cast<BOOL *>(static_cast<uint8_t *>(runtimeAddress) + ivar_getOffset(available)) = YES;
  }
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabs"),
                 [@{tabID: [NSValue valueWithPointer:(void *)1]} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabProfiles"),
                 [@{tabID: profileID} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabWindows"),
                 [@{tabID: windowID} mutableCopy]);
  NSMutableDictionary *eventPayload = [payload mutableCopy];
  eventPayload[@"kind"] = @"desktopCaptureRequested";
  NSData *data = [NSJSONSerialization dataWithJSONObject:eventPayload options:0 error:nil];
  NSString *eventWindow = validOwner ? windowID : NSUUID.UUID.UUIDString;
  shaar_event event = {};
  event.size = sizeof(event);
  event.kind = SHAAR_EVENT_PERMISSION;
  event.profile_id = {profileID.UTF8String, profileID.length};
  event.window_id = {eventWindow.UTF8String, eventWindow.length};
  event.tab_id = {tabID.UTF8String, tabID.length};
  event.payload_json = {(const char *)data.bytes, data.length};
  [runtime receiveEvent:&event];
  return @{
    @"request": received ?: @{},
    @"resolvedPromptID": runtime.resolvedCapturePromptID ?: @"",
    @"resolvedSourceID": runtime.resolvedCaptureSourceID ?: [NSNull null],
    @"resolutionCount": @(runtime.captureResolutionCount),
  };
}

NSDictionary *ARCProbeWebShareEventDispatch(NSDictionary *payload, uint32_t abiMinor,
                                             BOOL validOwner, BOOL replyAvailable) {
  ARCShaarRuntime *runtime = [ARCShaarRuntime new];
  __block NSDictionary *received = nil;
  runtime.onWebShareRequest = ^(NSDictionary *request) { received = request; };
  NSString *tabID = NSUUID.UUID.UUIDString;
  NSString *profileID = NSUUID.UUID.UUIDString;
  NSString *windowID = NSUUID.UUID.UUIDString;
  auto setIvar = ^(const char *name, const void *value, size_t size) {
    Ivar ivar = class_getInstanceVariable(runtime.class, name);
    if (!ivar) return;
    void *address = (__bridge void *)runtime;
    std::memcpy(static_cast<uint8_t *>(address) + ivar_getOffset(ivar), value, size);
  };
  BOOL available = abiMinor >= 15 && replyAvailable;
  setIvar("_shaarWebShareAvailable", &available, sizeof(available));
  using ReplyFunction = shaar_error_code (*)(const char *, int);
  ReplyFunction reply = replyAvailable ? ProbeShareReply : nullptr;
  setIvar("_shaarShareReply", &reply, sizeof(reply));
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabs"),
                 [@{tabID: [NSValue valueWithPointer:(void *)1]} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabProfiles"),
                 [@{tabID: profileID} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabWindows"),
                 [@{tabID: windowID} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarShareRequests"),
                 [NSMutableDictionary dictionary]);
  gProbeShareReplyID.clear();
  gProbeShareReplyOutcome = -1;
  NSMutableDictionary *eventPayload = [payload mutableCopy];
  eventPayload[@"kind"] = @"webShareRequested";
  NSData *data = [NSJSONSerialization dataWithJSONObject:eventPayload options:0 error:nil];
  NSString *eventWindow = validOwner ? windowID : NSUUID.UUID.UUIDString;
  shaar_event event = {};
  event.size = sizeof(event);
  event.kind = SHAAR_EVENT_PERMISSION;
  event.profile_id = {profileID.UTF8String, profileID.length};
  event.window_id = {eventWindow.UTF8String, eventWindow.length};
  event.tab_id = {tabID.UTF8String, tabID.length};
  event.payload_json = {(const char *)data.bytes, data.length};
  [runtime receiveEvent:&event];
  return @{
    @"received": received ?: @{},
    @"replyID": [NSString stringWithUTF8String:gProbeShareReplyID.c_str()] ?: @"",
    @"replyOutcome": @(gProbeShareReplyOutcome),
  };
}

NSDictionary *ARCProbeWebShareWindowCloseDispatch(void) {
  ARCShaarRuntime *runtime = [ARCShaarRuntime new];
  NSString *closedWindowID = NSUUID.UUID.UUIDString;
  NSString *otherWindowID = NSUUID.UUID.UUIDString;
  NSString *closedTabID = NSUUID.UUID.UUIDString;
  NSString *otherTabID = NSUUID.UUID.UUIDString;
  NSString *closedRequestID = NSUUID.UUID.UUIDString;
  NSString *otherRequestID = NSUUID.UUID.UUIDString;
  auto setIvar = ^(const char *name, const void *value, size_t size) {
    Ivar ivar = class_getInstanceVariable(runtime.class, name);
    if (!ivar) return;
    void *address = (__bridge void *)runtime;
    std::memcpy(static_cast<uint8_t *>(address) + ivar_getOffset(ivar), value, size);
  };
  BOOL available = YES;
  setIvar("_shaarWebShareAvailable", &available, sizeof(available));
  using ReplyFunction = shaar_error_code (*)(const char *, int);
  ReplyFunction reply = ProbeShareReply;
  setIvar("_shaarShareReply", &reply, sizeof(reply));
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarWindows"),
                 [@{
                   closedWindowID: [NSValue valueWithPointer:(void *)1],
                   otherWindowID: [NSValue valueWithPointer:(void *)2],
                 } mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabWindows"),
                 [@{closedTabID: closedWindowID, otherTabID: otherWindowID} mutableCopy]);
  NSMutableDictionary *pending = [@{
    closedRequestID: closedTabID,
    otherRequestID: otherTabID,
  } mutableCopy];
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarShareRequests"),
                 pending);
  gProbeShareReplyID.clear();
  gProbeShareReplyOutcome = -1;

  [runtime finishWindowID:closedWindowID];

  return @{
    @"closedRequestID": closedRequestID,
    @"otherRequestID": otherRequestID,
    @"replyID": [NSString stringWithUTF8String:gProbeShareReplyID.c_str()] ?: @"",
    @"replyOutcome": @(gProbeShareReplyOutcome),
    @"pendingRequestCount": @(pending.count),
  };
}

static NSDictionary *ProbeConsentEventDispatch(NSDictionary *payload, NSString *kind,
                                               uint32_t abiMinor, BOOL validOwner) {
  ARCShaarRuntime *runtime = [ARCShaarRuntime new];
  __block NSDictionary *received = nil;
  auto receive = ^(NSDictionary *request) { received = request; };
  NSString *tabID = NSUUID.UUID.UUIDString;
  NSString *profileID = NSUUID.UUID.UUIDString;
  NSString *windowID = NSUUID.UUID.UUIDString;
  auto setIvar = ^(const char *name, const void *value, size_t size) {
    Ivar ivar = class_getInstanceVariable(runtime.class, name);
    if (!ivar) return;
    void *address = (__bridge void *)runtime;
    std::memcpy(static_cast<uint8_t *>(address) + ivar_getOffset(ivar), value, size);
  };
  auto reply = &ProbeConsentReply;
  if ([kind isEqualToString:@"externalAppRequested"]) {
    runtime.onExternalAppRequest = receive;
    setIvar("_shaarExternalAppReply", &reply, sizeof(reply));
    object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarExternalAppRequests"),
                   [NSMutableDictionary dictionary]);
  } else {
    runtime.onPrintRequest = receive;
    BOOL available = abiMinor >= 16;
    setIvar("_shaarPrintAvailable", &available, sizeof(available));
    setIvar("_shaarPrintReply", &reply, sizeof(reply));
    object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarPrintRequests"),
                   [NSMutableDictionary dictionary]);
  }
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabs"),
                 [@{tabID: [NSValue valueWithPointer:(void *)1]} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabProfiles"),
                 [@{tabID: profileID} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabWindows"),
                 [@{tabID: windowID} mutableCopy]);
  gProbeShareReplyID.clear();
  gProbeShareReplyOutcome = -1;
  NSMutableDictionary *eventPayload = [payload mutableCopy];
  eventPayload[@"kind"] = kind;
  NSData *data = [NSJSONSerialization dataWithJSONObject:eventPayload options:0 error:nil];
  NSString *eventWindow = validOwner ? windowID : NSUUID.UUID.UUIDString;
  shaar_event event = {};
  event.size = sizeof(event);
  event.kind = SHAAR_EVENT_PERMISSION;
  event.profile_id = {profileID.UTF8String, profileID.length};
  event.window_id = {eventWindow.UTF8String, eventWindow.length};
  event.tab_id = {tabID.UTF8String, tabID.length};
  event.payload_json = {(const char *)data.bytes, data.length};
  [runtime receiveEvent:&event];
  return @{
    @"received": received ?: @{},
    @"replyID": [NSString stringWithUTF8String:gProbeShareReplyID.c_str()] ?: @"",
    @"replyOutcome": @(gProbeShareReplyOutcome),
  };
}

NSDictionary *ARCProbePrintEventDispatch(NSDictionary *payload, uint32_t abiMinor,
                                          BOOL validOwner) {
  return ProbeConsentEventDispatch(payload, @"printRequested", abiMinor, validOwner);
}

NSDictionary *ARCProbeExternalAppEventDispatch(NSDictionary *payload, BOOL validOwner) {
  return ProbeConsentEventDispatch(payload, @"externalAppRequested", 0, validOwner);
}

NSDictionary *ARCProbeTabActivationRequestDispatch(NSDictionary *payload, BOOL validOwner) {
  ARCShaarRuntime *runtime = [ARCShaarRuntime new];
  __block NSDictionary *received = nil;
  runtime.onTabActivationRequest = ^(NSString *tabID, NSString *reason) {
    received = @{@"tabID": tabID, @"reason": reason};
  };
  NSString *tabID = @"OWNED-TAB";
  NSString *profileID = @"OWNED-PROFILE";
  NSString *windowID = @"OWNED-WINDOW";
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabs"),
                 [@{tabID: [NSValue valueWithPointer:(void *)1]} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabProfiles"),
                 [@{tabID: profileID} mutableCopy]);
  object_setIvar(runtime, class_getInstanceVariable(runtime.class, "_shaarTabWindows"),
                 [@{tabID: windowID} mutableCopy]);
  NSMutableDictionary *eventPayload = [payload mutableCopy];
  eventPayload[@"kind"] = @"activationRequested";
  NSData *data = [NSJSONSerialization dataWithJSONObject:eventPayload options:0 error:nil];
  NSString *eventWindow = validOwner ? windowID : @"FOREIGN-WINDOW";
  shaar_event event = {};
  event.size = sizeof(event);
  event.kind = SHAAR_EVENT_TAB;
  event.profile_id = {profileID.UTF8String, profileID.length};
  event.window_id = {eventWindow.UTF8String, eventWindow.length};
  event.tab_id = {tabID.UTF8String, tabID.length};
  event.payload_json = {(const char *)data.bytes, data.length};
  [runtime receiveEvent:&event];
  return received ?: @{};
}

ARCRequestedWindowBounds *ARCProbeWindowRequestBounds(NSRect bounds, BOOL hasBounds,
                                                      BOOL hasOrigin) {
  shaar_window_request request = {};
  request.size = sizeof(request);
  request.has_bounds = hasBounds;
  request.has_origin = hasOrigin;
  request.x = static_cast<int32_t>(bounds.origin.x);
  request.y = static_cast<int32_t>(bounds.origin.y);
  request.width = static_cast<int32_t>(bounds.size.width);
  request.height = static_cast<int32_t>(bounds.size.height);
  return ARCWindowBoundsFromRequest(&request);
}

NSDictionary *ARCProbeShaarDevToolsURLDispatch(NSDictionary *payload, BOOL validOwner) {
  ARCShaarRuntime *runtime = [ARCShaarRuntime new];
  __block NSDictionary *received = nil;
  runtime.onDevToolsOpenURLRequest = ^(NSDictionary *request) { received = request; };
  NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
  NSString *windowID = validOwner ? payload[@"sourceWindowID"] : @"FOREIGN-WINDOW";
  NSString *tabID = payload[@"sourceTabID"];
  NSString *profileID = payload[@"profileID"];
  shaar_event event = {};
  event.size = sizeof(event);
  event.kind = SHAAR_EVENT_DEVTOOLS;
  event.window_id = {windowID.UTF8String, windowID.length};
  event.tab_id = {tabID.UTF8String, tabID.length};
  event.profile_id = {profileID.UTF8String, profileID.length};
  event.payload_json = {(const char *)data.bytes, data.length};
  [runtime receiveEvent:&event];
  return received ?: @{};
}

NSDictionary *ARCProbeDevToolsDockAudit(ARCChromiumRuntime *baseRuntime,
    NSString *tabID, NSString *windowID, NSString *contextID) {
  if (!ProbeCaptureAllowed() || ![baseRuntime isKindOfClass:ARCShaarRuntime.class]) return nil;
  auto frontend = reinterpret_cast<decltype(&shaar_devtools_frontend_view)>(
      dlsym(RTLD_DEFAULT, "shaar_devtools_frontend_view"));
  if (!frontend) return nil;
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)baseRuntime;
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  shaar_window *windowHandle = nullptr;
  shaar_tab *tabHandle = nullptr;
  NSView *page = nil;
  NSView *host = nil;
  if (contextID.length) {
    if (![runtime privateTabOwned:tabID windowID:windowID contextID:contextID]) return nil;
    scope.private_session = (shaar_private_session *)[PrivateContext(runtime, contextID)[@"session"] pointerValue];
    windowHandle = (shaar_window *)[PrivateWindow(runtime, windowID)[@"handle"] pointerValue];
    tabHandle = (shaar_tab *)[PrivateTab(runtime, tabID)[@"handle"] pointerValue];
    page = [runtime viewForPrivateTabID:tabID windowID:windowID contextID:contextID];
    host = [runtime hostViewForPrivateWindowID:windowID contextID:contextID];
  } else {
    NSString *profileID = ProbeTable(runtime, "_shaarTabProfiles")[tabID];
    if (![runtime shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]) return nil;
    scope.profile = (shaar_profile *)[ProbeTable(runtime, "_shaarProfiles")[profileID] pointerValue];
    windowHandle = (shaar_window *)[ProbeTable(runtime, "_shaarWindows")[windowID] pointerValue];
    tabHandle = (shaar_tab *)[ProbeTable(runtime, "_shaarTabs")[tabID] pointerValue];
    page = [runtime viewForTabID:tabID];
    host = [runtime hostViewForWindowID:windowID];
  }
  NSView *dock = (__bridge NSView *)frontend([runtime privateEngineHandle], scope, windowHandle, tabHandle);
  auto geometry = reinterpret_cast<decltype(&shaar_test_devtools_geometry)>(
      dlsym(RTLD_DEFAULT, "shaar_test_devtools_geometry"));
  shaar_devtools_geometry measured = {};
  measured.size = sizeof(measured);
  shaar_error geometryError = ARCPrivateShaarEmptyError();
  BOOL geometryReady = dock && geometry &&
      geometry([runtime privateEngineHandle], scope, windowHandle, tabHandle,
               &measured, &geometryError) == SHAAR_OK;
  double gap = geometryReady ? std::abs(measured.frontend_placeholder_right -
                                       measured.inspected_page_right) : -1;
  NSView *container = page.superview;
  NSPoint dockPoint = NSZeroPoint;
  BOOL hasDockPoint = NO;
  if (dock && container && dock.superview == container) {
    NSRect bounds = container.bounds;
    if (NSMaxX(page.frame) < NSMaxX(bounds) - 24) {
      dockPoint = NSMakePoint(NSMaxX(bounds) - 24, NSMaxY(bounds) - 18);
      hasDockPoint = YES;
    } else if (NSMinY(page.frame) > NSMinY(bounds) + 18) {
      dockPoint = NSMakePoint(NSMaxX(bounds) - 24, NSMinY(page.frame) - 18);
      hasDockPoint = YES;
    }
  }
  NSView *hit = hasDockPoint
      ? [container hitTest:[container convertPoint:dockPoint toView:container.superview]] : nil;
  BOOL frontendHit = hit && (hit == dock || [hit isDescendantOf:dock]);
  BOOL hidden = YES;
  for (NSWindow *window in NSApp.windows) hidden &= !window.isVisible;
  return @{@"open": @(dock != nil), @"sameWindow": @(page.window && dock.window == page.window),
      @"sameContainer": @(page.superview && dock.superview == page.superview),
      @"containerWidth": @(page.superview.bounds.size.width),
      @"pageAboveFrontend": @(dock && page.superview &&
          [page.superview.subviews indexOfObject:page] >
          [page.superview.subviews indexOfObject:dock]),
      @"geometryReady": @(geometryReady), @"gap": @(gap),
      @"frontendPlaceholderRight": @(measured.frontend_placeholder_right),
      @"inspectedPageRight": @(measured.inspected_page_right),
      @"frontendCoversContainer": @(dock && page.superview &&
          std::abs(NSWidth(dock.frame) - NSWidth(page.superview.bounds)) <= 1),
      @"frontendHitNearTabStrip": @(frontendHit),
      @"tabStripHitView": hit ? NSStringFromClass(hit.class) : @"none",
      @"tabStripHitPoint": hasDockPoint ? NSStringFromPoint(dockPoint) : @"none",
      @"allWindowsHidden": @(hidden), @"pageWidth": @(page.frame.size.width),
      @"pageHeight": @(page.frame.size.height), @"hostWidth": @(host.bounds.size.width),
      @"frontendWidth": @(dock.frame.size.width), @"frontendHeight": @(dock.frame.size.height),
      @"pageFrame": NSStringFromRect(page.frame), @"frontendFrame": NSStringFromRect(dock.frame)};
}

NSArray<NSDictionary *> *ARCProbeTracePrivateSelection(
    ARCChromiumRuntime *runtime, void (^action)(void)) {
  if (!ProbeCaptureAllowed() ||
      ![NSProcessInfo.processInfo.arguments containsObject:@"--probe-shaar-inspector"])
    return nil;
  NSCAssert(NSThread.isMainThread, @"Selection tracing requires the main thread");
  SEL selector = @selector(selectPrivateTabID:windowID:contextID:);
  Method method = class_getInstanceMethod(runtime.class, selector);
  if (!method) return nil;
  IMP previous = method_getImplementation(method);
  using Select = BOOL (*)(id, SEL, NSString *, NSString *, NSString *);
  Select original = reinterpret_cast<Select>(previous);
  NSMutableArray *calls = [NSMutableArray array];
  IMP trace = imp_implementationWithBlock(^BOOL(id receiver, NSString *tabID,
                                               NSString *windowID, NSString *contextID) {
    BOOL accepted = original(receiver, selector, tabID, windowID, contextID);
    if (receiver == runtime)
      [calls addObject:@{@"tabID": tabID, @"windowID": windowID,
                         @"contextID": contextID, @"accepted": @(accepted)}];
    return accepted;
  });
  method_setImplementation(method, trace);
  @try { action(); }
  @finally {
    method_setImplementation(method, previous);
    imp_removeBlock(trace);
  }
  return [calls copy];
}

BOOL ARCProbePopupIdentifier(NSString *popupID) {
  if (popupID.length != 36) return NO;
  for (NSUInteger index = 0; index < popupID.length; index++) {
    unichar character = [popupID characterAtIndex:index];
    BOOL dashSlot = index == 8 || index == 13 || index == 18 || index == 23;
    if (dashSlot) {
      if (character != '-') return NO;
      continue;
    }
    if (character < '0' || (character > '9' && character < 'a') || character > 'f') return NO;
  }
  return YES;
}

BOOL ARCProbePopupExpression(NSString *script) {
  return script.length > 0 && script.length <= 8192;
}

NSString *ARCProbeEvaluationJSON(NSDictionary *result) {
  if (![result isKindOfClass:NSDictionary.class] || result[@"exceptionDetails"]) return nil;
  NSDictionary *remote = [result[@"result"] isKindOfClass:NSDictionary.class]
      ? result[@"result"] : nil;
  id value = remote[@"value"];
  if (!value) return nil;
  NSData *data = [NSJSONSerialization dataWithJSONObject:value
                                             options:NSJSONWritingFragmentsAllowed error:nil];
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

NSData *ARCProbePNGFromDevToolsResult(NSDictionary *result) {
  NSString *encoded = result[@"data"];
  if (![encoded isKindOfClass:NSString.class] || encoded.length > 44 * 1024 * 1024)
    return nil;
  NSData *data = [[NSData alloc] initWithBase64EncodedString:encoded options:0];
  static const unsigned char signature[] = {137, 80, 78, 71, 13, 10, 26, 10};
  return data.length >= sizeof(signature) &&
      std::memcmp(data.bytes, signature, sizeof(signature)) == 0 ? data : nil;
}

static NSError *ProbeUnsupported(void) {
  return [NSError errorWithDomain:@"org.arcusis.shaar.probe" code:1
                         userInfo:@{NSLocalizedDescriptionKey: @"This native probe is not supported by the Shaar engine."}];
}

NSDictionary<NSString *, id> *ARCProbeNormalSelectionAudit(
    NSView *tabView, NSView *hostView, NSWindow *window) {
  BOOL attached = tabView && hostView && [tabView isDescendantOf:hostView];
  BOOL selected = attached && window && hostView.window == window && tabView.window == window;
  return @{@"supported": @YES, @"liveTab": @(tabView != nil),
           @"selectedNativeTab": @(selected),
           @"displayedNativeWebContents": @(selected),
           @"selectedViewAttached": @(attached),
           @"selectedViewVisible": @(selected && !tabView.isHiddenOrHasHiddenAncestor),
           @"hostHasWindow": @(hostView.window != nil),
           @"tabHasWindow": @(tabView.window != nil),
           @"windowAvailable": @(window != nil),
           @"nativeTabToken": tabView ? [NSString stringWithFormat:@"%p", tabView] : @""};
}

NSString *ARCProbePrivateEvaluationJSON(NSDictionary *reply) {
  if (![reply[@"schemaVersion"] isEqual:@1] || reply[@"error"]) return nil;
  NSDictionary *result = [reply[@"result"] isKindOfClass:NSDictionary.class]
      ? reply[@"result"] : nil;
  NSDictionary *remote = [result[@"result"] isKindOfClass:NSDictionary.class]
      ? result[@"result"] : nil;
  id value = remote[@"value"];
  if (result[@"exceptionDetails"] || !value) return nil;
  NSData *data = [NSJSONSerialization dataWithJSONObject:value
      options:NSJSONWritingFragmentsAllowed error:nil];
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

NSDictionary<NSString *, id> *ARCProbePrivacyEvaluationParameters(NSString *expression) {
  return @{@"expression": expression, @"returnByValue": @YES,
           @"awaitPromise": @YES};
}

NSDictionary<NSString *, id> *ARCProbePrivateEvaluationPayload(
    NSString *expression, BOOL probeVisibleForRenderer) {
  NSMutableDictionary *payload = [@{@"schemaVersion": @1,
      @"capability": @(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER),
      @"command": @(SHAAR_DEVTOOLS_RUNTIME_EVALUATE),
      @"params": ARCProbePrivacyEvaluationParameters(expression)} mutableCopy];
  if (probeVisibleForRenderer) payload[@"probeVisibleForRenderer"] = @YES;
  return payload;
}

NSDictionary<NSString *, id> *ARCProbePrivatePrivacyPreferences(
    NSDictionary *status, NSInteger wildcardStatus) {
  NSMutableDictionary *result = [NSMutableDictionary dictionary];
  for (NSString *key in @[@"credentials_enable_service", @"autofill.profile_enabled",
                          @"autofill.credit_card_enabled"]) {
    NSMutableDictionary *pair = [NSMutableDictionary dictionary];
    id normal = status[[key stringByAppendingString:@"Normal"]];
    id privateValue = status[[key stringByAppendingString:@"Private"]];
    if (normal) pair[@"normal"] = normal;
    if (privateValue) pair[@"private"] = privateValue;
    result[key] = pair;
  }
  if (wildcardStatus == SHAAR_INVALID_ARGUMENT) {
    result[@"wildcardCookieSetting"] = @{
        @"error": @"origin must be an http(s) origin",
        @"nativeStatus": @(wildcardStatus)};
  } else {
    result[@"wildcardCookieSetting"] = @{@"nativeStatus": @(wildcardStatus)};
  }
  return result;
}

template <typename T> static T ShaarProbeField(ARCShaarRuntime *runtime, const char *name) {
  T value = {};
  Ivar field = class_getInstanceVariable(ARCShaarRuntime.class, name);
  if (field)
    std::memcpy(&value, reinterpret_cast<char *>((__bridge void *)runtime) +
                           ivar_getOffset(field), sizeof(value));
  return value;
}

static NSError *ShaarProbeError(shaar_error error, NSString *fallback) {
  NSString *message = fallback;
  if (error.message.data && error.message.size)
    message = [[NSString alloc] initWithBytes:error.message.data length:error.message.size
                                   encoding:NSUTF8StringEncoding] ?: fallback;
  return [NSError errorWithDomain:@"org.arcusis.shaar.probe" code:error.code
                         userInfo:@{NSLocalizedDescriptionKey: message}];
}

void ARCCompletePrivateQuitDialogCancellation(
    BOOL ownerCurrent, NSString *dialogError, void (^releaseHold)(void), void (^reject)(void)) {
  if (!ownerCurrent || dialogError) { reject(); return; }
  releaseHold();
}

@interface ARCPrivateProbeCloseCanceller : NSObject <NSWindowDelegate>
@end

@implementation ARCPrivateProbeCloseCanceller
- (BOOL)windowShouldClose:(NSWindow *)sender {
  return NO;
}
@end

// Offscreen probe input. Shaar's page window is not a views widget, so the
// engine returns before it builds the Inspect menu. These helpers deliver a
// real renderer event without ordering that window or changing the key window.
@interface NSObject (ShaarProbeHostEvents)
- (void)mouseEvent:(NSEvent *)event;
- (NSInteger)keyEvent:(NSEvent *)event;
@end

static BOOL gProbeSwizzlesInstalled = NO;
static BOOL gProbeDeliverMouse = NO;
static BOOL gProbeKeepHidden = NO;
static BOOL gProbeMenuArmed = NO;
static BOOL gProbeMenuInvoked = NO;
static BOOL gProbeInspectFound = NO;
static BOOL gProbeInspectOpened = NO;
static NSUInteger gProbeInspectGeneration = 0;
static NSDictionary *gProbeInspectAudit = nil;
static NSDictionary *gProbeInspectClick = nil;
static NSView *gProbeWidget = nil;
static IMP gOrigShouldIgnore = nil;
static IMP gOrigHostOrderWindow = nil;
static IMP gOrigOrderWindow = nil;
static IMP gOrigOrderFront = nil;
static IMP gOrigMakeKeyAndOrderFront = nil;
static IMP gOrigOrderFrontRegardless = nil;
static IMP gOrigMakeKeyWindow = nil;
static IMP gOrigMakeMainWindow = nil;
static IMP gOrigPopUp = nil;
static IMP gOrigConvertPoint = nil;
static IMP gOrigMouseEvent = nil;
static IMP gOrigIsVisible = nil;
static IMP gOrigOcclusion = nil;
static NSInteger gProbeEventNumber = 1;
static NSTimeInterval gProbeEventTime = 0;
static int gProbeIgnoreBypass = 0;
static int gProbeMouseEntries = 0;
static NSUInteger gProbeWidgetCount = 0;
static BOOL gProbeForceCenter = NO;
static BOOL gProbeForceVisible = NO;
static BOOL gProbeHoldVisible = NO;
static BOOL gProbeDidOrder = NO;
static BOOL gProbeOrderedOnce = NO;
static NSRect gProbeSavedFrame = {{0, 0}, {0, 0}};
static CGFloat gProbeSavedAlpha = 1;
static IMP gOrigActivate = nil;
static NSString *gProbeLastJSON = nil;
static NSRect gProbeWidgetBounds = {{0, 0}, {0, 0}};
static NSRect gProbeWidgetFrame = {{0, 0}, {0, 0}};
static NSPoint gProbeWidgetPoint = {0, 0};
static NSPoint gProbeRoundTrip = {0, 0};
static BOOL gProbeWidgetWasHidden = NO;
static NSInteger gProbeWindowNumber = 0;
static BOOL gProbeContentSuperview = NO;

static BOOL ProbeShouldIgnoreMouse(id self, SEL _cmd, NSEvent *event) {
  if (gProbeDeliverMouse && self == gProbeWidget) {
    gProbeIgnoreBypass += 1;
    return NO;
  }
  if (!gOrigShouldIgnore) return NO;
  return ((BOOL (*)(id, SEL, NSEvent *))gOrigShouldIgnore)(self, _cmd, event);
}

static NSPoint ProbeConvertPoint(NSView *self, SEL _cmd, NSPoint point, NSView *from) {
  if (gProbeForceCenter && gProbeDeliverMouse && self == gProbeWidget && from == nil)
    return NSMakePoint(NSMidX(self.bounds), NSMidY(self.bounds));
  if (!gOrigConvertPoint) return point;
  return ((NSPoint (*)(id, SEL, NSPoint, NSView *))gOrigConvertPoint)(self, _cmd, point, from);
}

static void ProbeMouseEvent(id self, SEL _cmd, NSEvent *event) {
  if (gProbeDeliverMouse && self == gProbeWidget) gProbeMouseEntries += 1;
  if (!gOrigMouseEvent) return;
  ((void (*)(id, SEL, NSEvent *))gOrigMouseEvent)(self, _cmd, event);
}

static BOOL ProbeIsVisible(id self, SEL _cmd) {
  if (gProbeForceVisible && self == gProbeHiddenWindow) return YES;
  if (!gOrigIsVisible) return NO;
  return ((BOOL (*)(id, SEL))gOrigIsVisible)(self, _cmd);
}

static NSUInteger ProbeOcclusionState(id self, SEL _cmd) {
  if (gProbeForceVisible && self == gProbeHiddenWindow) return NSWindowOcclusionStateVisible;
  if (!gOrigOcclusion) return 0;
  return ((NSUInteger (*)(id, SEL))gOrigOcclusion)(self, _cmd);
}

static void ProbePostOcclusionChange(NSWindow *window) {
  [NSNotificationCenter.defaultCenter
      postNotificationName:NSWindowDidChangeOcclusionStateNotification object:window];
}

static void ProbeSetRendererVisible(NSWindow *window, BOOL visible) {
  if (!window || !gOrigIsVisible) return;
  gProbeForceVisible = visible;
  ProbePostOcclusionChange(window);
}

static void ProbeActivateIgnoringOtherApps(id self, SEL _cmd, BOOL flag) {
  if (gProbeKeepHidden) return;
  if (!gOrigActivate) return;
  ((void (*)(id, SEL, BOOL))gOrigActivate)(self, _cmd, flag);
}

static void ProbeSpin(NSTimeInterval seconds) {
  CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, false);
}

// A deferred window has windowNumber -1 until it is ordered once. Give it a
// device off-screen, with alpha 0, without making it key or marking Shaar's
// wasShown flag. The NSWindow implementation is called directly so the
// ShaarPageHostWindow override does not record a user-visible show.
static void ProbeOrderOffscreen(NSWindow *window) {
  if (!window || !gOrigOrderWindow || gProbeDidOrder || window.windowNumber >= 0) return;
  gProbeSavedFrame = window.frame;
  gProbeSavedAlpha = window.alphaValue;
  gProbeDidOrder = YES;
  gProbeOrderedOnce = YES;
  NSRect offscreen = window.frame;
  offscreen.origin = NSMakePoint(-20000, -20000);
  window.alphaValue = 0;
  [window setFrame:offscreen display:NO];
  ((void (*)(id, SEL, NSWindowOrderingMode, NSInteger))gOrigOrderWindow)(
      window, @selector(orderWindow:relativeTo:), NSWindowAbove, 0);
}

static void ProbeRestoreOffscreen(NSWindow *window) {
  if (!gProbeDidOrder || !window) return;
  ((void (*)(id, SEL, NSWindowOrderingMode, NSInteger))gOrigOrderWindow)(
      window, @selector(orderWindow:relativeTo:), NSWindowOut, 0);
  [window setFrame:gProbeSavedFrame display:NO];
  window.alphaValue = gProbeSavedAlpha;
  gProbeDidOrder = NO;
  if (window.isKeyWindow) [window resignKeyWindow];
}

static void ProbeHidePageWindow(NSWindow *window);

static void ProbeBeginHiddenInput(NSWindow *window) {
  gProbeVisibilityHolds += 1;
  if (gProbeVisibilityHolds > 1) return;
  gProbeHiddenWindow = window;
  gProbeKeepHidden = YES;
  ProbeOrderOffscreen(window);
  if (window) gProbeWindowNumber = window.windowNumber;
  ProbeSetRendererVisible(window, YES);
  ProbeSpin(0.05);
}

static void ProbeEndHiddenInput(NSWindow *window) {
  if (gProbeVisibilityHolds <= 0) return;
  gProbeVisibilityHolds -= 1;
  if (gProbeVisibilityHolds > 0) return;
  ProbeSpin(0.15);
  ProbeSetRendererVisible(window, NO);
  ProbeRestoreOffscreen(window);
  gProbeKeepHidden = NO;
  gProbeHoldVisible = NO;
  ProbeHidePageWindow(window);
}

// Tells the engine again that the held window is visible. It takes no hold, so
// callers can repeat it and still release once.
static void ProbeShowHeldWindowAgain(NSWindow *window) {
  if (gProbeVisibilityHolds <= 0 || !window || window != gProbeHiddenWindow) return;
  gProbeForceVisible = YES;
  ProbePostOcclusionChange(window);
}

NSInteger ARCProbeVisibilityHoldsForTesting(void) { return gProbeVisibilityHolds; }

void ARCProbeSetVisibilityHoldForTesting(NSWindow *window, BOOL visible) {
  if (visible) ProbeBeginHiddenInput(window);
  else ProbeEndHiddenInput(window);
}

void ARCProbeShowHeldWindowAgainForTesting(NSWindow *window) {
  ProbeShowHeldWindowAgain(window);
}

static void ProbeHostOrderWindow(id self, SEL _cmd, NSWindowOrderingMode place, NSInteger other) {
  if (gProbeKeepHidden && self == gProbeHiddenWindow && place != NSWindowOut) return;
  if (!gOrigHostOrderWindow) return;
  ((void (*)(id, SEL, NSWindowOrderingMode, NSInteger))gOrigHostOrderWindow)(self, _cmd, place, other);
}

static void ProbeOrderWindow(id self, SEL _cmd, NSWindowOrderingMode place, NSInteger other) {
  if (gProbeKeepHidden && self == gProbeHiddenWindow && place != NSWindowOut) return;
  if (!gOrigOrderWindow) return;
  ((void (*)(id, SEL, NSWindowOrderingMode, NSInteger))gOrigOrderWindow)(self, _cmd, place, other);
}

static void ProbeOrderFront(id self, SEL _cmd, id sender) {
  if (gProbeKeepHidden && self == gProbeHiddenWindow) return;
  ((void (*)(id, SEL, id))gOrigOrderFront)(self, _cmd, sender);
}

static void ProbeMakeKeyAndOrderFront(id self, SEL _cmd, id sender) {
  if (gProbeKeepHidden && self == gProbeHiddenWindow) return;
  ((void (*)(id, SEL, id))gOrigMakeKeyAndOrderFront)(self, _cmd, sender);
}

static void ProbeOrderFrontRegardless(id self, SEL _cmd) {
  if (gProbeKeepHidden && self == gProbeHiddenWindow) return;
  ((void (*)(id, SEL))gOrigOrderFrontRegardless)(self, _cmd);
}

static void ProbeMakeKeyWindow(id self, SEL _cmd) {
  if (gProbeKeepHidden) return;
  ((void (*)(id, SEL))gOrigMakeKeyWindow)(self, _cmd);
}

static void ProbeMakeMainWindow(id self, SEL _cmd) {
  if (gProbeKeepHidden) return;
  ((void (*)(id, SEL))gOrigMakeMainWindow)(self, _cmd);
}

static BOOL ProbeIsInspectTitle(NSString *title) {
  NSString *clean = [[title stringByReplacingOccurrencesOfString:@"&" withString:@""]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  return [clean caseInsensitiveCompare:@"Inspect"] == NSOrderedSame ||
      [clean caseInsensitiveCompare:@"Inspect Element"] == NSOrderedSame;
}

static NSMenuItem *ProbeInspectItem(NSMenu *menu, NSUInteger depth) {
  if (!menu || depth > 8) return nil;
  for (NSMenuItem *item in menu.itemArray) {
    if (ProbeIsInspectTitle(item.title) && item.enabled && !item.isHidden) return item;
    NSMenuItem *nested = ProbeInspectItem(item.submenu, depth + 1);
    if (nested) return nested;
  }
  return nil;
}

static void ProbePopUpContextMenu(id self, SEL _cmd, NSMenu *menu, NSEvent *event, NSView *view) {
  if (gProbeMenuArmed) {
    NSMenuItem *item = ProbeInspectItem(menu, 0);
    gProbeMenuArmed = NO;
    if (item.action && [NSApp sendAction:item.action to:item.target from:item])
      gProbeMenuInvoked = YES;
    return;
  }
  ((void (*)(id, SEL, NSMenu *, NSEvent *, NSView *))gOrigPopUp)(self, _cmd, menu, event, view);
}

static void ProbeReplaceInstance(Class cls, SEL sel, IMP replacement, IMP *slot) {
  Method method = cls ? class_getInstanceMethod(cls, sel) : nil;
  if (!method || !slot || *slot) return;
  *slot = method_getImplementation(method);
  method_setImplementation(method, replacement);
}

static void ProbeInstallInputSwizzles(void) {
  if (gProbeSwizzlesInstalled) return;
  gProbeSwizzlesInstalled = YES;
  Class widgetClass = NSClassFromString(@"RenderWidgetHostViewCocoa");
  Class hostClass = NSClassFromString(@"ShaarPageHostWindow");
  if (!widgetClass) NSLog(@"Probe input: RenderWidgetHostViewCocoa is not loaded");
  if (!hostClass) NSLog(@"Probe input: ShaarPageHostWindow is not loaded");
  ProbeReplaceInstance(widgetClass, @selector(shouldIgnoreMouseEvent:),
                       (IMP)ProbeShouldIgnoreMouse, &gOrigShouldIgnore);
  ProbeReplaceInstance(widgetClass, @selector(mouseEvent:),
                       (IMP)ProbeMouseEvent, &gOrigMouseEvent);
  ProbeReplaceInstance(NSView.class, @selector(convertPoint:fromView:),
                       (IMP)ProbeConvertPoint, &gOrigConvertPoint);
  ProbeReplaceInstance(NSWindow.class, @selector(isVisible),
                       (IMP)ProbeIsVisible, &gOrigIsVisible);
  ProbeReplaceInstance(NSWindow.class, @selector(occlusionState),
                       (IMP)ProbeOcclusionState, &gOrigOcclusion);
  ProbeReplaceInstance(NSApplication.class, @selector(activateIgnoringOtherApps:),
                       (IMP)ProbeActivateIgnoringOtherApps, &gOrigActivate);
  if (!gOrigShouldIgnore)
    NSLog(@"Probe input: shouldIgnoreMouseEvent: was not replaced");
  if (!gOrigMouseEvent)
    NSLog(@"Probe input: mouseEvent: was not replaced");
  if (!gOrigIsVisible)
    NSLog(@"Probe input: isVisible was not replaced");
  ProbeReplaceInstance(hostClass, @selector(orderWindow:relativeTo:),
                       (IMP)ProbeHostOrderWindow, &gOrigHostOrderWindow);
  ProbeReplaceInstance(NSWindow.class, @selector(orderWindow:relativeTo:),
                       (IMP)ProbeOrderWindow, &gOrigOrderWindow);
  ProbeReplaceInstance(NSWindow.class, @selector(orderFront:),
                       (IMP)ProbeOrderFront, &gOrigOrderFront);
  ProbeReplaceInstance(NSWindow.class, @selector(makeKeyAndOrderFront:),
                       (IMP)ProbeMakeKeyAndOrderFront, &gOrigMakeKeyAndOrderFront);
  ProbeReplaceInstance(NSWindow.class, @selector(orderFrontRegardless),
                       (IMP)ProbeOrderFrontRegardless, &gOrigOrderFrontRegardless);
  ProbeReplaceInstance(NSWindow.class, @selector(makeKeyWindow),
                       (IMP)ProbeMakeKeyWindow, &gOrigMakeKeyWindow);
  ProbeReplaceInstance(NSWindow.class, @selector(makeMainWindow),
                       (IMP)ProbeMakeMainWindow, &gOrigMakeMainWindow);
  Method popup = class_getClassMethod(NSMenu.class, @selector(popUpContextMenu:withEvent:forView:));
  if (popup && !gOrigPopUp) {
    gOrigPopUp = method_getImplementation(popup);
    method_setImplementation(popup, (IMP)ProbePopUpContextMenu);
  }
}

static void ProbeWalkWidgets(NSView *view, NSUInteger depth, NSView **best,
                             CGFloat *bestArea, NSUInteger *count) {
  if (!view || depth > 16) return;
  Class cocoa = NSClassFromString(@"RenderWidgetHostViewCocoa");
  if (cocoa && [view isKindOfClass:cocoa]) {
    *count += 1;
    CGFloat area = NSWidth(view.bounds) * NSHeight(view.bounds);
    if (!*best || area > *bestArea) {
      *best = view;
      *bestArea = area;
    }
  }
  for (NSView *child in view.subviews)
    ProbeWalkWidgets(child, depth + 1, best, bestArea, count);
}

static NSView *ProbeRenderWidget(NSView *root, NSUInteger depth) {
  (void)depth;
  NSView *best = nil;
  CGFloat area = -1;
  NSUInteger count = 0;
  ProbeWalkWidgets(root, 0, &best, &area, &count);
  gProbeWidgetCount = count;
  return best;
}

static void ProbeHidePageWindow(NSWindow *window) {
  if (!window) return;
  if (window.isVisible) [window orderOut:nil];
  if (window.isKeyWindow) [window resignKeyWindow];
}

static NSTimeInterval ProbeEventTimestamp(void) {
  NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
  if (now <= gProbeEventTime) now = gProbeEventTime + 0.001;
  gProbeEventTime = now;
  return now;
}

static NSEvent *ProbeMouseEvent(NSView *view, NSEventType type, NSPoint location,
                                NSEventModifierFlags flags, NSInteger clickCount) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  return [NSEvent mouseEventWithType:type location:location modifierFlags:flags
      timestamp:ProbeEventTimestamp() windowNumber:view.window.windowNumber context:nil
      eventNumber:gProbeEventNumber++ clickCount:clickCount
      pressure:(type == NSEventTypeLeftMouseUp || type == NSEventTypeRightMouseUp) ? 0 : 1];
#pragma clang diagnostic pop
}

static NSEvent *ProbeKeyEvent(NSView *view, NSEventType type, unsigned short keyCode,
                              NSString *characters) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  return [NSEvent keyEventWithType:type location:NSZeroPoint modifierFlags:0
      timestamp:ProbeEventTimestamp() windowNumber:view.window.windowNumber context:nil
      characters:characters charactersIgnoringModifiers:characters isARepeat:NO keyCode:keyCode];
#pragma clang diagnostic pop
}

static BOOL ProbeDeliverMouse(NSView *view, NSEventType type, NSPoint location,
                             NSEventModifierFlags flags, NSInteger clickCount) {
  NSEvent *event = ProbeMouseEvent(view, type, location, flags, clickCount);
  if (!event) return NO;
  [view mouseEvent:event];
  return YES;
}

static BOOL ProbePostMouse(NSView *view, NSEventType type, NSPoint location,
                          NSEventModifierFlags flags, NSInteger clickCount) {
  gProbeWidget = view;
  gProbeHiddenWindow = view.window;
  gProbeDeliverMouse = YES;
  if (!gProbeHoldVisible) gProbeKeepHidden = YES;
  BOOL posted = NO;
  @try {
    if (!gProbeHoldVisible) ProbeSetRendererVisible(view.window, YES);
    posted = ProbeDeliverMouse(view, type, location, flags, clickCount);
  } @finally {
    gProbeDeliverMouse = NO;
    if (!gProbeHoldVisible) {
      ProbeSetRendererVisible(view.window, NO);
      gProbeKeepHidden = NO;
      ProbeHidePageWindow(view.window);
    }
  }
  return posted;
}

// One right-click gesture. Ordering out between mouse-down and mouse-up
// cancels the click before the renderer records it.
static BOOL ProbePostInspectGesture(NSView *view, NSPoint location) {
  gProbeWidget = view;
  gProbeDeliverMouse = YES;
  gProbeForceCenter = YES;
  gProbeHoldVisible = YES;
  BOOL moved = NO, down = NO, up = NO;
  @try {
    ProbeBeginHiddenInput(view.window);
    moved = ProbeDeliverMouse(view, NSEventTypeMouseMoved, location, 0, 0);
    down = ProbeDeliverMouse(view, NSEventTypeRightMouseDown, location, 0, 1);
    up = ProbeDeliverMouse(view, NSEventTypeRightMouseUp, location, 0, 1);
  } @finally {
    gProbeForceCenter = NO;
    gProbeDeliverMouse = NO;
    ProbeEndHiddenInput(view.window);
  }
  return moved && down && up;
}

static BOOL ProbePostKey(NSView *view, NSEventType type, unsigned short keyCode, NSString *characters) {
  NSEvent *event = ProbeKeyEvent(view, type, keyCode, characters);
  if (!event) return NO;
  BOOL held = gProbeKeepHidden;
  gProbeHiddenWindow = view.window;
  gProbeKeepHidden = YES;
  @try {
    [view keyEvent:event];
  } @finally {
    if (!held) {
      gProbeKeepHidden = NO;
      ProbeHidePageWindow(view.window);
    }
  }
  return YES;
}

static id ProbeJSONValue(NSString *json) {
  if (![json isKindOfClass:NSString.class] || !json.length) return nil;
  NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
  return data ? [NSJSONSerialization JSONObjectWithData:data
      options:NSJSONReadingFragmentsAllowed error:nil] : nil;
}

static NSString *ProbeJSONLiteral(id value) {
  if (!value) return nil;
  NSData *data = [NSJSONSerialization dataWithJSONObject:value
      options:NSJSONWritingFragmentsAllowed error:nil];
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

static BOOL gProbeSpinDone = NO;
static NSString *gProbeSpinJSON = nil;

static NSString *ProbeEvaluateSync(ARCShaarRuntime *runtime, NSString *tabID, NSString *script) {
  gProbeSpinDone = NO;
  gProbeSpinJSON = nil;
  [runtime evaluateInTabID:tabID script:script completion:^(NSString *json) {
    void (^store)(void) = ^{
      gProbeSpinJSON = json;
      gProbeSpinDone = YES;
    };
    if (NSThread.isMainThread) store();
    else dispatch_async(dispatch_get_main_queue(), store);
  }];
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
  while (!gProbeSpinDone && deadline.timeIntervalSinceNow > 0)
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true);
  return gProbeSpinDone ? gProbeSpinJSON : nil;
}

static NSPoint ProbeWindowPoint(NSView *view, double cssX, double cssY,
                                double viewportWidth, double viewportHeight) {
  NSRect bounds = view.bounds;
  if (viewportWidth <= 0 || viewportHeight <= 0 || bounds.size.width <= 0 || bounds.size.height <= 0)
    return NSMakePoint(NAN, NAN);
  // RenderWidgetHostViewCocoa is not flipped today. A flipped container keeps
  // CSS y growing downward, matching the page-tools hit test.
  double scaleY = bounds.size.height / viewportHeight;
  CGFloat y = view.isFlipped ? cssY * scaleY : bounds.size.height - cssY * scaleY;
  NSPoint local = NSMakePoint(cssX * bounds.size.width / viewportWidth, y);
  return [view convertPoint:local toView:nil];
}

static NSEventModifierFlags ProbeModifierFlags(NSInteger modifiers) {
  if (modifiers == 1 || (modifiers & NSEventModifierFlagOption) != 0)
    return NSEventModifierFlagOption;
  return 0;
}

static void ProbeScheduleInspectPoll(ARCShaarRuntime *runtime, NSString *tabID,
                                    NSWindow *pageWindow, NSUInteger generation, int attempt);

static BOOL ProbeInspectReceipt(NSDictionary *hit, NSDictionary **receipt) {
  if (![hit isKindOfClass:NSDictionary.class] || [hit[@"waiting"] boolValue]) return NO;
  NSArray *events = [hit[@"events"] isKindOfClass:NSArray.class] ? hit[@"events"] : nil;
  NSDictionary *context = nil;
  NSDictionary *up = nil;
  if (events) {
    for (id item in events) {
      if (![item isKindOfClass:NSDictionary.class]) continue;
      if (![item[@"trusted"] boolValue] || [item[@"button"] integerValue] != 2) continue;
      NSString *type = item[@"type"];
      if ([type isEqualToString:@"contextmenu"]) context = item;
      else if ([type isEqualToString:@"mouseup"]) up = item;
    }
  } else if ([hit[@"trusted"] boolValue] && [hit[@"button"] integerValue] == 2) {
    context = hit;
  }
  NSDictionary *chosen = context ?: up;
  if (!chosen) return NO;
  if (receipt) *receipt = chosen;
  return YES;
}

static void ProbeFinishInspect(NSDictionary *click, BOOL menu) {
  gProbeMenuArmed = NO;
  gProbeInspectFound = YES;
  NSString *type = [click[@"type"] isKindOfClass:NSString.class] ? click[@"type"] : @"";
  NSString *command = @"devtools-show-after-trusted-contextmenu";
  if (menu) command = @"context-menu-inspect";
  else if ([type isEqualToString:@"mouseup"]) command = @"devtools-show-after-trusted-mouseup";
  gProbeInspectAudit = @{
    @"trusted": @(menu || [click[@"trusted"] boolValue]),
    @"button": click[@"button"] ?: @2,
    @"tag": [click[@"tag"] isKindOfClass:NSString.class] ? click[@"tag"] : @"",
    @"command": command
  };
}

static void ProbeInspectPoll(ARCShaarRuntime *runtime, NSString *tabID, NSWindow *pageWindow,
                             NSUInteger generation, int attempt) {
  if (generation != gProbeInspectGeneration || gProbeInspectFound) return;
  ProbeHidePageWindow(pageWindow);
  if (attempt > 300) {
    gProbeMenuArmed = NO;
    NSString *raw = gProbeLastJSON.length > 400
        ? [gProbeLastJSON substringToIndex:400] : (gProbeLastJSON ?: @"nil");
    NSLog(@"Inspect probe gave up: click=%@ menu=%d opened=%d tools=%d visible=%d key=%d "
          "bypass=%d entries=%d widgets=%lu bounds=%@ frame=%@ point=%@ round=%@ hidden=%d "
          "windowNumber=%ld ordered=%d superview=%d ignore=%d mouse=%d json=%@",
          gProbeInspectClick, gProbeMenuInvoked, gProbeInspectOpened,
          [runtime devToolsViewForTabID:tabID] != nil, pageWindow.isVisible, pageWindow.isKeyWindow,
          gProbeIgnoreBypass, gProbeMouseEntries, (unsigned long)gProbeWidgetCount,
          NSStringFromRect(gProbeWidgetBounds), NSStringFromRect(gProbeWidgetFrame),
          NSStringFromPoint(gProbeWidgetPoint), NSStringFromPoint(gProbeRoundTrip),
          gProbeWidgetWasHidden, (long)gProbeWindowNumber, gProbeOrderedOnce, gProbeContentSuperview,
          gOrigShouldIgnore != nil, gOrigMouseEvent != nil, raw);
    return;
  }
  [runtime evaluateInTabID:tabID script:@"(()=>window.__shaarInspectProbe||{waiting:true})()"
      completion:^(NSString *json) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (generation != gProbeInspectGeneration || gProbeInspectFound) return;
      if (json.length) gProbeLastJSON = json;
      NSDictionary *hit = [ProbeJSONValue(json) isKindOfClass:NSDictionary.class]
          ? ProbeJSONValue(json) : nil;
      NSDictionary *receipt = nil;
      if (ProbeInspectReceipt(hit, &receipt))
        gProbeInspectClick = receipt;
      BOOL menu = gProbeMenuInvoked;
      BOOL haveClick = gProbeInspectClick != nil;
      if (menu || (haveClick && attempt >= 15)) {
        NSView *tools = [runtime devToolsViewForTabID:tabID];
        if (!tools && !menu && !gProbeInspectOpened) {
          gProbeInspectOpened = YES;
          gProbeMenuArmed = NO;
          [runtime showDevToolsForTabID:tabID];
        }
        ProbeHidePageWindow(pageWindow);
        tools = [runtime devToolsViewForTabID:tabID];
        if (tools && pageWindow && !pageWindow.isVisible && !pageWindow.isKeyWindow) {
          ProbeFinishInspect(gProbeInspectClick, menu);
          return;
        }
      }
      ProbeScheduleInspectPoll(runtime, tabID, pageWindow, generation, attempt + 1);
    });
  }];
}

static void ProbeScheduleInspectPoll(ARCShaarRuntime *runtime, NSString *tabID,
                                    NSWindow *pageWindow, NSUInteger generation, int attempt) {
  __weak ARCShaarRuntime *weakRuntime = runtime;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC),
                 dispatch_get_main_queue(), ^{
    ARCShaarRuntime *owner = weakRuntime;
    if (!owner || generation != gProbeInspectGeneration || gProbeInspectFound) return;
    ProbeInspectPoll(owner, tabID, pageWindow, generation, attempt);
  });
}

static BOOL ProbePointerMatched(NSDictionary *hit, BOOL click, BOOL alt) {
  if (![hit isKindOfClass:NSDictionary.class] || [hit[@"waiting"] boolValue]) return NO;
  if (![hit[@"trusted"] boolValue]) return NO;
  NSString *type = hit[@"type"];
  if (click) return [type isEqualToString:@"click"] && [hit[@"button"] integerValue] == 0;
  BOOL move = [type isEqualToString:@"pointermove"] || [type isEqualToString:@"mousemove"];
  return move && (!alt || [hit[@"alt"] boolValue]);
}

static NSString *ProbePointerGeometryScript(NSString *selector, NSArray<NSString *> *frames) {
  NSString *selectorJSON = ProbeJSONLiteral(selector);
  NSString *framesJSON = ProbeJSONLiteral(frames ?: @[]);
  if (!selectorJSON || !framesJSON) return nil;
  return [NSString stringWithFormat:@"(()=>{const selector=%@;const frames=%@;let doc=document;"
      "for(const sel of frames){const frame=doc.querySelector(sel);if(!frame||!frame.contentDocument)return false;"
      "doc=frame.contentDocument;}const node=doc.querySelector(selector);if(!node)return false;"
      // The posted click uses this center, so a control below the fold has to move into the viewport first.
      "node.scrollIntoView({block:'center',inline:'nearest'});"
      "const r=node.getBoundingClientRect();let x=r.x+r.width/2,y=r.y+r.height/2;"
      "for(let win=node.ownerDocument.defaultView;win&&win!==window;){const f=win.frameElement;if(!f)break;"
      "const b=f.getBoundingClientRect();const sx=b.width/(f.offsetWidth||b.width||1);"
      "const sy=b.height/(f.offsetHeight||b.height||1);"
      "x=b.left+(x+f.clientLeft)*sx;y=b.top+(y+f.clientTop)*sy;win=f.ownerDocument.defaultView;}"
      "if(!window.__shaarProbeInputListener){window.__shaarProbeInputListener=e=>{window.__shaarProbeInput="
      "{type:e.type,trusted:!!e.isTrusted,button:e.button,alt:!!e.altKey};};"
      "window.addEventListener('pointermove',window.__shaarProbeInputListener,true);"
      "window.addEventListener('mousemove',window.__shaarProbeInputListener,true);"
      "window.addEventListener('click',window.__shaarProbeInputListener,true);}"
      "window.__shaarProbeInput=null;return {x:x,y:y,viewportWidth:window.innerWidth,viewportHeight:window.innerHeight};})()",
      selectorJSON, framesJSON];
}

static NSString *ProbePointerFallbackScript(NSDictionary *geom, BOOL click, BOOL alt) {
  double x = [geom[@"x"] doubleValue];
  double y = [geom[@"y"] doubleValue];
  NSString *altJSON = alt ? @"true" : @"false";
  if (click) {
    return [NSString stringWithFormat:@"(()=>{const x=%f,y=%f;const t=document.elementFromPoint(x,y);if(!t)return false;"
        "t.dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true,clientX:x,clientY:y,button:0,view:window,altKey:%@}));"
        "return true;})()", x, y, altJSON];
  }
  return [NSString stringWithFormat:@"(()=>{const x=%f,y=%f;const t=document.elementFromPoint(x,y);if(!t)return false;"
      "t.dispatchEvent(new PointerEvent('pointermove',{bubbles:true,cancelable:true,clientX:x,clientY:y,button:0,pointerId:1,pointerType:'mouse',view:window,altKey:%@}));"
      "return true;})()", x, y, altJSON];
}

static void ProbePollPointer(ARCShaarRuntime *runtime, NSString *tabID, NSDictionary *geom,
                             BOOL click, BOOL alt, int attempt, void (^finish)(BOOL)) {
  if (attempt >= 8) {
    [runtime evaluateInTabID:tabID script:ProbePointerFallbackScript(geom, click, alt)
        completion:^(NSString *json) {
      dispatch_async(dispatch_get_main_queue(), ^{ finish([json isEqualToString:@"true"]); });
    }];
    return;
  }
  __weak ARCShaarRuntime *weakRuntime = runtime;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC),
                 dispatch_get_main_queue(), ^{
    ARCShaarRuntime *owner = weakRuntime;
    if (!owner) { finish(NO); return; }
    [owner evaluateInTabID:tabID script:@"(()=>window.__shaarProbeInput||{waiting:true})()"
        completion:^(NSString *json) {
      dispatch_async(dispatch_get_main_queue(), ^{
        NSDictionary *hit = [ProbeJSONValue(json) isKindOfClass:NSDictionary.class]
            ? ProbeJSONValue(json) : nil;
        if (ProbePointerMatched(hit, click, alt)) finish(YES);
        else ProbePollPointer(owner, tabID, geom, click, alt, attempt + 1, finish);
      });
    }];
  });
}

@implementation ARCChromiumRuntime (Verification)
/// Submits a DevTools frontend probe for a selected tab this process owns.
- (void)submitProbeDevToolsFrontendOperation:(shaar_operation)operation tabID:(NSString *)tabID
                                     payload:(NSDictionary *)payload
                                  completion:(void (^)(NSDictionary *))completion {
  if (![self isKindOfClass:ARCShaarRuntime.class] || !ProbeCaptureAllowed()) {
    completion(nil);
    return;
  }
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  NSString *profileID = [runtime shaarDevToolsProfileIDForTabID:tabID];
  NSString *windowID = [runtime windowIDForTabID:tabID];
  if (![runtime shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]) {
    completion(nil);
    return;
  }
  if (![runtime shaarDevToolsSubmit:operation tabID:tabID profileID:profileID
                          windowID:windowID payload:payload
                        completion:^(NSDictionary *reply, NSError *error) {
                          if (error) NSLog(@"Shaar DevTools frontend probe failed: %@",
                                           error.localizedDescription);
                          completion(error ? nil : reply);
                        }]) completion(nil);
}
- (void)evaluateProbeDevToolsFrontendForTabID:(NSString *)tabID script:(NSString *)script
                                   completion:(void (^)(NSString *))completion {
  if (!completion) return;
  if (!ARCProbePopupExpression(script)) {
    completion(nil);
    return;
  }
  [self submitProbeDevToolsFrontendOperation:SHAAR_OP_PROBE_DEVTOOLS_FRONTEND_EVALUATE
                                       tabID:tabID
                                     payload:@{@"schemaVersion": @1, @"expression": script}
                                  completion:^(NSDictionary *reply) {
                                    completion(reply ? ARCProbeEvaluationJSON(reply) : nil);
                                  }];
}
- (void)captureProbeDevToolsFrontendForTabID:(NSString *)tabID
                                  completion:(void (^)(NSData *))completion {
  if (!completion) return;
  [self submitProbeDevToolsFrontendOperation:SHAAR_OP_PROBE_DEVTOOLS_FRONTEND_CAPTURE
                                       tabID:tabID
                                     payload:@{@"schemaVersion": @1}
                                  completion:^(NSDictionary *reply) {
                                    completion(reply ? ARCProbePNGFromDevToolsResult(reply) : nil);
                                  }];
}
- (void)probeDevToolsUIOpenForTabID:(NSString *)tabID
                         completion:(void (^)(NSNumber *))completion {
  if (!completion) return;
  void (^finish)(NSNumber *) = ^(NSNumber *open) {
    if (NSThread.isMainThread) completion(open);
    else dispatch_async(dispatch_get_main_queue(), ^{ completion(open); });
  };
  if (![self isKindOfClass:ARCShaarRuntime.class] || !ProbeCaptureAllowed()) {
    finish(nil);
    return;
  }
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  NSString *profileID = [runtime shaarDevToolsProfileIDForTabID:tabID];
  NSString *windowID = [runtime windowIDForTabID:tabID];
  [runtime shaarDevToolsSubmit:SHAAR_OP_DEVTOOLS_UI_STATE tabID:tabID
                     profileID:profileID windowID:windowID
                       payload:@{@"schemaVersion": @1}
                    completion:^(NSDictionary *reply, NSError *error) {
                      NSNumber *open = [reply[@"open"] isKindOfClass:NSNumber.class]
                        ? reply[@"open"] : nil;
                      finish(error ? nil : open);
                    }];
}
- (void)probeSetRendererMetricsVisible:(BOOL)visible forTabID:(NSString *)tabID {
  if (![self isKindOfClass:ARCShaarRuntime.class] || !ProbeCaptureAllowed() || !tabID.length ||
      !NSThread.isMainThread) {
    return;
  }
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  NSView *page = [runtime viewForTabID:tabID];
  NSWindow *window = page.window;
  if (!window) return;
  // Ending a hold must still restore a window this probe ordered off-screen.
  if (visible && !ProbeTrustedInputSurfaceAllowed(page)) return;
  ProbeInstallInputSwizzles();
  if (!visible) {
    ProbeEndHiddenInput(window);
    return;
  }
  ProbeBeginHiddenInput(window);
  // A previous click can leave a window device, and the normal order then
  // no-ops. Park and order anyway so the renderer is shown off-screen.
  if (window.alphaValue != 0 || window.windowNumber < 0) {
    if (!gProbeDidOrder) {
      gProbeSavedFrame = window.frame;
      gProbeSavedAlpha = window.alphaValue;
      gProbeDidOrder = YES;
      gProbeOrderedOnce = YES;
    }
    NSRect offscreen = window.frame;
    offscreen.origin = NSMakePoint(-20000, -20000);
    window.alphaValue = 0;
    [window setFrame:offscreen display:NO];
    ((void (*)(id, SEL, NSWindowOrderingMode, NSInteger))gOrigOrderWindow)(
        window, @selector(orderWindow:relativeTo:), NSWindowAbove, 0);
    gProbeWindowNumber = window.windowNumber;
    ProbeSetRendererVisible(window, YES);
    ProbeSpin(0.05);
  }
}
- (void)probeShowRendererMetricsAgainForTabID:(NSString *)tabID {
  if (![self isKindOfClass:ARCShaarRuntime.class] || !ProbeCaptureAllowed() || !tabID.length ||
      !NSThread.isMainThread) {
    return;
  }
  ProbeShowHeldWindowAgain([(ARCShaarRuntime *)self viewForTabID:tabID].window);
}
- (void)inspectorProbePointerInTabID:(NSString *)tabID selector:(NSString *)selector
                            frames:(NSArray<NSString *> *)frames click:(BOOL)click modifiers:(NSInteger)modifiers
                        completion:(void (^)(BOOL))completion {
  if (!completion) return;
  void (^finish)(BOOL) = ^(BOOL accepted) {
    if (NSThread.isMainThread) completion(accepted);
    else dispatch_async(dispatch_get_main_queue(), ^{ completion(accepted); });
  };
  if (![self isKindOfClass:ARCShaarRuntime.class] || !ProbeCaptureAllowed() || !selector.length ||
      !NSThread.isMainThread) {
    finish(NO);
    return;
  }
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  NSView *page = [runtime viewForTabID:tabID];
  NSView *widget = ProbeRenderWidget(page, 0);
  if (!widget || !ProbeTrustedInputSurfaceAllowed(page)) {
    finish(NO);
    return;
  }
  ProbeInstallInputSwizzles();
  NSString *script = ProbePointerGeometryScript(selector, frames);
  if (!script) { finish(NO); return; }
  BOOL alt = ProbeModifierFlags(modifiers) == NSEventModifierFlagOption;
  __block BOOL finished = NO;
  void (^finishOnce)(BOOL) = ^(BOOL accepted) {
    if (finished) return;
    finished = YES;
    finish(accepted);
  };
  [runtime evaluateInTabID:tabID script:script completion:^(NSString *json) {
    dispatch_async(dispatch_get_main_queue(), ^{
      NSDictionary *geom = [ProbeJSONValue(json) isKindOfClass:NSDictionary.class]
          ? ProbeJSONValue(json) : nil;
      double viewportWidth = [geom[@"viewportWidth"] doubleValue];
      double viewportHeight = [geom[@"viewportHeight"] doubleValue];
      NSPoint location = ProbeWindowPoint(widget, [geom[@"x"] doubleValue], [geom[@"y"] doubleValue],
                                          viewportWidth, viewportHeight);
      if (!geom || !std::isfinite(location.x) || !std::isfinite(location.y)) {
        finishOnce(NO);
        return;
      }
      NSEventModifierFlags flags = ProbeModifierFlags(modifiers);
      gProbeHoldVisible = YES;
      gProbeWidget = widget;
      @try {
        ProbeBeginHiddenInput(widget.window);
        if (click) {
          ProbePostMouse(widget, NSEventTypeLeftMouseDown, location, flags, 1);
          ProbePostMouse(widget, NSEventTypeLeftMouseUp, location, flags, 1);
        } else {
          ProbePostMouse(widget, NSEventTypeMouseMoved, location, flags, 0);
        }
      } @finally {
        ProbeEndHiddenInput(widget.window);
      }
      ProbePollPointer(runtime, tabID, geom, click, alt, 0, finishOnce);
    });
  }];
}
- (void)inspectorProbeKeyInTabID:(NSString *)tabID key:(NSString *)key
                    completion:(void (^)(BOOL))completion {
  if (!completion) return;
  void (^finish)(BOOL) = ^(BOOL accepted) {
    if (NSThread.isMainThread) completion(accepted);
    else dispatch_async(dispatch_get_main_queue(), ^{ completion(accepted); });
  };
  if (![self isKindOfClass:ARCShaarRuntime.class] || !ProbeCaptureAllowed() || !NSThread.isMainThread) {
    finish(NO);
    return;
  }
  unsigned short keyCode = 0;
  NSString *characters = nil;
  if ([key isEqualToString:@"ArrowUp"]) { keyCode = 126; characters = @"\uF700"; }
  else if ([key isEqualToString:@"ArrowDown"]) { keyCode = 125; characters = @"\uF701"; }
  else if ([key isEqualToString:@"ArrowLeft"]) { keyCode = 123; characters = @"\uF702"; }
  else if ([key isEqualToString:@"ArrowRight"]) { keyCode = 124; characters = @"\uF703"; }
  else if ([key isEqualToString:@"Escape"]) { keyCode = 53; characters = @"\u001b"; }
  else { finish(NO); return; }
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  NSView *widget = ProbeRenderWidget([runtime viewForTabID:tabID], 0);
  if (!widget || !ProbeTrustedInputSurfaceAllowed(widget)) { finish(NO); return; }
  ProbeInstallInputSwizzles();
  gProbeWidget = widget;
  BOOL down = NO, up = NO;
  @try {
    ProbeBeginHiddenInput(widget.window);
    down = ProbePostKey(widget, NSEventTypeKeyDown, keyCode, characters);
    up = ProbePostKey(widget, NSEventTypeKeyUp, keyCode, characters);
  } @finally {
    ProbeEndHiddenInput(widget.window);
  }
  finish(down && up);
}
- (BOOL)inspectProbeElementInTabID:(NSString *)tabID {
  gProbeInspectGeneration += 1;
  gProbeInspectFound = NO;
  gProbeInspectAudit = nil;
  gProbeInspectClick = nil;
  gProbeMenuInvoked = NO;
  gProbeInspectOpened = NO;
  gProbeMenuArmed = NO;
  gProbeIgnoreBypass = 0;
  gProbeMouseEntries = 0;
  gProbeLastJSON = nil;
  gProbeWidgetCount = 0;
  if (!NSThread.isMainThread || ![self isKindOfClass:ARCShaarRuntime.class] || !ProbeCaptureAllowed())
    return NO;
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  NSView *page = [runtime viewForTabID:tabID];
  NSView *widget = ProbeRenderWidget(page, 0);
  if (!widget || !ProbeTrustedInputSurfaceAllowed(page)) return NO;
  ProbeInstallInputSwizzles();
  NSString *installed = ProbeEvaluateSync(runtime, tabID,
      @"(()=>{window.__shaarInspectProbe={events:[]};if(!window.__shaarInspectProbeListener){"
      "window.__shaarInspectProbeListener=e=>{const probe=window.__shaarInspectProbe||"
      "(window.__shaarInspectProbe={events:[]});const list=probe.events;if(list.length<16)"
      "list.push({type:e.type,trusted:!!e.isTrusted,button:e.button,"
      "tag:(e.target&&e.target.tagName)||'',id:(e.target&&e.target.id)||''});};"
      "for(const type of ['mousedown','pointerdown','mouseup','pointerup','contextmenu'])"
      "window.addEventListener(type,window.__shaarInspectProbeListener,true);}return true;})()");
  if (![installed isEqualToString:@"true"]) return NO;
  gProbeWidgetBounds = widget.bounds;
  gProbeWidgetFrame = widget.frame;
  gProbeWidgetWasHidden = widget.isHidden;
  gProbeWindowNumber = widget.window.windowNumber;
  gProbeContentSuperview = widget.window.contentView.superview != nil;
  NSPoint center = [widget convertPoint:NSMakePoint(NSMidX(widget.bounds), NSMidY(widget.bounds))
                                  toView:nil];
  gProbeWidgetPoint = center;
  gProbeRoundTrip = [widget convertPoint:center fromView:nil];
  gProbeMenuArmed = YES;
  BOOL posted = ProbePostInspectGesture(widget, center);
  ProbeHidePageWindow(page.window);
  if (!posted) {
    gProbeMenuArmed = NO;
    return NO;
  }
  ProbeScheduleInspectPoll(runtime, tabID, page.window, gProbeInspectGeneration, 0);
  return YES;
}
- (BOOL)probeInspectFound { return gProbeInspectFound; }
- (NSDictionary *)probeInspectAudit { return gProbeInspectAudit; }
- (NSDictionary *)probeExternalAppLaunchAuditForURL:(NSString *)url {
  if (!ProbeCaptureAllowed() || ![url isKindOfClass:NSString.class]) return nil;
  auto launches = reinterpret_cast<const char* (*)()>(
      dlsym(RTLD_DEFAULT, "shaar_external_app_probe_launches_json"));
  if (!launches) return nil;
  const char *json = launches();
  if (!json || std::strlen(json) > 65536) return nil;
  NSData *data = [NSData dataWithBytes:json length:std::strlen(json)];
  id entries = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
  NSUInteger index = [arguments indexOfObject:@"--probe-data-dir"];
  if (index == NSNotFound || index + 1 >= arguments.count) return nil;
  NSURL *root = [NSURL fileURLWithPath:arguments[index + 1]];
  return ARCProbeExternalAppLaunchAuditForTesting(url, entries, root, YES);
}
- (void)captureProbeTabID:(NSString *)tabID completion:(void (^)(NSData *))completion {
  if (![self isKindOfClass:ARCShaarRuntime.class] || !ProbeCaptureAllowed()) {
    completion(nil);
    return;
  }
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  NSString *profileID = [runtime shaarDevToolsProfileIDForTabID:tabID];
  NSString *windowID = [runtime windowIDForTabID:tabID];
  if (![runtime shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]) {
    completion(nil);
    return;
  }
  __weak ARCShaarRuntime *weakRuntime = runtime;
  [runtime shaarDevToolsSubmit:SHAAR_OP_PROBE_CAPTURE_TAB tabID:tabID
                    profileID:profileID windowID:windowID
                      payload:@{@"schemaVersion": @1}
                   completion:^(NSDictionary *reply, NSError *error) {
    ARCShaarRuntime *owner = weakRuntime;
    if (error || !owner || !ProbeCaptureAllowed() ||
        ![owner shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]) {
      if (error) NSLog(@"Shaar normal renderer capture failed: %@", error.localizedDescription);
      completion(nil);
      return;
    }
    NSData *png = ARCProbePNGFromDevToolsResult(reply);
    if (!png) NSLog(@"Shaar normal renderer capture returned no PNG: %@", reply);
    completion(png);
  }];
}
- (void)captureMarketingProbeTabID:(NSString *)tabID completion:(void (^)(NSData *))completion { completion(nil); }
- (void)playPrivateProbeVideoInTabID:(NSString *)tabID
                          completion:(void (^)(BOOL))completion {
  if (!ProbeCaptureAllowed() || ![self isKindOfClass:ARCShaarRuntime.class]) {
    completion(NO);
    return;
  }
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  NSDictionary *tab = PrivateTab(runtime, tabID);
  NSString *windowID = tab[@"windowID"];
  NSString *contextID = tab[@"contextID"];
  if (!tab || ![runtime privateTabOwned:tabID windowID:windowID contextID:contextID]) {
    completion(NO);
    return;
  }
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.private_session = static_cast<shaar_private_session *>(
      [PrivateContext(runtime, contextID)[@"session"] pointerValue]);
  auto *window = static_cast<shaar_window *>([PrivateWindow(runtime, windowID)[@"handle"] pointerValue]);
  auto *handle = static_cast<shaar_tab *>([tab[@"handle"] pointerValue]);
  BOOL submitted = ARCPrivateShaarSubmit(runtime, scope, window, handle,
      SHAAR_OP_PROBE_MEDIA_GESTURE, @{@"schemaVersion": @1, @"action": @"play", @"elementID": @"video"},
      ^(NSDictionary *reply) { completion([reply[@"started"] isEqual:@YES]); });
  if (!submitted) completion(NO);
}
- (void)evaluatePrivateProbeTabID:(NSString *)tabID script:(NSString *)script
        probeVisibleForRenderer:(BOOL)probeVisibleForRenderer
                       completion:(void (^)(NSString *))completion {
  if (![self isKindOfClass:ARCShaarRuntime.class] || !script.length) { completion(nil); return; }
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  NSDictionary *state = ARCPrivateShaarState(runtime);
  NSDictionary *tab = state[@"tabs"][tabID];
  NSString *contextID = tab[@"contextID"];
  NSString *windowID = tab[@"windowID"];
  NSMutableDictionary *context = state[@"contexts"][contextID];
  NSDictionary *window = state[@"windows"][windowID];
  if (![runtime privateTabOwned:tabID windowID:windowID contextID:contextID] ||
      !context || !window) { completion(nil); return; }
  if (probeVisibleForRenderer) {
    NSURLComponents *url = [NSURLComponents componentsWithString:tab[@"url"] ?: @""];
    NSWindow *native = [runtime windowForPrivateWindowID:windowID contextID:contextID];
    if (!ProbeCaptureAllowed() || ![window[@"selectedTabID"] isEqual:tabID] ||
        ![url.scheme isEqual:@"http"] || ![url.host isEqual:@"127.0.0.1"] ||
        !native || native.isVisible) { completion(nil); return; }
  }
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.private_session = (shaar_private_session *)
      ((NSValue *)context[@"session"]).pointerValue;
  shaar_window *nativeWindow = (shaar_window *)
      ((NSValue *)window[@"handle"]).pointerValue;
  shaar_tab *nativeTab = (shaar_tab *)((NSValue *)tab[@"handle"]).pointerValue;
  NSDictionary *payload = ARCProbePrivateEvaluationPayload(script, probeVisibleForRenderer);
  BOOL submitted = ARCPrivateShaarSubmit(runtime, scope, nativeWindow, nativeTab,
      SHAAR_OP_DEVTOOLS_CALL, payload, ^(NSDictionary *reply) {
    NSString *value = ARCProbePrivateEvaluationJSON(reply);
    context[@"probeEvaluationError"] = value ? @"" : [reply description];
    if (!value) NSLog(@"Private privacy evaluation failed: %@", reply);
    completion(value);
  });
  if (!submitted) {
    context[@"probeEvaluationError"] = @"Shaar rejected scoped Runtime.evaluate.";
    completion(nil);
  }
}
- (void)evaluatePrivateProbeTabID:(NSString *)tabID script:(NSString *)script
                       completion:(void (^)(NSString *))completion {
  [self evaluatePrivateProbeTabID:tabID script:script probeVisibleForRenderer:NO
                      completion:completion];
}
- (void)evaluatePrivatePermissionProbeTabID:(NSString *)tabID script:(NSString *)script
                                completion:(void (^)(NSString *))completion {
  [self evaluatePrivateProbeTabID:tabID script:script probeVisibleForRenderer:YES
                      completion:completion];
}
- (NSDictionary *)privatePrivacyPreferencesForContextID:(NSString *)contextID {
  if (![self isKindOfClass:ARCShaarRuntime.class] || !ProbeCaptureAllowed()) return nil;
  auto policy = reinterpret_cast<decltype(&shaar_private_session_privacy_status)>(
      dlsym(RTLD_DEFAULT, "shaar_private_session_privacy_status"));
  auto cookie = reinterpret_cast<decltype(&shaar_private_session_cookie_setting)>(
      dlsym(RTLD_DEFAULT, "shaar_private_session_cookie_setting"));
  NSDictionary *context = PrivateContext((ARCShaarRuntime *)self, contextID);
  shaar_private_session *session = (shaar_private_session *)[context[@"session"] pointerValue];
  if (!policy || !cookie || !session) return nil;
  char buffer[4096] = {};
  shaar_error error = ARCPrivateShaarEmptyError();
  if (policy(session, buffer, sizeof(buffer), &error) != SHAAR_OK) return nil;
  const char *end = static_cast<const char *>(memchr(buffer, '\0', sizeof(buffer)));
  NSData *data = end ? [NSData dataWithBytes:buffer length:end - buffer] : nil;
  NSDictionary *status = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
  if (![status isKindOfClass:NSDictionary.class]) return nil;
  int allowed = 0;
  error = ARCPrivateShaarEmptyError();
  shaar_error_code wildcardStatus = cookie(session, {"*", 1}, 1, 1, &allowed, &error);
  return ARCProbePrivatePrivacyPreferences(status, wildcardStatus);
}
- (void)evaluatePrivacyProbeTabID:(NSString *)tabID script:(NSString *)script
                          completion:(void (^)(NSString *))completion {
  if (![self isKindOfClass:ARCShaarRuntime.class] || !script.length) {
    completion(nil);
    return;
  }
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  if (ARCPrivateShaarState(runtime)[@"tabs"][tabID]) {
    [runtime evaluatePrivateProbeTabID:tabID script:script completion:completion];
    return;
  }
  NSString *profileID = [runtime shaarDevToolsProfileIDForTabID:tabID];
  NSString *windowID = [runtime windowIDForTabID:tabID];
  if (![runtime shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]) {
    completion(nil);
    return;
  }
  [runtime shaarDevToolsCall:@"Runtime.evaluate"
                    params:ARCProbePrivacyEvaluationParameters(script)
                capability:SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER tabID:tabID
                 profileID:profileID windowID:windowID
                completion:^(NSDictionary *reply, NSError *error) {
    if (error) {
      NSLog(@"Normal privacy evaluation failed: %@", error);
      completion(nil);
      return;
    }
    NSString *value = ARCProbePrivateEvaluationJSON(
        @{@"schemaVersion": @1, @"result": reply ?: @{}});
    if (!value) NSLog(@"Normal privacy evaluation returned no value: %@", reply);
    completion(value);
  }];
}
- (BOOL)attemptCancelledPrivateProbeCloseID:(NSString *)windowID {
  if (![self isKindOfClass:ARCShaarRuntime.class] || !windowID.length) return NO;
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  NSMutableDictionary *state = ARCPrivateShaarState(runtime);
  NSMutableDictionary *entry = state[@"windows"][windowID];
  if (![entry isKindOfClass:NSMutableDictionary.class] || [entry[@"closing"] boolValue]) return NO;
  NSString *contextID = entry[@"contextID"];
  NSWindow *window = [runtime windowForPrivateWindowID:windowID contextID:contextID];
  if (!window) return NO;
  ARCPrivateProbeCloseCanceller *canceller = [ARCPrivateProbeCloseCanceller new];
  id<NSWindowDelegate> previous = window.delegate;
  window.delegate = canceller;
  [window performClose:nil];
  if (window.delegate == canceller) window.delegate = previous;
  NSString *tabID = [entry[@"tabs"] anyObject];
  NSDictionary *tab = state[@"tabs"][tabID];
  return state[@"windows"][windowID] == entry && ![entry[@"closing"] boolValue] &&
      [tab isKindOfClass:NSDictionary.class] && ![tab[@"closing"] boolValue];
}
- (NSDictionary *)privateProbeAuditForContextID:(NSString *)contextID {
  if (![self isKindOfClass:ARCShaarRuntime.class]) return nil;
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  NSDictionary *state = ARCPrivateShaarState(runtime);
  NSDictionary *context = state[@"contexts"][contextID];
  if (!context) return nil;
  NSArray<NSString *> *windowIDs = [context[@"windows"] allObjects];
  BOOL allWindowsAlive = YES;
  BOOL allWindowsHidden = YES;
  BOOL allSelectedViewsAttached = YES;
  BOOL allLive = YES, allPrivate = YES, allDisplayed = YES;
  NSUInteger pendingCount = 0;
  NSUInteger selectedViewCount = 0;
  for (NSString *windowID in windowIDs) {
    NSDictionary *entry = state[@"windows"][windowID];
    NSString *selectedID = entry[@"selectedTabID"];
    NSWindow *window = [runtime windowForPrivateWindowID:windowID contextID:contextID];
    NSView *host = [runtime hostViewForPrivateWindowID:windowID contextID:contextID];
    NSView *selected = selectedID
        ? [runtime viewForPrivateTabID:selectedID windowID:windowID contextID:contextID] : nil;
    BOOL attached = selected && host && window &&
        [selected isDescendantOf:host] && selected.window == window;
    allWindowsAlive &= window != nil;
    allWindowsHidden &= window != nil && !window.isVisible;
    allSelectedViewsAttached &= attached;
    if (attached) ++selectedViewCount;
    pendingCount += [entry[@"closing"] boolValue] ? 1 : 0;
    shaar_tab_probe_state selectedState = {};
    BOOL selectedReady = PrivateTabState(runtime, selectedID, windowID, contextID,
                                         &selectedState);
    allDisplayed &= selectedReady && selectedState.selected_native_tab &&
                    selectedState.displayed_native_web_contents &&
                    selectedState.scope_owns_tab;
  }
  NSUInteger tabCount = 0;
  BOOL allTabsLoaded = YES;
  BOOL allTabsLoopback = YES;
  BOOL anyTabLoading = NO;
  BOOL allBackgroundViewsDetached = YES;
  NSMutableArray *documentStates = [NSMutableArray array];
  for (NSString *tabID in state[@"tabs"]) {
    NSDictionary *tab = state[@"tabs"][tabID];
    if (![tab[@"contextID"] isEqualToString:contextID]) continue;
    ++tabCount;
    shaar_tab_probe_state nativeState = {};
    BOOL nativeReady = PrivateTabState(runtime, tabID, tab[@"windowID"], contextID,
                                       &nativeState);
    allLive &= nativeReady && nativeState.live_web_contents;
    allPrivate &= nativeReady && nativeState.context_is_private &&
                  nativeState.scope_owns_tab;
    NSString *url = tab[@"url"];
    NSString *requestedURL = tab[@"requestedURL"];
    BOOL loading = [tab[@"loading"] boolValue];
    BOOL loaded = url.length && [url isEqualToString:requestedURL] && !loading;
    NSURLComponents *parts = [NSURLComponents componentsWithString:url];
    BOOL loopback = [parts.scheme isEqualToString:@"http"] &&
        [parts.host isEqualToString:@"127.0.0.1"];
    NSView *nativeView = [runtime viewForPrivateTabID:tabID
        windowID:tab[@"windowID"] contextID:contextID];
    NSWindow *nativeWindow = [runtime windowForPrivateWindowID:tab[@"windowID"]
        contextID:contextID];
    [documentStates addObject:@{@"tabID": tabID, @"url": url ?: @"", @"requestedURL": requestedURL ?: @"",
        @"loading": @(loading), @"phase": tab[@"navigationPhase"] ?: @"unknown",
        @"nativeStateSupported": @(nativeReady),
        @"selectedNativeTab": @(nativeReady && nativeState.selected_native_tab),
        @"displayedNativeWebContents": @(nativeReady && nativeState.displayed_native_web_contents),
        @"nativeViewHierarchy": ProbeViewHierarchy(nativeView, nativeWindow),
        @"failure": tab[@"navigationFailure"] ?: [NSNull null]}];
    allTabsLoaded &= loaded;
    allTabsLoopback &= loopback;
    anyTabLoading |= loading;
    NSString *windowID = tab[@"windowID"];
    NSDictionary *window = state[@"windows"][windowID];
    if (![window[@"selectedTabID"] isEqualToString:tabID]) {
      NSView *view = [runtime viewForPrivateTabID:tabID
          windowID:windowID contextID:contextID];
      NSView *host = [runtime hostViewForPrivateWindowID:windowID contextID:contextID];
      allBackgroundViewsDetached &= view && host && ![view isDescendantOf:host];
    }
  }
  NSString *sourceID = context[@"sourceProfileID"];
  shaar_profile *sourceProfile = [runtime privateProfileHandleForID:sourceID];
  BOOL profileAlive = sourceProfile != nullptr;
  // One source profile owns the shared private session. Pending contexts have no tabs yet.
  BOOL sessionLive = context[@"session"] != nil;
  BOOL contextIsPrivate = sessionLive && (tabCount == 0 || allPrivate);
  NSString *profileToken = sourceProfile
      ? [NSString stringWithFormat:@"%p", sourceProfile] : @"";
  NSDictionary *audit = @{@"sourceIsRegular": @(profileAlive),
      @"contextIsPrivate": @(contextIsPrivate),
      @"profileToken": profileToken,
      @"contextDistinct": @(![contextID isEqual:sourceID]),
      @"profileAlive": @(profileAlive),
      @"sourceLeaseOwnsContext": @(context[@"session"] != nil),
      @"windowCount": @(windowIDs.count), @"tabCount": @(tabCount),
      @"allTabsLoaded": @(tabCount > 0 && allTabsLoaded),
      @"allTabsAuthoredLoopbackURL": @(tabCount > 0 && allTabsLoopback),
      @"anyTabLoading": @(anyTabLoading),
      @"allWindowsNativeWindowsAlive": @(allWindowsAlive),
      @"allWindowsHidden": @(allWindowsHidden),
      @"allTabsInNativeProfileBrowser": @(tabCount > 0 && allLive && allPrivate),
      @"allTabsAttachedToHostView": @(allSelectedViewsAttached),
      @"allTabsDetachedFromHostView": @(allBackgroundViewsDetached),
      @"allWindowsUsePrivateActiveProfile": @(windowIDs.count > 0 && allPrivate && allDisplayed),
      @"allWindowsDisplayOwnedWebContents": @(allDisplayed),
      @"allWindowsSelectOwnedWebContents": @(allDisplayed),
      @"visibleNativeViewportCount": @(selectedViewCount),
      @"pendingWindowCount": @(pendingCount),
      @"pendingReleaseRejected": @(windowIDs.count > 0),
      @"documentStates": documentStates,
      @"probeEvaluationError": context[@"probeEvaluationError"] ?: @""};
  NSString *cancelResult = context[@"privateQuitDialogCancelResult"];
  NSMutableDictionary *withCancelResult = [audit mutableCopy];
  if ([cancelResult isKindOfClass:NSString.class])
    withCancelResult[@"privateQuitDialogCancelResult"] = cancelResult;
  NSString *prepareResult = context[@"privateQuitPreparationResult"];
  if ([prepareResult isKindOfClass:NSString.class])
    withCancelResult[@"privateQuitPreparationResult"] = prepareResult;
  return withCancelResult;
}
- (BOOL)privateProbeCaptureIsReadyForTabID:(NSString *)tabID windowID:(NSString *)windowID
                              contextID:(NSString *)contextID {
  if (![self isKindOfClass:ARCShaarRuntime.class]) return NO;
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  shaar_tab_probe_state state = {};
  NSView *view = [runtime viewForPrivateTabID:tabID windowID:windowID
                                  contextID:contextID];
  return PrivateTabState(runtime, tabID, windowID, contextID, &state) &&
         state.live_web_contents && state.selected_native_tab &&
         state.displayed_native_web_contents && state.context_is_private &&
         state.scope_owns_tab &&
         view.bounds.size.width > 100 && view.bounds.size.height > 100;
}
- (void)capturePrivateProbeTabID:(NSString *)tabID windowID:(NSString *)windowID
                       contextID:(NSString *)contextID
                      completion:(void (^)(NSData *, NSString *))completion {
  if (![self isKindOfClass:ARCShaarRuntime.class] || !ProbeCaptureAllowed()) {
    completion(nil, @"Private capture requires an owned verification probe.");
    return;
  }
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  if (![runtime privateTabOwned:tabID windowID:windowID contextID:contextID]) {
    completion(nil, @"Private capture target is no longer owned.");
    return;
  }
  __weak ARCShaarRuntime *weakRuntime = runtime;
  NSDictionary *state = ARCPrivateShaarState(runtime);
  NSDictionary *context = state[@"contexts"][contextID];
  NSDictionary *window = state[@"windows"][windowID];
  NSDictionary *tab = state[@"tabs"][tabID];
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.private_session = static_cast<shaar_private_session *>(
      [context[@"session"] pointerValue]);
  auto *windowHandle = static_cast<shaar_window *>([window[@"handle"] pointerValue]);
  auto *tabHandle = static_cast<shaar_tab *>([tab[@"handle"] pointerValue]);
  BOOL submitted = ARCPrivateShaarSubmit(runtime, scope, windowHandle, tabHandle,
      SHAAR_OP_PROBE_CAPTURE_TAB, @{@"schemaVersion": @1}, ^(NSDictionary *envelope) {
    ARCShaarRuntime *owner = weakRuntime;
    if (!owner || !ProbeCaptureAllowed() ||
        ![owner privateTabOwned:tabID windowID:windowID contextID:contextID]) {
      completion(nil, @"Private capture target changed.");
      return;
    }
    NSDictionary *reply = [envelope[@"result"] isKindOfClass:NSDictionary.class]
        ? envelope[@"result"] : nil;
    NSData *png = ARCProbePNGFromDevToolsResult(reply);
    completion(png, png ? nil : @"Private renderer returned no PNG capture.");
  });
  if (!submitted) completion(nil, @"Private capture request was rejected.");
}
- (NSDictionary *)normalProbeSelectionAuditForTabID:(NSString *)tabID {
  if (![self isKindOfClass:ARCShaarRuntime.class]) return @{@"supported": @NO};
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  NSString *windowID = [runtime windowIDForTabID:tabID];
  NSView *view = [runtime viewForTabID:tabID];
  NSView *host = windowID ? [runtime hostViewForWindowID:windowID] : nil;
  NSWindow *window = windowID ? [runtime windowForID:windowID] : nil;
  NSString *profileID = ProbeTable(runtime, "_shaarTabProfiles")[tabID];
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = profileID ? (shaar_profile *)[
      ProbeTable(runtime, "_shaarProfiles")[profileID] pointerValue] : nullptr;
  shaar_tab_probe_state state = {};
  BOOL supported = windowID && scope.profile && NativeProbeState(runtime, scope,
      (shaar_window *)[ProbeTable(runtime, "_shaarWindows")[windowID] pointerValue],
      (shaar_tab *)[ProbeTable(runtime, "_shaarTabs")[tabID] pointerValue], &state);
  NSDictionary *attachment = ARCProbeNormalSelectionAudit(view, host, window);
  BOOL selected = supported && state.selected_native_tab && state.scope_owns_tab;
  BOOL displayed = supported && state.displayed_native_web_contents &&
                   state.scope_owns_tab;
  return @{@"supported": @(supported), @"liveTab": @(supported && state.live_web_contents),
           @"selectedNativeTab": @(selected),
           @"displayedNativeWebContents": @(displayed),
           @"selectedViewAttached": attachment[@"selectedViewAttached"],
           @"selectedViewVisible": attachment[@"selectedViewVisible"],
           @"hostHasWindow": attachment[@"hostHasWindow"],
           @"tabHasWindow": attachment[@"tabHasWindow"],
           @"windowAvailable": attachment[@"windowAvailable"],
           @"tabWindowMatchesHost": @(view.window == window),
           @"tabViewHidden": @(view.isHiddenOrHasHiddenAncestor),
           @"tabSuperviewClass": view.superview ? NSStringFromClass(view.superview.class) : @"none",
           @"primaryWindow": @([windowID isEqual:runtime.primaryWindowID]),
           @"selectedID": @(selected), @"activeProfile": @(selected),
           @"nativeProfileOwnsTab": @(supported && state.scope_owns_tab &&
                                         !state.context_is_private),
           @"visibleNativeViewCount": @(displayed ? 1 : 0),
           @"nativeTabToken": attachment[@"nativeTabToken"]};
}
- (NSDictionary *)privateQuitCDPHoldAuditForTabID:(NSString *)tabID { return nil; }
- (void)preparePrivateQuitCancellationProbeTabID:(NSString *)tabID
                                      completion:(void (^)(BOOL))completion { completion(NO); }
- (void)cancelPrivateQuitDialogForProbeTabID:(NSString *)tabID
                                  completion:(void (^)(BOOL))completion { completion(NO); }
- (NSString *)loadProbeExtensionAtURL:(NSURL *)url profileID:(NSString *)profileID
                                 error:(NSError **)error {
  if (error) *error = ProbeUnsupported();
  return nil;
}
- (void)evaluateProbePopupID:(NSString *)popupID script:(NSString *)script
                 completion:(void (^)(NSString *))completion { completion(nil); }
- (void)captureProbePopupID:(NSString *)popupID completion:(void (^)(NSData *))completion { completion(nil); }
- (void)evaluateProbeUserGestureInTabID:(NSString *)tabID script:(NSString *)script
                           completion:(void (^)(NSString *))completion {
  static NSString *const kAuthoredGesture =
      @"(()=>{document.getElementById('video').play();return {started:true};})()";
  static NSString *const kAuthoredClipGesture =
      @"(()=>{const c=document.getElementById('clip');c.currentTime=5;"
       "c.play().then(()=>c.requestPictureInPicture());return {opened:true};})()";
  static NSString *const kAuthoredOnboardingPopupGesture =
      @"(()=>{window.fixturePopup=window.open(window.fixturePopupURL,'_blank',"
       "'popup,width=520,height=680');return !!window.fixturePopup;})()";
  BOOL clipGesture = [script isEqualToString:kAuthoredClipGesture];
  BOOL onboardingPopupGesture = [script isEqualToString:kAuthoredOnboardingPopupGesture];
  if (![self isKindOfClass:ARCShaarRuntime.class] || !ProbeCaptureAllowed() ||
      (![script isEqualToString:kAuthoredGesture] && !clipGesture &&
       !onboardingPopupGesture)) {
    completion(nil);
    return;
  }
  ARCShaarRuntime *runtime = (ARCShaarRuntime *)self;
  NSString *profileID = [runtime shaarDevToolsProfileIDForTabID:tabID];
  NSString *windowID = [runtime windowIDForTabID:tabID];
  if (![runtime shaarDevToolsOwnsTabID:tabID profileID:profileID
                            windowID:windowID]) {
    completion(nil);
    return;
  }
  if (onboardingPopupGesture) {
    [runtime shaarDevToolsCall:@"Runtime.evaluate"
        params:@{@"expression": script, @"returnByValue": @YES, @"userGesture": @YES}
        capability:SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER tabID:tabID
        profileID:profileID windowID:windowID
        completion:^(NSDictionary *reply, NSError *error) {
          if (error) {
            NSData *data = [NSJSONSerialization dataWithJSONObject:@{
              @"error": error.localizedDescription ?: @"DevTools evaluation failed"
            } options:NSJSONWritingFragmentsAllowed error:nil];
            completion(data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil);
            return;
          }
          NSDictionary *remote = [reply[@"result"] isKindOfClass:NSDictionary.class]
              ? reply[@"result"] : nil;
          completion([remote[@"value"] boolValue] ? @"true" : nil);
        }];
    return;
  }
  BOOL submitted = [runtime shaarDevToolsSubmit:SHAAR_OP_PROBE_MEDIA_GESTURE
      tabID:tabID profileID:profileID windowID:windowID
      payload:@{@"schemaVersion": @1, @"action": clipGesture ? @"playPiP" : @"play",
                @"elementID": clipGesture ? @"clip" : @"video"}
      completion:^(NSDictionary *reply, NSError *error) {
        if (error || ![reply[clipGesture ? @"opened" : @"started"] boolValue]) {
          completion(nil);
          return;
        }
        completion(clipGesture ? @"{\"opened\":true}" : @"{\"started\":true}");
      }];
  if (!submitted) {
    completion(nil);
  }
}
- (void)clickProbePopupID:(NSString *)popupID buttonTitle:(NSString *)title
              completion:(void (^)(BOOL))completion { completion(NO); }
- (void)clickProbeElementInTabID:(NSString *)tabID elementID:(NSString *)elementID
                    completion:(void (^)(BOOL))completion { completion(NO); }
- (NSDictionary *)privateNavigationProbeAuditForTabID:(NSString *)tabID { return nil; }
- (BOOL)supportsRendererCrashProbe { return NO; }
- (BOOL)crashProbeTabID:(NSString *)tabID { return NO; }
- (NSString *)probeKeepAliveState { return nil; }
- (NSDictionary<NSString *, id> *)probePrivateRuntimeAudit { return nil; }
- (uint32_t)probeEngineABIMinor { return 0; }
@end

static const NSInteger kProbePageDisableCommand = 62;
static const void *kPrivateQuitHoldOwnersKey = &kPrivateQuitHoldOwnersKey;

BOOL ARCProbeDevToolsCommandIsUnknown(NSString *message) {
  return [message containsString:@"unknown DevTools"];
}

BOOL ARCProbeLoopbackDocumentURL(NSString *href) {
  NSURLComponents *url = [NSURLComponents componentsWithString:href ?: @""];
  if (![url.scheme.lowercaseString isEqualToString:@"http"]) return NO;
  NSString *host = url.host.lowercaseString;
  if ([host isEqualToString:@"127.0.0.1"]) return YES;
  return [host isEqualToString:@"localhost"];
}

NSString *ARCProbePrivateQuitDialogResult(BOOL ownerCurrent, NSString *dialogError) {
  if (!ownerCurrent) return @"owner-stale";
  if (!dialogError) return @"cancelled";
  NSString *lower = dialogError.lowercaseString;
  if ([lower containsString:@"dialog"] && [lower containsString:@"no"]) return @"no-dialog";
  return @"devtools-error";
}

BOOL ARCProbeNativePrepareShouldReleaseHold(BOOL runtimeAlive, BOOL replyFailed,
    BOOL prepared, BOOL stillEligible, BOOL existingOwnerIsForeign) {
  if (!runtimeAlive || !prepared) return NO;
  BOOL owns = !replyFailed && stillEligible && !existingOwnerIsForeign;
  return !owns;
}

BOOL ARCProbeNativeHoldAuditVisible(BOOL ownerCurrent, BOOL nativeHold) {
  return ownerCurrent && nativeHold;
}

BOOL ARCProbeShouldReleaseCanceledQuitHold(BOOL runtimeQuitting, BOOL ownerCurrent) {
  return !runtimeQuitting && ownerCurrent;
}

static NSMutableDictionary *PrivateQuitHoldOwners(ARCShaarRuntime *runtime) {
  if (!runtime) return nil;
  NSMutableDictionary *owners = objc_getAssociatedObject(runtime, kPrivateQuitHoldOwnersKey);
  if (!owners) {
    owners = [NSMutableDictionary dictionary];
    objc_setAssociatedObject(runtime, kPrivateQuitHoldOwnersKey, owners,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return owners;
}

static BOOL ProbeQuitHoldEventIsSafe(NSString *event) {
  static NSString *const prefix = @"arcusis-private-quit-cdp-";
  if (![event hasPrefix:prefix]) return NO;
  NSString *suffix = [event substringFromIndex:prefix.length];
  NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
      @"0123456789ABCDEFabcdef-"];
  return suffix.length == 36 &&
      [suffix rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

static NSString *ProbeQuitHoldExpression(NSString *event) {
  return [NSString stringWithFormat:
      @"(()=>{const key='%@';const holds=window.__arcusisPrivateQuitCDPHolds||"
      "(window.__arcusisPrivateQuitCDPHolds=Object.create(null));"
      "holds[key]={started:true,timedOut:false};"
      "const timer=setTimeout(()=>{holds[key].timedOut=true;delete holds[key]},30000);"
      "addEventListener(key,()=>{clearTimeout(timer);delete holds[key]},{once:true});"
      "return holds[key]})()", event];
}

static NSString *ProbeQuitHoldStateExpression(NSString *event) {
  return [NSString stringWithFormat:
      @"(()=>{const holds=window.__arcusisPrivateQuitCDPHolds;"
      "return holds&&holds['%@']||null})()", event];
}

static NSString *ProbeQuitHoldReleaseExpression(NSString *event) {
  return [NSString stringWithFormat:@"dispatchEvent(new Event('%@'))", event];
}

static NSDictionary *ProbeDevToolsPayload(NSInteger command, NSDictionary *params) {
  return @{@"schemaVersion": @1,
           @"capability": @(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER),
           @"command": @(command), @"params": params ?: @{}};
}

static NSDictionary *ProbeQuitDialogCancellationPayload(void) {
  return @{@"schemaVersion": @1,
           @"capability": @(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER),
           @"command": @(SHAAR_DEVTOOLS_PAGE_HANDLE_JAVASCRIPT_DIALOG),
           @"probeQuitDialogCancellation": @YES,
           @"params": @{@"accept": @NO}};
}

static NSString *ProbeEvaluateString(NSDictionary *result) {
  NSDictionary *remote = [result[@"result"] isKindOfClass:NSDictionary.class]
      ? result[@"result"] : nil;
  return [remote[@"value"] isKindOfClass:NSString.class] ? remote[@"value"] : nil;
}

static BOOL ProbeQuitHoldStateIsPending(NSDictionary *result) {
  NSDictionary *remote = [result[@"result"] isKindOfClass:NSDictionary.class]
      ? result[@"result"] : nil;
  NSDictionary *value = [remote[@"value"] isKindOfClass:NSDictionary.class]
      ? remote[@"value"] : nil;
  return [value[@"started"] boolValue] && ![value[@"timedOut"] boolValue];
}

static BOOL PrivateQuitProbeTabIsEligible(ARCShaarRuntime *runtime, NSString *tabID) {
  if (!ProbeCaptureAllowed() || runtime.isQuitting) return NO;
  NSString *windowID = [runtime windowIDForTabID:tabID];
  if (![windowID isEqualToString:runtime.primaryWindowID]) return NO;
  NSString *profileID = [runtime shaarDevToolsProfileIDForTabID:tabID];
  if (![runtime shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]) return NO;
  id selected = ProbeTable(runtime, "_shaarSelectedTabs")[runtime.primaryWindowID];
  if (![selected isEqual:tabID]) return NO;
  return [ARCPrivateShaarState(runtime)[@"contexts"] count] > 0;
}

static BOOL PrivateQuitHoldOwnerCurrent(ARCShaarRuntime *runtime, NSString *tabID,
                                        NSDictionary *owner) {
  if (!runtime || PrivateQuitHoldOwners(runtime)[tabID] != owner) return NO;
  id tabHandle = ProbeTable(runtime, "_shaarTabs")[tabID];
  if (!tabHandle || owner[@"tab"] != tabHandle) return NO;
  NSString *windowID = [runtime windowIDForTabID:tabID];
  NSString *profileID = [runtime shaarDevToolsProfileIDForTabID:tabID];
  return [runtime shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID];
}

static void RecordPrivateQuitDialogResult(ARCShaarRuntime *runtime, NSString *result) {
  for (id context in [ARCPrivateShaarState(runtime)[@"contexts"] objectEnumerator]) {
    if ([context isKindOfClass:NSMutableDictionary.class])
      context[@"privateQuitDialogCancelResult"] = result;
  }
}

static void RecordPrivateQuitPreparationResult(ARCShaarRuntime *runtime, NSString *result) {
  for (id context in [ARCPrivateShaarState(runtime)[@"contexts"] objectEnumerator]) {
    if ([context isKindOfClass:NSMutableDictionary.class] &&
        ![context[@"privateQuitPreparationResult"] isKindOfClass:NSString.class])
      context[@"privateQuitPreparationResult"] = result;
  }
}

static void ClearPrivateQuitPreparationResult(ARCShaarRuntime *runtime) {
  for (id context in [ARCPrivateShaarState(runtime)[@"contexts"] objectEnumerator]) {
    if ([context isKindOfClass:NSMutableDictionary.class])
      [context removeObjectForKey:@"privateQuitPreparationResult"];
  }
}

static NSString *PrivateQuitCancelRejection(ARCShaarRuntime *runtime, NSString *tabID,
                                            NSDictionary *owner) {
  if (!ProbeCaptureAllowed()) return @"probe-root";
  if (!runtime.isQuitting) return @"not-quitting";
  if (![runtime privateEngineHandle]) return @"engine-missing";
  if (!owner) return @"probe-tab-missing";
  if (ARCPrivateShaarState(runtime)[@"tabs"][tabID]) return @"tab-profile-private";
  id tabHandle = ProbeTable(runtime, "_shaarTabs")[tabID];
  if (!tabHandle || owner[@"tab"] != tabHandle) return @"tab-retired";
  NSString *windowID = [runtime windowIDForTabID:tabID];
  if (!windowID.length) return @"window-state-missing";
  if (![windowID isEqualToString:owner[@"windowID"]]) return @"owner-window-mismatch";
  if (![windowID isEqualToString:runtime.primaryWindowID]) return @"not-primary-window";
  NSString *profileID = [runtime shaarDevToolsProfileIDForTabID:tabID];
  if (![runtime shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID])
    return @"tab-retired";
  return nil;
}

@interface ARCShaarRuntime (PrivateQuitHold)
- (void)beginPrivateQuitCDPHoldForTabID:(NSString *)tabID
                             completion:(void (^)(BOOL))completion;
- (void)endPrivateQuitCDPHoldForTabID:(NSString *)tabID
                                owner:(NSMutableDictionary *)owner
                           completion:(void (^)(BOOL))completion;
@end

@implementation ARCShaarRuntime (PrivateQuitHold)

- (void)beginPrivateQuitCDPHoldForTabID:(NSString *)tabID
                             completion:(void (^)(BOOL))completion {
  NSString *event = [@"arcusis-private-quit-cdp-" stringByAppendingString:NSUUID.UUID.UUIDString];
  if (!ProbeQuitHoldEventIsSafe(event) || !PrivateQuitProbeTabIsEligible(self, tabID) ||
      PrivateQuitHoldOwners(self)[tabID]) {
    RecordPrivateQuitPreparationResult(self, @"cdp-hold-target-ineligible-or-already-owned");
    completion(NO);
    return;
  }
  NSString *profileID = [self shaarDevToolsProfileIDForTabID:tabID];
  NSString *windowID = [self windowIDForTabID:tabID];
  NSMutableDictionary *owner = [@{@"tab": ProbeTable(self, "_shaarTabs")[tabID],
      @"windowID": windowID, @"event": event, @"holdCommandPending": @YES,
      @"holdConfirmedPending": @NO, @"releaseStarted": @NO} mutableCopy];
  PrivateQuitHoldOwners(self)[tabID] = owner;
  __weak ARCShaarRuntime *weakSelf = self;
  __block BOOL accepted = NO;
  accepted = [self shaarDevToolsSubmit:SHAAR_OP_DEVTOOLS_CALL tabID:tabID
      profileID:profileID windowID:windowID
      payload:ProbeDevToolsPayload(SHAAR_DEVTOOLS_RUNTIME_EVALUATE, @{
          @"expression": ProbeQuitHoldExpression(event), @"returnByValue": @YES})
      completion:^(NSDictionary *, NSError *error) {
        if (!accepted) return;
        ARCShaarRuntime *runtime = weakSelf;
        NSMutableDictionary *current = PrivateQuitHoldOwners(runtime)[tabID];
        if (!runtime || current != owner) return;
        if (!error && PrivateQuitHoldOwnerCurrent(runtime, tabID, owner)) return;
        owner[@"holdCommandPending"] = @NO;
        owner[@"holdConfirmedPending"] = @NO;
        RecordPrivateQuitPreparationResult(runtime, error ?
            [@"cdp-hold-evaluation-error:" stringByAppendingString:error.localizedDescription] :
            @"cdp-hold-owner-changed");
        [runtime endPrivateQuitCDPHoldForTabID:tabID owner:owner completion:^(BOOL ended) {}];
      }];
  if (!accepted) {
    [PrivateQuitHoldOwners(self) removeObjectForKey:tabID];
    RecordPrivateQuitPreparationResult(self, @"cdp-hold-evaluation-not-accepted");
    completion(NO);
    return;
  }
  [self shaarDevToolsCall:@"Page.enable" params:@{}
              capability:SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER tabID:tabID
               profileID:profileID windowID:windowID
              completion:^(NSDictionary *, NSError *error) {
    ARCShaarRuntime *runtime = weakSelf;
    BOOL current = runtime && PrivateQuitHoldOwnerCurrent(runtime, tabID, owner);
    if (error || !current) {
      if (runtime)
        RecordPrivateQuitPreparationResult(runtime, error ?
            [@"cdp-page-enable-error:" stringByAppendingString:error.localizedDescription] :
            @"cdp-hold-owner-changed-before-page-enable");
      if (runtime && PrivateQuitHoldOwners(runtime)[tabID] == owner)
        [runtime endPrivateQuitCDPHoldForTabID:tabID owner:owner completion:^(BOOL ended) {}];
      completion(NO);
      return;
    }
    [runtime shaarDevToolsCall:@"Runtime.evaluate"
        params:@{@"expression": ProbeQuitHoldStateExpression(event), @"returnByValue": @YES}
        capability:SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER tabID:tabID
        profileID:profileID windowID:windowID
        completion:^(NSDictionary *result, NSError *verifyError) {
          ARCShaarRuntime *verified = weakSelf;
          NSMutableDictionary *verifiedOwner = PrivateQuitHoldOwners(verified)[tabID];
          BOOL pending = verified && !verifyError && verifiedOwner == owner &&
              PrivateQuitHoldOwnerCurrent(verified, tabID, owner) &&
              ProbeQuitHoldStateIsPending(result) &&
              [verifiedOwner[@"holdCommandPending"] boolValue];
          if (verifiedOwner == owner) verifiedOwner[@"holdConfirmedPending"] = @(pending);
          if (!pending && verified) {
            NSString *reason = @"cdp-hold-command-not-pending";
            if (verifyError) {
              reason = [@"cdp-hold-state-error:" stringByAppendingString:
                  verifyError.localizedDescription];
            } else if (verifiedOwner != owner) {
              reason = @"cdp-hold-owner-changed-during-state-check";
            } else if (!PrivateQuitHoldOwnerCurrent(verified, tabID, owner)) {
              reason = @"cdp-hold-owner-stale-during-state-check";
            } else if (!ProbeQuitHoldStateIsPending(result)) {
              reason = @"cdp-hold-state-not-pending";
            }
            RecordPrivateQuitPreparationResult(verified, reason);
          }
          if (!pending && verified && verifiedOwner == owner)
            [verified endPrivateQuitCDPHoldForTabID:tabID owner:owner completion:^(BOOL ended) {}];
          completion(pending);
        }];
  }];
}

- (void)endPrivateQuitCDPHoldForTabID:(NSString *)tabID
                                owner:(NSMutableDictionary *)owner
                           completion:(void (^)(BOOL))completion {
  if (!completion) completion = ^(BOOL ended) {};
  NSString *event = owner[@"event"];
  if (!PrivateQuitHoldOwnerCurrent(self, tabID, owner) || !ProbeQuitHoldEventIsSafe(event)) {
    completion(NO);
    return;
  }
  if ([owner[@"releaseStarted"] boolValue]) {
    completion(NO);
    return;
  }
  owner[@"releaseStarted"] = @YES;
  NSString *profileID = [self shaarDevToolsProfileIDForTabID:tabID];
  NSString *windowID = [self windowIDForTabID:tabID];
  __weak ARCShaarRuntime *weakSelf = self;
  [self shaarDevToolsCall:@"Runtime.evaluate"
      params:@{@"expression": ProbeQuitHoldReleaseExpression(event)}
      capability:SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER tabID:tabID
      profileID:profileID windowID:windowID
      completion:^(NSDictionary *, NSError *error) {
        ARCShaarRuntime *runtime = weakSelf;
        if (!runtime || !PrivateQuitHoldOwnerCurrent(runtime, tabID, owner)) {
          completion(NO);
          return;
        }
        [runtime shaarDevToolsSubmit:SHAAR_OP_DEVTOOLS_CALL tabID:tabID profileID:profileID
            windowID:windowID payload:ProbeDevToolsPayload(kProbePageDisableCommand, @{})
            completion:^(NSDictionary *, NSError *disableError) {
              ARCShaarRuntime *still = weakSelf;
              BOOL stillCurrent = still && PrivateQuitHoldOwnerCurrent(still, tabID, owner);
              if (stillCurrent) [PrivateQuitHoldOwners(still) removeObjectForKey:tabID];
              completion(error == nil && disableError == nil && stillCurrent);
            }];
      }];
}

@end

static const shaar_operation kProbePopupEvaluateOperation = static_cast<shaar_operation>(1095);
static const shaar_operation kProbePopupCaptureOperation = static_cast<shaar_operation>(1096);
static const shaar_operation kProbePopupTrustedClickOperation =
    SHAAR_OP_PROBE_POPUP_TRUSTED_CLICK;

static NSDictionary *ProbePopupOwner(ARCShaarRuntime *runtime, NSString *popupID) {
  if (!ProbeCaptureAllowed() || !ARCProbePopupIdentifier(popupID)) return nil;
  NSDictionary *owner = [runtime shaarExtensionPopupOwnerForID:popupID];
  if (![owner isKindOfClass:NSDictionary.class]) return nil;
  NSString *tabID = owner[@"tabID"];
  NSString *windowID = owner[@"windowID"];
  id selected = ProbeTable(runtime, "_shaarSelectedTabs")[windowID];
  if (![selected isEqual:tabID]) return nil;
  if (ARCPrivateShaarState(runtime)[@"tabs"][tabID]) return nil;
  NSView *view = [runtime viewForExtensionPopupID:popupID];
  if (!view.window || view.window.isVisible) return nil;
  for (NSWindow *window in NSApp.windows) {
    if (window.isVisible) return nil;
  }
  return owner;
}

extern "C" BOOL ARCProbeTrustedClickElementAllowed(NSString *elementID) {
  NSSet<NSString *> *allowed = [NSSet setWithArray:@[
    @"blank", @"popup", @"plain", @"performance-input",
    @"username",
    @"arcusis-download-probe", @"window-client-download",
    @"external-consent-probe", @"arcusis-private-quit-activation", @"engine-window-request",
    @"engine-window-create", @"parity-action", @"webstore-add-to-chrome"]];
  return [allowed containsObject:elementID];
}

extern "C" BOOL ARCProbeTrustedScrollElementAllowed(NSString *elementID) {
  return [elementID isEqualToString:@"feed"];
}

extern "C" BOOL ARCProbeTrustedTextFieldAllowed(NSString *elementID) {
  NSSet<NSString *> *allowed = [NSSet setWithArray:@[
    @"username", @"password", @"card-name", @"card-number",
    @"card-exp-month", @"card-exp-year", @"address-name", @"address-street",
    @"address-city", @"address-region", @"address-postal", @"address-country",
    @"address-email"]];
  return [allowed containsObject:elementID];
}

using ShaarQuitPrepare = shaar_error_code (*)(
    shaar_engine *, shaar_scope, shaar_window *, shaar_tab *, shaar_request_id,
    shaar_reply_fn, void *, shaar_error *);
using ShaarQuitAudit = shaar_error_code (*)(
    shaar_engine *, shaar_scope, shaar_window *, shaar_tab *, shaar_bytes *, shaar_error *);
using ShaarQuitRelease = shaar_error_code (*)(
    shaar_engine *, shaar_scope, shaar_window *, shaar_tab *, shaar_error *);

struct QuitProbeSymbols {
  ShaarQuitPrepare prepare;
  ShaarQuitPrepare cancel;
  ShaarQuitAudit audit;
  ShaarQuitRelease release;
};

static void *QuitProbeSymbol(ARCShaarRuntime *runtime, const char *name) {
  void *library = ShaarProbeField<void *>(runtime, "_shaarLibrary");
  return library ? dlsym(library, name) : nullptr;
}

static BOOL QuitProbeSymbolsAvailable(ARCShaarRuntime *runtime, QuitProbeSymbols *symbols) {
  symbols->prepare = reinterpret_cast<ShaarQuitPrepare>(
      QuitProbeSymbol(runtime, "shaar_test_quit_dialog_prepare"));
  symbols->cancel = reinterpret_cast<ShaarQuitPrepare>(
      QuitProbeSymbol(runtime, "shaar_test_quit_dialog_cancel"));
  symbols->audit = reinterpret_cast<ShaarQuitAudit>(
      QuitProbeSymbol(runtime, "shaar_test_quit_dialog_audit"));
  symbols->release = reinterpret_cast<ShaarQuitRelease>(
      QuitProbeSymbol(runtime, "shaar_test_quit_dialog_release"));
  return symbols->prepare && symbols->cancel && symbols->audit && symbols->release;
}

static uint64_t ProbeNextRequestID(ARCShaarRuntime *runtime) {
  Ivar field = class_getInstanceVariable(ARCShaarRuntime.class, "_nextRequestID");
  if (!field) return 0;
  auto *next = reinterpret_cast<uint64_t *>(
      reinterpret_cast<char *>((__bridge void *)runtime) + ivar_getOffset(field));
  return (*next)++;
}

static BOOL ProbeRegularTarget(ARCShaarRuntime *runtime, NSString *tabID,
    shaar_engine **engine, shaar_scope *scope, shaar_window **window, shaar_tab **tab) {
  NSString *profileID = [runtime shaarDevToolsProfileIDForTabID:tabID];
  NSString *windowID = [runtime windowIDForTabID:tabID];
  if (![runtime shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]) return NO;
  *engine = [runtime privateEngineHandle];
  scope->size = sizeof(*scope);
  scope->profile = (shaar_profile *)[ProbeTable(runtime, "_shaarProfiles")[profileID] pointerValue];
  scope->private_session = nullptr;
  *window = (shaar_window *)[ProbeTable(runtime, "_shaarWindows")[windowID] pointerValue];
  *tab = (shaar_tab *)[ProbeTable(runtime, "_shaarTabs")[tabID] pointerValue];
  return *engine && scope->profile && *window && *tab;
}

static void ProbeQuitReply(void *context, const shaar_result *result) {
  void (^finish)(NSDictionary *, NSError *) = (__bridge_transfer id)context;
  if (!result || result->error.code != SHAAR_OK) {
    shaar_error error = {};
    if (result) error = result->error;
    finish(nil, ShaarProbeError(error, @"Quit probe failed."));
    return;
  }
  NSData *data = [NSData dataWithBytes:result->payload_json.data ?: "" length:result->payload_json.size];
  NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (![json isKindOfClass:NSDictionary.class] || ![json[@"schemaVersion"] isEqual:@1]) {
    finish(nil, ShaarProbeError({}, @"Quit probe returned an invalid reply."));
    return;
  }
  finish(json, nil);
}

static void ProbeQuitCall(
    ARCShaarRuntime *runtime, shaar_engine *engine, shaar_scope scope,
    shaar_window *window, shaar_tab *tab,
    shaar_error_code (^invoke)(shaar_request_id, shaar_reply_fn, void *, shaar_error *),
    void (^completion)(NSDictionary *, NSError *)) {
  if (!completion) completion = ^(NSDictionary *, NSError *) {};
  uint64_t requestID = ProbeNextRequestID(runtime);
  if (!requestID || requestID > INT_MAX) {
    completion(nil, ShaarProbeError({}, @"Quit probe request ID is unavailable."));
    return;
  }
  void (^reply)(NSDictionary *, NSError *) = [completion copy];
  void *context = (__bridge_retained void *)reply;
  shaar_error error = ARCPrivateShaarEmptyError();
  shaar_error_code status = invoke(requestID, ProbeQuitReply, context, &error);
  if (status != SHAAR_OK) {
    CFBridgingRelease(context);
    reply(nil, ShaarProbeError(error, @"Quit probe failed."));
  }
}

static void ProbePrepareNativeHold(ARCShaarRuntime *runtime, NSString *tabID,
    QuitProbeSymbols symbols, void (^completion)(BOOL)) {
  NSMutableDictionary *existing = PrivateQuitHoldOwners(runtime)[tabID];
  if (existing && ![existing[@"nativeHold"] boolValue]) {
    completion(NO);
    return;
  }
  shaar_engine *engine = nullptr;
  shaar_scope scope = {};
  shaar_window *window = nullptr;
  shaar_tab *tab = nullptr;
  if (!ProbeRegularTarget(runtime, tabID, &engine, &scope, &window, &tab)) {
    completion(NO);
    return;
  }
  __weak ARCShaarRuntime *weakRuntime = runtime;
  ProbeQuitCall(runtime, engine, scope, window, tab,
      ^shaar_error_code(shaar_request_id requestID, shaar_reply_fn reply, void *context,
                        shaar_error *error) {
        return symbols.prepare(engine, scope, window, tab, requestID, reply, context, error);
      }, ^(NSDictionary *reply, NSError *error) {
        ARCShaarRuntime *ready = weakRuntime;
        BOOL prepared = [reply[@"prepared"] boolValue];
        BOOL replyFailed = error != nil;
        BOOL stillEligible = ready && PrivateQuitProbeTabIsEligible(ready, tabID);
        NSMutableDictionary *existing = ready ? PrivateQuitHoldOwners(ready)[tabID] : nil;
        BOOL foreign = existing && ![existing[@"nativeHold"] boolValue];
        NSString *result = @"native-refused";
        if (error) {
          result = error.localizedDescription;
        } else if (prepared) {
          result = @"native-prepared";
        } else if (!stillEligible) {
          result = @"native-target-changed";
        } else if (foreign) {
          result = @"native-hold-owned";
        }
        if (ready) RecordPrivateQuitPreparationResult(ready, result);
        if (ARCProbeNativePrepareShouldReleaseHold(ready != nil, replyFailed, prepared,
                                                  stillEligible, foreign)) {
          shaar_error releaseError = ARCPrivateShaarEmptyError();
          if (symbols.release(engine, scope, window, tab, &releaseError) != SHAAR_OK)
            NSLog(@"Quit probe release failed.");
          completion(NO);
          return;
        }
        if (!ready || replyFailed || !prepared || !stillEligible || foreign) {
          completion(NO);
          return;
        }
        NSMutableDictionary *owner = existing;
        if (!owner) {
          owner = [NSMutableDictionary dictionary];
          PrivateQuitHoldOwners(ready)[tabID] = owner;
        }
        owner[@"tab"] = ProbeTable(ready, "_shaarTabs")[tabID];
        owner[@"windowID"] = [ready windowIDForTabID:tabID];
        owner[@"nativeHold"] = @YES;
        owner[@"holdCommandPending"] = @YES;
        owner[@"holdConfirmedPending"] = @YES;
        owner[@"releaseStarted"] = @NO;
        completion(YES);
      });
}

static NSDictionary *ProbeNativeHoldAudit(ARCShaarRuntime *runtime, NSString *tabID,
    QuitProbeSymbols symbols) {
  shaar_engine *engine = nullptr;
  shaar_scope scope = {};
  shaar_window *window = nullptr;
  shaar_tab *tab = nullptr;
  if (!ProbeRegularTarget(runtime, tabID, &engine, &scope, &window, &tab)) return nil;
  shaar_bytes json = {};
  shaar_error error = ARCPrivateShaarEmptyError();
  if (symbols.audit(engine, scope, window, tab, &json, &error) != SHAAR_OK || !json.data || !json.size)
    return nil;
  NSData *data = [NSData dataWithBytes:json.data length:json.size];
  NSDictionary *parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (![parsed isKindOfClass:NSDictionary.class] || ![parsed[@"schemaVersion"] isEqual:@1]) return nil;
  return @{@"holdCommandPending": parsed[@"holdCommandPending"] ?: @NO,
           @"holdConfirmedPending": parsed[@"holdConfirmedPending"] ?: @NO,
           @"selectedNormalTab": parsed[@"selectedNormalTab"] ?: @NO};
}

static void ProbeCancelNativeHold(ARCShaarRuntime *runtime, NSString *tabID,
    NSMutableDictionary *owner, QuitProbeSymbols symbols, void (^completion)(BOOL)) {
  shaar_engine *engine = nullptr;
  shaar_scope scope = {};
  shaar_window *window = nullptr;
  shaar_tab *tab = nullptr;
  if (!ProbeRegularTarget(runtime, tabID, &engine, &scope, &window, &tab)) {
    RecordPrivateQuitDialogResult(runtime, @"devtools-error");
    completion(NO);
    return;
  }
  __weak ARCShaarRuntime *weakRuntime = runtime;
  ProbeQuitCall(runtime, engine, scope, window, tab,
      ^shaar_error_code(shaar_request_id requestID, shaar_reply_fn reply, void *context,
                        shaar_error *error) {
        return symbols.cancel(engine, scope, window, tab, requestID, reply, context, error);
      }, ^(NSDictionary *reply, NSError *error) {
        ARCShaarRuntime *ready = weakRuntime;
        if (!ready) {
          completion(NO);
          return;
        }
        BOOL ownerCurrent = PrivateQuitHoldOwnerCurrent(ready, tabID, owner);
        RecordPrivateQuitDialogResult(ready, ARCProbePrivateQuitDialogResult(
            ownerCurrent, error.localizedDescription));
        if (!ownerCurrent || error || ![reply[@"cancelled"] boolValue]) {
          completion(NO);
          return;
        }
        if (PrivateQuitHoldOwners(ready)[tabID] == owner)
          [PrivateQuitHoldOwners(ready) removeObjectForKey:tabID];
        completion(YES);
      });
}

@implementation ARCShaarRuntime (FrameworkDevToolsVerification)

- (void)probeFrameworkDevToolsForProfileID:(NSString *)profileID
    completion:(void (^)(NSDictionary<NSString *, id> *, NSError *))completion {
  const char *testing = std::getenv("SHAAR_ENGINE_TESTING");
  if (!testing || std::strcmp(testing, "1") != 0) {
    completion(nil, ARCBridgeError(@"This extension action is unavailable in the selected profile."));
    return;
  }
  NSString *validated = ARCValidatedProfileID(profileID);
  if (!validated) {
    completion(nil, ARCBridgeError(@"This extension action is unavailable in the selected profile."));
    return;
  }
  BOOL accepted = [self shaarSubmitExtensionOperation:SHAAR_OP_PROBE_FRAMEWORK_DEVTOOLS
      profileID:validated tabID:nil allowsProfileOnly:YES payload:@{@"schemaVersion": @1}
      completion:^(NSString *json, shaar_error_code code) {
        NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *reply = data ? [NSJSONSerialization JSONObjectWithData:data
            options:0 error:nil] : nil;
        if (code != SHAAR_OK || ![reply isKindOfClass:NSDictionary.class]) {
          completion(nil, ARCBridgeError(@"This extension action is unavailable in the selected profile."));
        } else {
          completion(reply, nil);
        }
      }];
  if (!accepted) completion(nil, ARCBridgeError(@"This extension action is unavailable in the selected profile."));
}

@end


@implementation ARCShaarRuntime (TrustedProbeClick)

- (void)submitTrustedProbeClickInTabID:(NSString *)tabID elementID:(NSString *)elementID
                            completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL))completion {
  if (!completion) return;
  const char *testing = std::getenv("SHAAR_ENGINE_TESTING");
  if (!testing || std::strcmp(testing, "1") != 0 ||
      !ARCProbeTrustedClickElementAllowed(elementID)) {
    completion(NO);
    return;
  }
  NSView *view = [self viewForTabID:tabID];
  if (!ProbeTrustedInputSurfaceAllowed(view)) {
    completion(NO);
    return;
  }
  NSString *profileID = [self shaarDevToolsProfileIDForTabID:tabID];
  NSString *windowID = [self windowIDForTabID:tabID];
  if (![self shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]) {
    completion(NO);
    return;
  }
  [self shaarDevToolsSubmit:1093 tabID:tabID profileID:profileID windowID:windowID
                   payload:@{@"schemaVersion": @1, @"elementID": elementID}
                completion:^(NSDictionary *reply, NSError *error) {
    if (error) NSLog(@"Trusted probe click: %@", error.localizedDescription);
    completion(!error && [reply[@"submitted"] boolValue]);
  }];
}

@end

@implementation ARCShaarRuntime (TrustedProbeScroll)

- (void)submitTrustedProbeScrollInTabID:(NSString *)tabID elementID:(NSString *)elementID
                            completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL))completion {
  if (!completion) return;
  const char *testing = std::getenv("SHAAR_ENGINE_TESTING");
  if (!testing || std::strcmp(testing, "1") != 0 ||
      !ARCProbeTrustedScrollElementAllowed(elementID)) {
    completion(NO);
    return;
  }
  NSView *view = [self viewForTabID:tabID];
  if (!ProbeTrustedInputSurfaceAllowed(view)) {
    completion(NO);
    return;
  }
  NSString *profileID = [self shaarDevToolsProfileIDForTabID:tabID];
  NSString *windowID = [self windowIDForTabID:tabID];
  if (![self shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]) {
    completion(NO);
    return;
  }
  [self shaarDevToolsSubmit:1097 tabID:tabID profileID:profileID windowID:windowID
                   payload:@{@"schemaVersion": @1, @"elementID": elementID}
                completion:^(NSDictionary *reply, NSError *error) {
    if (error) NSLog(@"Trusted probe scroll: %@", error.localizedDescription);
    completion(!error && [reply[@"submitted"] boolValue]);
  }];
}

@end

@implementation ARCShaarRuntime (TrustedProbeText)

- (void)submitTrustedProbeTextInTabID:(NSString *)tabID
                            elementID:(NSString *)elementID
                                 text:(NSString *)text
                           completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL))completion {
  if (!completion) return;
  const char *testing = std::getenv("SHAAR_ENGINE_TESTING");
  if (!testing || std::strcmp(testing, "1") != 0) {
    completion(NO);
    return;
  }
  LogTrustedInputTrace("bridge handler entered");
  if (!ARCProbeTrustedTextFieldAllowed(elementID) || text.length == 0 || text.length > 64) {
    LogTrustedInputFailure("invalid fixture text request");
    completion(NO);
    return;
  }
  NSView *view = [self viewForTabID:tabID];
  if (!ProbeTrustedInputSurfaceAllowed(view)) {
    LogTrustedInputFailure("render surface unavailable");
    completion(NO);
    return;
  }
  NSString *profileID = [self shaarDevToolsProfileIDForTabID:tabID];
  NSString *windowID = [self windowIDForTabID:tabID];
  if (![self shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]) {
    LogTrustedInputFailure("tab ownership unavailable");
    completion(NO);
    return;
  }
  [self shaarDevToolsSubmit:1099 tabID:tabID profileID:profileID windowID:windowID
                payload:@{@"schemaVersion": @1, @"elementID": elementID, @"text": text}
                completion:^(NSDictionary *reply, NSError *error) {
    if (error) {
      LogTrustedInputFailure("engine request rejected");
      NSLog(@"Trusted probe text: %@", error.localizedDescription);
    } else if (![reply[@"submitted"] boolValue]) {
      LogTrustedInputFailure("engine reply not submitted");
    }
    completion(!error && [reply[@"submitted"] boolValue]);
  }];
}

@end

@implementation ARCShaarRuntime (DeviceChooserProbe)

- (void)evaluateDeviceChooserProbeInTabID:(NSString *)tabID
                               expression:(NSString *)expression
                               completion:(void (NS_SWIFT_UI_ACTOR ^)(NSString *))completion {
  if (!completion || !ProbeCaptureAllowed() || !ARCProbePopupExpression(expression)) {
    if (completion) completion(nil);
    return;
  }
  NSString *profileID = [self shaarDevToolsProfileIDForTabID:tabID];
  NSString *windowID = [self windowIDForTabID:tabID];
  if (!profileID || ![self shaarDevToolsOwnsTabID:tabID profileID:profileID
                                         windowID:windowID]) {
    completion(nil);
    return;
  }
  [self shaarDevToolsCall:@"Runtime.evaluate"
                  params:@{@"expression": expression,
                           @"returnByValue": @YES,
                           @"awaitPromise": @YES}
              capability:SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER
                   tabID:tabID profileID:profileID windowID:windowID
              completion:^(NSDictionary *result, NSError *error) {
    completion(error ? nil : ARCProbeEvaluationJSON(result));
  }];
}

@end

@implementation ARCShaarRuntime (UnroutedCaptureProbe)

- (BOOL)probeUnroutedCaptureCancelSupported {
  auto minor = reinterpret_cast<decltype(&shaar_abi_minor)>(dlsym(RTLD_DEFAULT, "shaar_abi_minor"));
  return minor && minor() >= 22;
}

- (BOOL)probeDeliverUnroutedCaptureRequestID:(NSString *)promptID profileID:(NSString *)profileID {
  if (!ProbeCaptureAllowed() || !promptID.length || !profileID.length) return NO;
  NSString *tabID = NSUUID.UUID.UUIDString;
  NSString *windowID = NSUUID.UUID.UUIDString;
  NSDictionary *payload = @{
    @"schemaVersion": @1, @"kind": @"desktopCaptureRequested", @"id": promptID,
    @"origin": @"http://127.0.0.1", @"pageURL": @"http://127.0.0.1/",
    @"frameID": @"0123456789abcdef0123456789abcdef",
  };
  NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
  shaar_event event = {};
  event.size = sizeof(event);
  event.kind = SHAAR_EVENT_PERMISSION;
  event.profile_id = {profileID.UTF8String, strlen(profileID.UTF8String)};
  event.window_id = {windowID.UTF8String, strlen(windowID.UTF8String)};
  event.tab_id = {tabID.UTF8String, strlen(tabID.UTF8String)};
  event.payload_json = {(const char *)data.bytes, data.length};
  [self receiveEvent:&event];
  return YES;
}

@end

@implementation ARCShaarRuntime (Verification)
- (NSDictionary *)privateQuitCDPHoldAuditForTabID:(NSString *)tabID {
  if (!ProbeCaptureAllowed()) return nil;
  QuitProbeSymbols symbols = {};
  if (QuitProbeSymbolsAvailable(self, &symbols)) {
    NSMutableDictionary *owner = PrivateQuitHoldOwners(self)[tabID];
    BOOL current = owner && PrivateQuitHoldOwnerCurrent(self, tabID, owner);
    if (!ARCProbeNativeHoldAuditVisible(current, [owner[@"nativeHold"] boolValue]))
      return nil;
    return ProbeNativeHoldAudit(self, tabID, symbols);
  }
  NSMutableDictionary *owner = PrivateQuitHoldOwners(self)[tabID];
  if (!owner || !PrivateQuitHoldOwnerCurrent(self, tabID, owner)) return nil;
  NSString *windowID = [self windowIDForTabID:tabID];
  if (![owner[@"windowID"] isEqualToString:self.primaryWindowID] ||
      ![windowID isEqualToString:self.primaryWindowID]) return nil;
  id selected = ProbeTable(self, "_shaarSelectedTabs")[self.primaryWindowID];
  return @{@"holdCommandPending": owner[@"holdCommandPending"] ?: @NO,
           @"holdConfirmedPending": owner[@"holdConfirmedPending"] ?: @NO,
           @"selectedNormalTab": @([selected isEqual:tabID])};
}

- (void)preparePrivateQuitCancellationProbeTabID:(NSString *)tabID
                                      completion:(void (^)(BOOL))completion {
  if (!completion) return;
  ClearPrivateQuitPreparationResult(self);
  if (!PrivateQuitProbeTabIsEligible(self, tabID)) {
    RecordPrivateQuitPreparationResult(self, @"target-ineligible");
    completion(NO);
    return;
  }
  NSString *profileID = [self shaarDevToolsProfileIDForTabID:tabID];
  NSString *windowID = [self windowIDForTabID:tabID];
  __weak ARCShaarRuntime *weakSelf = self;
  [self shaarDevToolsCall:@"Runtime.evaluate"
      params:@{@"expression": @"location.href", @"returnByValue": @YES}
      capability:SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER tabID:tabID
      profileID:profileID windowID:windowID
      completion:^(NSDictionary *result, NSError *error) {
        ARCShaarRuntime *runtime = weakSelf;
        NSString *href = ProbeEvaluateString(result);
        if (!runtime) {
          completion(NO);
          return;
        }
        if (error) {
          RecordPrivateQuitPreparationResult(runtime, error.localizedDescription);
          completion(NO);
          return;
        }
        if (!PrivateQuitProbeTabIsEligible(runtime, tabID)) {
          RecordPrivateQuitPreparationResult(runtime, @"target-ineligible-after-url-check");
          completion(NO);
          return;
        }
        if (!ARCProbeLoopbackDocumentURL(href)) {
          RecordPrivateQuitPreparationResult(runtime, href.length ?
              [@"not-loopback:" stringByAppendingString:href] : @"document-url-missing");
          completion(NO);
          return;
        }
        QuitProbeSymbols symbols = {};
        if (QuitProbeSymbolsAvailable(runtime, &symbols)) {
          ProbePrepareNativeHold(runtime, tabID, symbols, completion);
          return;
        }
        [runtime shaarDevToolsSubmit:SHAAR_OP_DEVTOOLS_CALL tabID:tabID profileID:profileID
            windowID:windowID payload:ProbeDevToolsPayload(kProbePageDisableCommand, @{})
            completion:^(NSDictionary *, NSError *probeError) {
              ARCShaarRuntime *ready = weakSelf;
              if (!ready) {
                completion(NO);
                return;
              }
              if (!PrivateQuitProbeTabIsEligible(ready, tabID)) {
                RecordPrivateQuitPreparationResult(ready, @"target-ineligible-after-page-disable");
                completion(NO);
                return;
              }
              if (ARCProbeDevToolsCommandIsUnknown(probeError.localizedDescription)) {
                RecordPrivateQuitPreparationResult(ready, probeError.localizedDescription);
                completion(NO);
                return;
              }
              [ready beginPrivateQuitCDPHoldForTabID:tabID completion:^(BOOL prepared) {
                RecordPrivateQuitPreparationResult(ready, prepared ?
                    @"cdp-hold-prepared" : @"cdp-hold-not-confirmed");
                completion(prepared);
              }];
            }];
      }];
}

- (void)cancelPrivateQuitDialogForProbeTabID:(NSString *)tabID
                                  completion:(void (^)(BOOL))completion {
  if (!completion) return;
  NSMutableDictionary *owner = PrivateQuitHoldOwners(self)[tabID];
  NSString *rejection = PrivateQuitCancelRejection(self, tabID, owner);
  if (rejection) {
    if ([rejection isEqualToString:@"not-quitting"] &&
        ARCProbeShouldReleaseCanceledQuitHold(self.isQuitting,
            owner && PrivateQuitHoldOwnerCurrent(self, tabID, owner))) {
      if (![owner[@"nativeHold"] boolValue]) {
        [self endPrivateQuitCDPHoldForTabID:tabID owner:owner completion:^(BOOL ended) {
          if (PrivateQuitHoldOwners(self)[tabID] == owner)
            [PrivateQuitHoldOwners(self) removeObjectForKey:tabID];
          RecordPrivateQuitDialogResult(self, ended ? @"hold-released-after-cancellation" :
              @"hold-cleaned-after-cancellation");
          completion(NO);
        }];
        return;
      }
      QuitProbeSymbols symbols = {};
      shaar_engine *engine = nullptr;
      shaar_scope scope = {};
      shaar_window *window = nullptr;
      shaar_tab *tab = nullptr;
      if (QuitProbeSymbolsAvailable(self, &symbols) &&
          ProbeRegularTarget(self, tabID, &engine, &scope, &window, &tab)) {
        shaar_error error = ARCPrivateShaarEmptyError();
        BOOL released = symbols.release(engine, scope, window, tab, &error) == SHAAR_OK &&
            PrivateQuitHoldOwnerCurrent(self, tabID, owner);
        if (PrivateQuitHoldOwners(self)[tabID] == owner)
          [PrivateQuitHoldOwners(self) removeObjectForKey:tabID];
        RecordPrivateQuitDialogResult(self, released ? @"hold-released-after-cancellation" :
            @"hold-cleaned-after-cancellation");
        completion(NO);
        return;
      }
    }
    RecordPrivateQuitDialogResult(self, [@"rejected-" stringByAppendingString:rejection]);
    completion(NO);
    return;
  }
  QuitProbeSymbols symbols = {};
  if ([owner[@"nativeHold"] boolValue] && QuitProbeSymbolsAvailable(self, &symbols)) {
    ProbeCancelNativeHold(self, tabID, owner, symbols, completion);
    return;
  }
  NSString *profileID = [self shaarDevToolsProfileIDForTabID:tabID];
  NSString *windowID = [self windowIDForTabID:tabID];
  __weak ARCShaarRuntime *weakSelf = self;
  [self shaarDevToolsSubmit:SHAAR_OP_DEVTOOLS_CALL tabID:tabID profileID:profileID
      windowID:windowID
      payload:ProbeQuitDialogCancellationPayload()
      completion:^(NSDictionary *, NSError *error) {
        ARCShaarRuntime *runtime = weakSelf;
        if (!runtime) {
          completion(NO);
          return;
        }
        BOOL ownerCurrent = PrivateQuitHoldOwnerCurrent(runtime, tabID, owner);
        RecordPrivateQuitDialogResult(runtime, ARCProbePrivateQuitDialogResult(
            ownerCurrent, error.localizedDescription));
        ARCCompletePrivateQuitDialogCancellation(ownerCurrent, error.localizedDescription, ^{
          [runtime endPrivateQuitCDPHoldForTabID:tabID owner:owner completion:^(BOOL ended) {
            if (!ended) NSLog(@"Private quit probe hold cleanup did not settle after dialog cancellation.");
            completion(YES);
          }];
        }, ^{
          completion(NO);
        });
      }];
}

- (void)evaluateProbePopupID:(NSString *)popupID script:(NSString *)script
                 completion:(void (^)(NSString *))completion {
  if (!completion) return;
  NSDictionary *owner = ProbePopupOwner(self, popupID);
  if (!owner || !ARCProbePopupExpression(script)) {
    completion(nil);
    return;
  }
  NSString *tabID = owner[@"tabID"];
  NSString *profileID = owner[@"profileID"];
  NSString *windowID = owner[@"windowID"];
  __weak ARCShaarRuntime *weakRuntime = self;
  [self shaarDevToolsSubmit:kProbePopupEvaluateOperation tabID:tabID profileID:profileID
                  windowID:windowID
                   payload:@{@"schemaVersion": @1, @"popupId": popupID, @"expression": script}
                completion:^(NSDictionary *reply, NSError *error) {
    ARCShaarRuntime *runtime = weakRuntime;
    NSDictionary *current = runtime ? ProbePopupOwner(runtime, popupID) : nil;
    if (error) {
      NSData *data = [NSJSONSerialization dataWithJSONObject:@{
        @"probeError": error.localizedDescription ?: @"Engine popup evaluation failed."
      } options:NSJSONWritingFragmentsAllowed error:nil];
      completion(data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil);
      return;
    }
    if (![current isEqualToDictionary:owner]) {
      completion(nil);
      return;
    }
    completion(ARCProbeEvaluationJSON(reply));
  }];
}

- (void)captureProbePopupID:(NSString *)popupID completion:(void (^)(NSData *))completion {
  if (!completion) return;
  NSDictionary *owner = ProbePopupOwner(self, popupID);
  if (!owner) {
    completion(nil);
    return;
  }
  NSString *tabID = owner[@"tabID"];
  NSString *profileID = owner[@"profileID"];
  NSString *windowID = owner[@"windowID"];
  __weak ARCShaarRuntime *weakRuntime = self;
  [self shaarDevToolsSubmit:kProbePopupCaptureOperation tabID:tabID profileID:profileID
                  windowID:windowID
                   payload:@{@"schemaVersion": @1, @"popupId": popupID}
                completion:^(NSDictionary *reply, NSError *error) {
    ARCShaarRuntime *runtime = weakRuntime;
    NSDictionary *current = runtime ? ProbePopupOwner(runtime, popupID) : nil;
    if (error || ![current isEqualToDictionary:owner]) {
      completion(nil);
      return;
    }
    completion(ARCProbePNGFromDevToolsResult(reply));
  }];
}

- (void)clickProbePopupID:(NSString *)popupID buttonTitle:(NSString *)title
              completion:(void (^)(BOOL))completion {
  if (!completion || ![title isEqualToString:@"Create window"] ||
      !ARCProbeTrustedClickElementAllowed(@"engine-window-create")) {
    if (completion) completion(NO);
    return;
  }
  NSDictionary *owner = ProbePopupOwner(self, popupID);
  if (!owner) {
    completion(NO);
    return;
  }
  NSString *tabID = owner[@"tabID"];
  NSString *profileID = owner[@"profileID"];
  NSString *windowID = owner[@"windowID"];
  __weak ARCShaarRuntime *weakRuntime = self;
  [self shaarDevToolsSubmit:kProbePopupTrustedClickOperation tabID:tabID
                  profileID:profileID windowID:windowID
                    payload:@{@"schemaVersion": @1, @"popupId": popupID,
                              @"elementID": @"engine-window-create"}
                  completion:^(NSDictionary *reply, NSError *error) {
    ARCShaarRuntime *runtime = weakRuntime;
    NSDictionary *current = runtime ? ProbePopupOwner(runtime, popupID) : nil;
    completion(!error && [reply[@"submitted"] boolValue] &&
               [current isEqualToDictionary:owner]);
  }];
}

- (void)clickProbeElementInTabID:(NSString *)tabID elementID:(NSString *)elementID
                    completion:(void (^)(BOOL))completion {
  if (!completion) return;
  if (!ProbeCaptureAllowed()) {
    completion(NO);
    return;
  }
  [self submitTrustedProbeClickInTabID:tabID elementID:elementID completion:completion];
}
- (NSDictionary *)privateNavigationProbeAuditForTabID:(NSString *)tabID {
  if (!ProbeCaptureAllowed()) return nil;
  NSDictionary *tab = ARCPrivateShaarState(self)[@"tabs"][tabID];
  if (!tab) return nil;
  return @{@"playingUnmuted": tab[@"playingUnmuted"] ?: NSNull.null,
           @"stage": tab[@"navigationStage"] ?: @"none",
           @"generation": tab[@"requestGeneration"] ?: @0,
           @"requestedURL": tab[@"requestedURL"] ?: @"none",
           @"observedURL": tab[@"url"] ?: @"none",
           @"lastEventPhase": tab[@"navigationPhase"] ?: @"none"};
}
- (NSString *)loadProbeExtensionAtURL:(NSURL *)url profileID:(NSString *)profileID
                                 error:(NSError **)error {
  void *library = ShaarProbeField<void *>(self, "_shaarLibrary");
  shaar_engine *engine = ShaarProbeField<shaar_engine *>(self, "_shaarEngine");
  Ivar profiles_field = class_getInstanceVariable(ARCShaarRuntime.class, "_shaarProfiles");
  NSDictionary *profiles = profiles_field ? object_getIvar(self, profiles_field) : nil;
  shaar_profile *profile = static_cast<shaar_profile *>([profiles[profileID] pointerValue]);
  using Load = decltype(&shaar_test_load_component_extension);
  Load load = library ? reinterpret_cast<Load>(dlsym(library, "shaar_test_load_component_extension"))
                      : nullptr;
  if (!load) {
    if (error) *error = ProbeUnsupported();
    return nil;
  }
  const char *path = url.path.UTF8String;
  shaar_bytes extension_id = {};
  shaar_error native_error = {};
  native_error.size = sizeof(native_error);
  shaar_error_code status = load(engine, profile, {path, path ? std::strlen(path) : 0},
                                 &extension_id, &native_error);
  if (status != SHAAR_OK || !extension_id.data || !extension_id.size) {
    if (error) *error = ShaarProbeError(native_error, @"Shaar probe extension did not load.");
    return nil;
  }
  return [[NSString alloc] initWithBytes:extension_id.data length:extension_id.size
                               encoding:NSUTF8StringEncoding];
}

- (NSString *)probeKeepAliveState {
  void *library = ShaarProbeField<void *>(self, "_shaarLibrary");
  shaar_engine *engine = ShaarProbeField<shaar_engine *>(self, "_shaarEngine");
  using State = decltype(&shaar_test_keep_alive_state);
  State state = library ? reinterpret_cast<State>(dlsym(library, "shaar_test_keep_alive_state"))
                        : nullptr;
  if (!state) return nil;
  shaar_bytes value = {};
  shaar_error native_error = {};
  native_error.size = sizeof(native_error);
  if (state(engine, &value, &native_error) != SHAAR_OK || !value.data) return nil;
  return [[NSString alloc] initWithBytes:value.data length:value.size
                               encoding:NSUTF8StringEncoding];
}

- (NSDictionary<NSString *, id> *)probePrivateRuntimeAudit {
  if (!ProbeCaptureAllowed()) return nil;
  void *library = ShaarProbeField<void *>(self, "_shaarLibrary");
  shaar_engine *engine = ShaarProbeField<shaar_engine *>(self, "_shaarEngine");
  if (!library || !engine) return nil;
  using Audit = decltype(&shaar_test_private_runtime_audit);
  Audit audit = reinterpret_cast<Audit>(dlsym(library, "shaar_test_private_runtime_audit"));
  if (!audit) return nil;
  shaar_bytes value = {};
  shaar_error native_error = {};
  native_error.size = sizeof(native_error);
  if (audit(engine, &value, &native_error) != SHAAR_OK || !value.data || !value.size) return nil;
  NSData *data = [NSData dataWithBytes:value.data length:value.size];
  id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (![parsed isKindOfClass:NSDictionary.class]) return nil;
  NSDictionary *dict = parsed;
  if (![dict[@"schemaVersion"] isEqual:@1]) return nil;
  return dict;
}

- (uint32_t)probeEngineABIMinor {
  void *library = ShaarProbeField<void *>(self, "_shaarLibrary");
  if (!library) return 0;
  auto minor = reinterpret_cast<decltype(&shaar_abi_minor)>(dlsym(library, "shaar_abi_minor"));
  return minor ? minor() : 0;
}
@end

@interface ARCShaarRuntime (QuitTime)
- (NSTimeInterval)quitDelay;
@end

@interface ARCPrivateTabEventRuntime : ARCPrivateMediaProbeRuntime
@property(nonatomic, copy) NSString *profileID;
@property(nonatomic) BOOL hasOpenedTab;
@property(nonatomic) NSWindow *floatingVideo;
@property(nonatomic, readonly) NSMutableArray<NSString *> *claimedTabIDs;
@property(nonatomic, readonly) NSMutableArray<NSString *> *closedTabIDs;
@property(nonatomic, readonly) NSMutableArray<NSDictionary *> *answers;
@property(nonatomic, readonly) NSView *page;
@property(nonatomic, readonly) NSWindow *shownWindow;
@property(nonatomic, readonly) NSUInteger quitTimeStarts;
@property(nonatomic, readonly) NSUInteger quitTimeStops;
@end

@implementation ARCPrivateTabEventRuntime
- (void)restartQuitFailSafe { _quitTimeStarts += 1; }
- (void)stopQuitFailSafe { _quitTimeStops += 1; }
- (BOOL)attachPrivateTab:(shaar_tab *)tab window:(shaar_window *)window { return YES; }
- (NSView *)hostViewOfPrivateTab:(shaar_tab *)tab { return _page; }
- (NSWindow *)nativeWindowOfPrivateWindow:(shaar_window *)window { return _shownWindow; }
- (BOOL)answerPrivateLeaveQuestion:(NSDictionary *)payload tabID:(NSString *)tabID {
  [_answers addObject:@{@"id": payload[@"id"], @"accepted": payload[@"accepted"], @"tabID": tabID}];
  return [super answerPrivateLeaveQuestion:payload tabID:tabID];
}
- (instancetype)init {
  if ((self = [super init])) {
    _claimedTabIDs = [NSMutableArray array];
    _closedTabIDs = [NSMutableArray array];
    _answers = [NSMutableArray array];
    _page = [NSView new];
    _shownWindow = [[NSWindow alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskBorderless
                                           backing:NSBackingStoreBuffered defer:YES];
    _shownWindow.releasedWhenClosed = NO;
  }
  return self;
}
- (shaar_profile *)privateProfileHandleForID:(NSString *)profileID {
  return [profileID isEqualToString:self.profileID] ? (shaar_profile *)1 : nullptr;
}
- (NSWindow *)visiblePictureInPictureVideoWindow { return self.floatingVideo; }
- (shaar_tab *)claimOpenedPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID {
  if (!self.hasOpenedTab) return nullptr;
  [_claimedTabIDs addObject:tabID];
  return (shaar_tab *)2;
}
- (BOOL)openPrivateTabHandleID:(NSString *)tabID windowID:(NSString *)windowID
                      contextID:(NSString *)contextID url:(NSString *)url
                          error:(NSError **)error {
  NSMutableDictionary *state = ARCPrivateShaarState(self);
  state[@"tabs"][tabID] = [@{@"contextID": contextID, @"windowID": windowID} mutableCopy];
  [state[@"windows"][windowID][@"tabs"] addObject:tabID];
  return YES;
}
- (void)closePrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                contextID:(NSString *)contextID completion:(void (^)(BOOL))completion {
  [_closedTabIDs addObject:tabID];
  completion(YES);
}
@end

@implementation ARCPrivateTabEventProbe {
  ARCPrivateTabEventRuntime *_runtime;
  NSMutableArray<NSDictionary<NSString *, id> *> *_openedTabs;
  NSMutableArray<NSString *> *_requestedTabIDs;
  NSMutableArray<NSDictionary<NSString *, id> *> *_leaveQuestions;
  NSMutableArray<NSString *> *_dismissedQuestions;
  NSMutableSet<NSString *> *_openQuestions;
  NSMutableArray<NSNumber *> *_closeResults;
  NSMutableArray<NSString *> *_pageReports;
}

- (void)preparePageReports {
  NSMutableArray<NSString *> *reports = _pageReports = [NSMutableArray array];
  _runtime.onPrivateTabChanged = ^(NSString *contextID, NSString *windowID, NSString *tabID,
                                   NSString *url, NSString *title, BOOL loading, BOOL canGoBack,
                                   BOOL canGoForward) {
    [reports addObject:[NSString stringWithFormat:@"%@ %@", url, loading ? @"loading" : @"loaded"]];
  };
  _runtime.onPrivateTabFullscreenChanged = ^(NSString *contextID, NSString *windowID,
                                             NSString *tabID, BOOL active) {
    [reports addObject:active ? @"fullscreen" : @"no fullscreen"];
  };
  _runtime.onPrivateTabLifecycle = ^(NSString *contextID, NSString *windowID, NSString *tabID,
                                     NSString *state, BOOL audible, BOOL capturing) {
    [reports addObject:state];
  };
  _runtime.onPrivateMediaAccess = ^(NSString *contextID, NSString *windowID, NSString *tabID,
                                    NSDictionary<NSString *, NSNumber *> *access) {
    [reports addObject:[access[@"camera"] boolValue] ? @"camera" : @"no camera"];
  };
}

- (NSUInteger)quitTimeStarts { return _runtime.quitTimeStarts; }
- (NSUInteger)quitTimeStops { return _runtime.quitTimeStops; }

- (void)prepareQuestions {
  _leaveQuestions = [NSMutableArray array];
  _dismissedQuestions = [NSMutableArray array];
  _openQuestions = [NSMutableSet set];
  _closeResults = [NSMutableArray array];
  Ivar available = class_getInstanceVariable(ARCShaarRuntime.class, "_shaarJavaScriptDialogsAvailable");
  void *address = (__bridge void *)_runtime;
  *reinterpret_cast<BOOL *>(static_cast<uint8_t *>(address) + ivar_getOffset(available)) = YES;
  object_setIvar(_runtime, class_getInstanceVariable(ARCShaarRuntime.class, "_shaarJavaScriptDialogRequests"),
                 [NSMutableDictionary dictionary]);
  object_setIvar(_runtime, class_getInstanceVariable(ARCShaarRuntime.class, "_shaarBeforeUnloadRequests"),
                 _openQuestions);
  __weak ARCPrivateTabEventProbe *weakSelf = self;
  _runtime.onPrivateLeaveQuestion = ^(NSString *contextID, NSString *windowID, NSString *tabID,
                                      NSDictionary *request) {
    ARCPrivateTabEventProbe *probe = weakSelf;
    [probe->_leaveQuestions addObject:request];
  };
  _runtime.onPrivateLeaveQuestionDismissed = ^(NSString *contextID, NSString *windowID,
                                               NSString *requestID) {
    ARCPrivateTabEventProbe *probe = weakSelf;
    [probe->_dismissedQuestions addObject:requestID];
  };
}

- (instancetype)init {
  if (!(self = [super init])) return nil;
  _runtime = [ARCPrivateTabEventRuntime new];
  [self prepareQuestions];
  [self preparePageReports];
  _openedTabs = [NSMutableArray array];
  _requestedTabIDs = [NSMutableArray array];
  _contextID = NSUUID.UUID.UUIDString;
  _profileID = NSUUID.UUID.UUIDString;
  _windowID = NSUUID.UUID.UUIDString;
  _tabID = NSUUID.UUID.UUIDString;
  _runtime.profileID = _profileID;
  _showsOpenedTabs = YES;
  self.engineHasOpenedTab = YES;
  NSMutableDictionary *state = ARCPrivateShaarState(_runtime);
  state[@"contexts"][_contextID] = @{
    @"sourceProfileID": _profileID, @"windows": [NSMutableSet setWithObject:_windowID]};
  state[@"windows"][_windowID] = [@{
    @"contextID": _contextID, @"tabs": [NSMutableSet setWithObject:_tabID],
    @"endedTabs": [NSMutableSet set]} mutableCopy];
  state[@"tabs"][_tabID] = [@{
    @"contextID": _contextID, @"windowID": _windowID} mutableCopy];
  __weak ARCPrivateTabEventProbe *weakSelf = self;
  _runtime.onPrivateTabOpened = ^BOOL(NSString *contextID, NSString *windowID, NSString *tabID,
                                      NSString *url, NSString *openerTabID, BOOL foreground) {
    ARCPrivateTabEventProbe *probe = weakSelf;
    [probe->_openedTabs addObject:@{
      @"contextID": contextID, @"windowID": windowID, @"tabID": tabID, @"url": url,
      @"openerTabID": openerTabID ?: @"", @"foreground": @(foreground)}];
    return probe->_showsOpenedTabs;
  };
  _runtime.onPrivateTabActivationRequest = ^(NSString *contextID, NSString *windowID,
                                             NSString *tabID) {
    ARCPrivateTabEventProbe *probe = weakSelf;
    [probe->_requestedTabIDs addObject:tabID];
  };
  _runtime.onNewTab = ^(NSString *tabID, NSString *profileID, NSString *url,
                        NSString *openerTabID, BOOL foreground) {
    ARCPrivateTabEventProbe *probe = weakSelf;
    probe->_regularEventCount += 1;
  };
  _runtime.onTabActivationRequest = ^(NSString *tabID, NSString *reason) {
    ARCPrivateTabEventProbe *probe = weakSelf;
    probe->_regularEventCount += 1;
  };
  _runtime.onJavaScriptDialogRequest = ^(NSDictionary *request) {
    ARCPrivateTabEventProbe *probe = weakSelf;
    probe->_regularEventCount += 1;
  };
  return self;
}

- (NSWindow *)floatingVideo { return _runtime.floatingVideo; }
- (void)setFloatingVideo:(NSWindow *)window { _runtime.floatingVideo = window; }
- (BOOL)engineHasOpenedTab { return _runtime.hasOpenedTab; }
- (void)setEngineHasOpenedTab:(BOOL)value { _runtime.hasOpenedTab = value; }
- (BOOL)windowIsClosing {
  return [ARCPrivateShaarState(_runtime)[@"windows"][_windowID][@"closing"] boolValue];
}
- (void)setWindowIsClosing:(BOOL)value {
  ARCPrivateShaarState(_runtime)[@"windows"][_windowID][@"closing"] = @(value);
}
- (NSArray *)openedTabs { return [_openedTabs copy]; }
- (NSArray *)requestedTabIDs { return [_requestedTabIDs copy]; }
- (NSArray *)claimedTabIDs { return [_runtime.claimedTabIDs copy]; }
- (NSArray *)closedTabIDs { return [_runtime.closedTabIDs copy]; }

- (void)sendTabEvent:(NSDictionary<NSString *, id> *)payload tabID:(NSString *)tabID
            windowID:(NSString *)windowID contextID:(NSString *)contextID
           profileID:(NSString *)profileID {
  [self sendEvent:SHAAR_EVENT_TAB payload:payload tabID:tabID windowID:windowID
        contextID:contextID profileID:profileID];
}

- (void)sendMediaEvent:(NSDictionary<NSString *, id> *)payload tabID:(NSString *)tabID {
  [self sendEvent:SHAAR_EVENT_MEDIA payload:payload tabID:tabID windowID:_windowID
        contextID:_contextID profileID:_profileID];
}

- (void)sendNavigationEvent:(NSDictionary<NSString *, id> *)payload tabID:(NSString *)tabID {
  [self sendEvent:SHAAR_EVENT_NAVIGATION payload:payload tabID:tabID windowID:_windowID
        contextID:_contextID profileID:_profileID];
}

- (NSArray *)pageReports { return [_pageReports copy]; }
- (NSArray *)leaveQuestions { return [_leaveQuestions copy]; }
- (NSArray *)dismissedQuestions { return [_dismissedQuestions copy]; }
- (NSArray *)answers { return [_runtime.answers copy]; }
- (NSUInteger)openQuestionCount { return _openQuestions.count; }
- (NSArray *)closeResults { return [_closeResults copy]; }
- (BOOL)tabIsClosing {
  return [ARCPrivateShaarState(_runtime)[@"tabs"][_tabID][@"closing"] boolValue];
}
- (BOOL)tabIsInView {
  return [_runtime viewForPrivateTabID:_tabID windowID:_windowID contextID:_contextID] != nil;
}
- (BOOL)windowIsInView {
  return [_runtime windowForPrivateWindowID:_windowID contextID:_contextID] != nil;
}
- (NSTimeInterval)quitDelay { return [_runtime quitDelay]; }
- (BOOL)quits { return _runtime.isQuitting; }
- (void)setQuits:(BOOL)quits {
  Ivar field = class_getInstanceVariable(ARCShaarRuntime.class, "_shaarQuitting");
  *(reinterpret_cast<BOOL *>((__bridge void *)_runtime) + ivar_getOffset(field)) = quits;
}
- (BOOL)navigateTab {
  return [_runtime navigatePrivateTabID:_tabID windowID:_windowID contextID:_contextID
                                    url:@"https://example.com/"];
}
- (BOOL)selectTab {
  return [_runtime selectPrivateTabID:_tabID windowID:_windowID contextID:_contextID];
}
- (void)startClosingTab {
  NSMutableDictionary *tab = ARCPrivateShaarState(_runtime)[@"tabs"][_tabID];
  NSMutableArray<NSNumber *> *results = _closeResults;
  tab[@"closing"] = @YES;
  tab[@"completion"] = [^(BOOL closed) { [results addObject:@(closed)]; } copy];
}
- (BOOL)openTab:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID {
  return [_runtime openPrivateTabID:tabID windowID:windowID contextID:contextID
                                url:@"https://example.com/" error:nil];
}
- (void)answerQuestion:(NSString *)requestID leave:(BOOL)leave {
  [_runtime resolveJavaScriptDialogRequestID:requestID accepted:leave input:nil];
}
- (void)sendDialogEvent:(NSDictionary<NSString *, id> *)payload tabID:(NSString *)tabID
               windowID:(NSString *)windowID contextID:(NSString *)contextID {
  [self sendEvent:SHAAR_EVENT_JAVASCRIPT_DIALOG payload:payload tabID:tabID windowID:windowID
        contextID:contextID profileID:_profileID];
}

- (void)sendEvent:(shaar_event_kind)kind payload:(NSDictionary<NSString *, id> *)payload
            tabID:(NSString *)tabID windowID:(NSString *)windowID
        contextID:(NSString *)contextID profileID:(NSString *)profileID {
  NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
  shaar_event event = {};
  event.size = sizeof(event);
  event.kind = kind;
  event.profile_id = ARCPrivateShaarBytes(profileID);
  event.session_id = ARCPrivateShaarBytes(contextID);
  event.window_id = ARCPrivateShaarBytes(windowID);
  event.tab_id = ARCPrivateShaarBytes(tabID);
  event.payload_json = {(const char *)data.bytes, data.length};
  [_runtime receiveEvent:&event];
}
@end

@interface ARCShaarRuntime (QuitFailSafeProbe)
- (void)startQuitFailSafe;
@end

@interface ARCQuitFailSafeRuntime : ARCShaarRuntime
@property(nonatomic) NSTimeInterval now;
/// The checks that wait, each with the time at which it is due.
@property(nonatomic, readonly) NSMutableArray<NSDictionary *> *timers;
@property(nonatomic, readonly) NSUInteger endCount;
@end

@implementation ARCQuitFailSafeRuntime
- (instancetype)init {
  if ((self = [super init])) _timers = [NSMutableArray array];
  return self;
}
- (void)after:(NSTimeInterval)delay run:(dispatch_block_t)check {
  [_timers addObject:@{@"due": @(_now + delay), @"check": check}];
}
- (void)endStalledQuit { _endCount += 1; }
- (BOOL)shaarSubmit:(shaar_operation)operation profileID:(NSString *)profileID
              tabID:(NSString *)tabID payload:(NSDictionary *)payload
         completion:(void (^)(NSDictionary *, NSError *))completion {
  return YES;
}
@end

static NSString *const kQuitProbeProfile = @"OWNED-PROFILE";
static NSString *const kQuitProbeWindow = @"OWNED-WINDOW";

@implementation ARCQuitFailSafeProbe {
  ARCQuitFailSafeRuntime *_runtime;
  NSMutableArray<NSString *> *_tabIDs;
}

- (instancetype)initWithPages:(NSUInteger)pages {
  if (!(self = [super init])) return nil;
  _runtime = [ARCQuitFailSafeRuntime new];
  _runtime.onJavaScriptDialogRequest = ^(NSDictionary *request) {};
  _tabIDs = [NSMutableArray array];
  NSMutableDictionary *tabs = [NSMutableDictionary dictionary];
  NSMutableDictionary *profiles = [NSMutableDictionary dictionary];
  NSMutableDictionary *windows = [NSMutableDictionary dictionary];
  for (NSUInteger page = 0; page < pages; page++) {
    NSString *tabID = NSUUID.UUID.UUIDString;
    [_tabIDs addObject:tabID];
    tabs[tabID] = [NSValue valueWithPointer:(void *)1];
    profiles[tabID] = kQuitProbeProfile;
    windows[tabID] = kQuitProbeWindow;
  }
  [self setObject:tabs ivar:"_shaarTabs"];
  [self setObject:profiles ivar:"_shaarTabProfiles"];
  [self setObject:windows ivar:"_shaarTabWindows"];
  [self setObject:[NSMutableDictionary dictionary] ivar:"_shaarJavaScriptDialogRequests"];
  [self setObject:[NSMutableSet set] ivar:"_shaarBeforeUnloadRequests"];
  auto address = static_cast<uint8_t *>((__bridge void *)_runtime);
  Class owner = ARCShaarRuntime.class;
  *reinterpret_cast<BOOL *>(address + ivar_getOffset(
      class_getInstanceVariable(owner, "_shaarJavaScriptDialogsAvailable"))) = YES;
  // The fail-safe only asks whether there is an engine.
  *reinterpret_cast<void **>(address + ivar_getOffset(
      class_getInstanceVariable(owner, "_shaarEngine"))) = (void *)1;
  return self;
}

- (void)setObject:(id)object ivar:(const char *)name {
  object_setIvar(_runtime, class_getInstanceVariable(ARCShaarRuntime.class, name), object);
}

- (void)sendKind:(shaar_event_kind)kind payload:(NSDictionary *)payload {
  NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
  NSString *tabID = _tabIDs.firstObject ?: @"";
  shaar_event event = {};
  event.size = sizeof(event);
  event.kind = kind;
  event.profile_id = {kQuitProbeProfile.UTF8String, kQuitProbeProfile.length};
  event.window_id = {kQuitProbeWindow.UTF8String, kQuitProbeWindow.length};
  event.tab_id = {tabID.UTF8String, tabID.length};
  event.payload_json = {(const char *)data.bytes, data.length};
  [_runtime receiveEvent:&event];
}

- (NSUInteger)endCount { return _runtime.endCount; }

- (void)quit {
  [self sendKind:SHAAR_EVENT_ENGINE payload:@{@"kind": @"engine.quitRequested"}];
  [_runtime startQuitFailSafe];
}

- (void)askToLeave:(NSString *)question {
  [self sendKind:SHAAR_EVENT_JAVASCRIPT_DIALOG
         payload:@{@"kind": @"javascriptDialogRequested", @"schemaVersion": @1,
                   @"id": question, @"dialogType": @"beforeUnload"}];
}

- (void)answer:(NSString *)question leave:(BOOL)leave {
  [_runtime resolveJavaScriptDialogRequestID:question accepted:leave input:nil];
}

- (void)dismiss:(NSString *)question {
  [self sendKind:SHAAR_EVENT_JAVASCRIPT_DIALOG
         payload:@{@"kind": @"javascriptDialogDismissed", @"schemaVersion": @1, @"id": question}];
}

- (void)endTab {
  [self sendKind:SHAAR_EVENT_TAB payload:@{@"kind": @"closed"}];
  [_tabIDs removeObjectAtIndex:0];
}

- (void)cancelQuit {
  [self sendKind:SHAAR_EVENT_ENGINE payload:@{@"kind": @"engine.quitCancelled"}];
}

- (void)passSeconds:(NSTimeInterval)seconds {
  _runtime.now += seconds;
  for (NSDictionary *timer in [_runtime.timers copy]) {
    if ([timer[@"due"] doubleValue] > _runtime.now) continue;
    [_runtime.timers removeObject:timer];
    dispatch_block_t check = timer[@"check"];
    check();
  }
}
@end
