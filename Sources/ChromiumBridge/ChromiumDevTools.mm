// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "ChromiumRuntimeInternal.h"
#import "ChromiumShaarRuntimeInternal.h"
#import "ChromiumShaarPrivateSupport.h"
#import <CoreFoundation/CoreFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <climits>
#include <dlfcn.h>
#include <cstring>
#include "../../ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h"
#import "ChromiumShaarReplyRegistry.h"

// Build with the pinned layer header while an engine built with patch 0190
// provides ABI 1.28 and SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION = 4.
#if SHAAR_ENGINE_ABI_MINOR >= 28
static constexpr NSUInteger kShaarDevToolsCapabilityAutomation =
    SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION;
#else
static constexpr NSUInteger kShaarDevToolsCapabilityAutomation = 4;
#endif

using DevToolsCompletion = void (^)(NSDictionary *, NSError *);

@interface ARCShaarRuntime (DevToolsDecoding)
+ (void)decodeDevToolsPayload:(NSData *)payload completion:(DevToolsCompletion)completion;
- (dispatch_queue_t)devToolsDecodeQueueForTabID:(NSString *)tabID;
- (void)decodeDevToolsPayload:(NSData *)payload
                     forTabID:(NSString *)tabID
                   completion:(DevToolsCompletion)completion;
@end

namespace {
char kShaarFrontendViews;
char kShaarDockTabs;
char kShaarDecodeQueues;

NSMutableDictionary<NSString *, dispatch_queue_t> *ShaarDecodeQueues(ARCShaarRuntime *runtime) {
  NSMutableDictionary *queues = objc_getAssociatedObject(runtime, &kShaarDecodeQueues);
  if (!queues) {
    queues = [NSMutableDictionary dictionary];
    objc_setAssociatedObject(runtime, &kShaarDecodeQueues, queues, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return queues;
}

NSMutableDictionary<NSString *, NSView *> *ShaarFrontendViews(ARCShaarRuntime *runtime) {
  NSMutableDictionary *views = objc_getAssociatedObject(runtime, &kShaarFrontendViews);
  if (!views) {
    views = [NSMutableDictionary dictionary];
    objc_setAssociatedObject(runtime, &kShaarFrontendViews, views, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return views;
}

NSMutableSet<NSString *> *ShaarDockTabs(ARCShaarRuntime *runtime) {
  NSMutableSet *tabs = objc_getAssociatedObject(runtime, &kShaarDockTabs);
  if (!tabs) {
    tabs = [NSMutableSet set];
    objc_setAssociatedObject(runtime, &kShaarDockTabs, tabs, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return tabs;
}

NSError *ShaarDevToolsError(NSString *message) {
  return [NSError errorWithDomain:@"org.arcusis.shaar.engine.devtools" code:1
                         userInfo:@{NSLocalizedDescriptionKey: message ?: @"DevTools request failed."}];
}

NSString *ShaarErrorMessage(shaar_bytes bytes) {
  if (!bytes.data || !bytes.size) return @"DevTools request failed.";
  return [[NSString alloc] initWithBytes:bytes.data length:bytes.size
                               encoding:NSUTF8StringEncoding] ?: @"DevTools request failed.";
}

NSError *ShaarDevToolsEngineError(shaar_error_code code, shaar_bytes message) {
  return [NSError errorWithDomain:@"org.arcusis.shaar.engine.devtools" code:code
                         userInfo:@{NSLocalizedDescriptionKey: ShaarErrorMessage(message)}];
}

// Protocol method to `shaar_devtools_command` ID. The values are copied from the
// enum in the patched shaar_engine.h and never derived from list position.
// Tests/EngineMigrationTests/test_devtools_command_ids.py compares every entry
// with the engine's command table. Page.handleJavaScriptDialog (45) is not sent by the app.
NSDictionary<NSString *, NSNumber *> *ShaarDevToolsCommandIDs() {
  static NSDictionary<NSString *, NSNumber *> *commandIDs;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    commandIDs = @{
      @"Runtime.evaluate": @1,
      @"Runtime.releaseObject": @2,
      @"Runtime.getProperties": @3,
      @"Runtime.releaseObjectGroup": @4,
      @"DOM.enable": @5,
      @"DOM.getDocument": @6,
      @"DOM.requestNode": @7,
      @"DOM.getBoxModel": @8,
      @"CSS.enable": @9,
      @"CSS.getPlatformFontsForNode": @10,
      @"CSS.getBackgroundColors": @11,
      @"CSS.getMatchedStylesForNode": @12,
      @"CSS.getComputedStyleForNode": @13,
      @"CSS.getStyleSheetText": @14,
      @"Page.enable": @15,
      @"Page.getResourceTree": @16,
      @"Page.getResourceContent": @17,
      @"Page.captureScreenshot": @18,
      @"Overlay.enable": @19,
      @"Overlay.disable": @20,
      @"Overlay.setShowGridOverlays": @21,
      @"Overlay.setShowFlexOverlays": @22,
      @"Overlay.getGridHighlightObjectsForTest": @23,
      @"DOM.describeNode": @24,
      @"Accessibility.getPartialAXTree": @25,
      @"Emulation.setDeviceMetricsOverride": @26,
      @"Emulation.clearDeviceMetricsOverride": @27,
      @"Network.enable": @28,
      @"Network.emulateNetworkConditions": @29,
      @"Emulation.setCPUThrottlingRate": @30,
      @"Emulation.setGeolocationOverride": @31,
      @"Emulation.clearGeolocationOverride": @32,
      @"Emulation.setTimezoneOverride": @33,
      @"Emulation.setLocaleOverride": @34,
      @"Emulation.setUserAgentOverride": @35,
      @"Emulation.setEmulatedMedia": @36,
      @"Performance.enable": @37,
      @"Performance.getMetrics": @38,
      @"Page.addScriptToEvaluateOnNewDocument": @39,
      @"Page.removeScriptToEvaluateOnNewDocument": @40,
      @"Network.getCookies": @41,
      @"Network.setCookie": @42,
      @"Network.deleteCookies": @43,
      @"Emulation.setSafeAreaInsetsOverride": @44,
      @"DOM.requestChildNodes": @46,
      @"DOM.setAttributeValue": @47,
      @"DOM.removeAttribute": @48,
      @"DOM.setNodeValue": @49,
      @"DOM.removeNode": @50,
      @"DOM.setOuterHTML": @51,
      @"DOM.moveTo": @52,
      @"DOM.markUndoableState": @53,
      @"DOM.undo": @54,
      @"DOM.performSearch": @55,
      @"DOM.getSearchResults": @56,
      @"DOM.discardSearchResults": @57,
      @"Overlay.highlightNode": @58,
      @"Overlay.hideHighlight": @59,
      @"DOM.resolveNode": @60,
      @"Runtime.callFunctionOn": @61,
      @"DOM.getOuterHTML": @62,
      @"Page.disable": @63,
      @"CSS.forcePseudoState": @64,
      @"Emulation.setTouchEmulationEnabled": @65,
      @"Overlay.setShowPaintRects": @66,
      @"Overlay.setShowLayoutShiftRegions": @67,
      @"Overlay.setShowFPSCounter": @68,
      @"Network.setCacheDisabled": @69,
      @"Emulation.setIdleOverride": @70,
      @"Emulation.clearIdleOverride": @71,
      @"Profiler.startPreciseCoverage": @72,
      @"Profiler.takePreciseCoverage": @73,
      @"Profiler.stopPreciseCoverage": @74,
      @"CSS.startRuleUsageTracking": @75,
      @"CSS.stopRuleUsageTracking": @76,
      @"HeapProfiler.takeHeapSnapshot": @77,
      @"HeapProfiler.startTrackingHeapObjects": @78,
      @"HeapProfiler.stopTrackingHeapObjects": @79,
      @"DOMDebugger.getEventListeners": @80,
      @"Profiler.enable": @81,
      @"Input.dispatchMouseEvent": @82,
      @"Input.dispatchKeyEvent": @83,
      @"Input.insertText": @84,
      @"DOM.setFileInputFiles": @85,
      @"Accessibility.enable": @86,
      @"Accessibility.getFullAXTree": @87,
      @"DOM.focus": @88,
      @"DOM.scrollIntoViewIfNeeded": @89,
      @"Emulation.setFocusEmulationEnabled": @90,
      @"DOM.getNodeForLocation": @91,
      @"Page.getLayoutMetrics": @92
    };
  });
  return commandIDs;
}

NSUInteger ShaarDevToolsCommandID(NSString *method) {
  NSNumber *commandID = ShaarDevToolsCommandIDs()[method];
  return commandID ? commandID.unsignedIntegerValue : NSNotFound;
}

void FinishDevToolsReply(DevToolsCompletion completion, NSDictionary *reply, NSError *error) {
  // Deliver through the main run loop rather than dispatch_get_main_queue() so
  // callers spinning a nested CFRunLoop (such as modal tracking or synchronous
  // probes) still receive replies, and main-thread callers never overtake
  // earlier replies already queued for the same tab.
  CFRunLoopRef mainRunLoop = CFRunLoopGetMain();
  CFRunLoopPerformBlock(mainRunLoop, kCFRunLoopCommonModes, ^{
    completion(reply, error);
  });
  CFRunLoopWakeUp(mainRunLoop);
}

void FinishDevToolsReplyOnQueue(dispatch_queue_t queue, DevToolsCompletion completion,
                                NSDictionary *reply, NSError *error) {
  dispatch_async(queue, ^{
    FinishDevToolsReply(completion, reply, error);
  });
}

// Consume the borrowed bytes on the calling thread. The generic callback would first
// copy an off-main reply and send it to the main thread just to be copied back out.
void ReceiveDevToolsReply(void *context, const shaar_result *result) {
  auto handler = ARCShaarRepliesInternal::ShaarReplies().Take(reinterpret_cast<uintptr_t>(context));
  if (handler) handler(result);
}

void DecodeDevToolsReply(NSData *data, DevToolsCompletion completion) {
  NSDictionary *envelope = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (![envelope isKindOfClass:NSDictionary.class] || ![envelope[@"schemaVersion"] isEqual:@1]) {
    FinishDevToolsReply(completion, nil, ShaarDevToolsError(@"DevTools returned an invalid reply."));
    return;
  }
  NSDictionary *result = envelope[@"result"];
  FinishDevToolsReply(completion, [result isKindOfClass:NSDictionary.class] ? result : envelope, nil);
}

void DecodeDevToolsPayloadOnQueue(NSData *payload, dispatch_queue_t queue,
                                  DevToolsCompletion completion) {
  // Decode every reply off the main thread on the tab's serial queue so concurrent tabs decode in
  // parallel without stalling the UI thread while preserving strict FIFO order within each tab.
  // The engine owns the payload only until the callback returns; an immutable NSData can return
  // itself from -copy, so copy explicitly.
  NSData *owned = [NSData dataWithBytes:payload.bytes length:payload.length];
  dispatch_async(queue, ^{
    @autoreleasepool {
      DecodeDevToolsReply(owned, completion);
    }
  });
}

void IgnoreShaarDevToolsReply(void *, const shaar_result *) {}

BOOL SubmitShaarDevTools(ARCShaarRuntime *runtime, shaar_scope scope,
                         shaar_window *window, shaar_tab *tab, NSString *tabID,
                         NSUInteger operation, NSDictionary *payload,
                         void (^completion)(NSDictionary *, NSError *)) {
  static auto submit = reinterpret_cast<decltype(&shaar_submit)>(dlsym(RTLD_DEFAULT, "shaar_submit"));
  NSData *json = nil;
  @try {
    if (payload) json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
  } @catch (NSException *exception) {
    // Foundation raises for unsupported objects, even with an NSError out parameter.
    if (![exception.name isEqual:NSInvalidArgumentException]) @throw;
  }
  if (!json) {
    if (completion) completion(nil, ShaarDevToolsError(@"Invalid DevTools request payload."));
    return NO;
  }
  if (!submit || ![runtime privateEngineHandle]) {
    if (completion) completion(nil, ShaarDevToolsError(@"Shaar DevTools is unavailable."));
    return NO;
  }
  uint64_t requestID = [runtime nextRequestID];
  if (!requestID || requestID > INT_MAX) {
    if (completion) completion(nil, ShaarDevToolsError(@"Shaar DevTools request ID is unavailable."));
    return NO;
  }
  // A nil completion still submits. The engine reply goes to a no-op callback.
  uintptr_t token = 0;
  shaar_reply_fn callback = IgnoreShaarDevToolsReply;
  if (completion) {
    dispatch_queue_t decodeQueue = [runtime devToolsDecodeQueueForTabID:tabID];
    token = ARCShaarRepliesInternal::ShaarReplies().Insert(^(const shaar_result *result) {
      if (!result) {
        FinishDevToolsReplyOnQueue(decodeQueue, completion, nil,
                                   ShaarDevToolsError(@"DevTools returned no reply."));
        return;
      }
      if (result->size < sizeof(*result) || result->error.size < sizeof(result->error)) {
        FinishDevToolsReplyOnQueue(decodeQueue, completion, nil,
                                   ShaarDevToolsError(@"DevTools returned an invalid result."));
        return;
      }
      if (result->error.code != SHAAR_OK) {
        FinishDevToolsReplyOnQueue(decodeQueue, completion, nil,
                                   ShaarDevToolsEngineError(result->error.code, result->error.message));
        return;
      }
      const auto bytes = result->payload_json;
      if (!bytes.data || !bytes.size) {
        FinishDevToolsReplyOnQueue(decodeQueue, completion, nil,
                                   ShaarDevToolsError(@"DevTools returned an invalid reply."));
        return;
      }
      NSData *payload = [NSData dataWithBytesNoCopy:const_cast<char *>(bytes.data)
                                             length:bytes.size freeWhenDone:NO];
      DecodeDevToolsPayloadOnQueue(payload, decodeQueue, completion);
    });
    callback = ReceiveDevToolsReply;
  }
  void *context = reinterpret_cast<void *>(token);
  shaar_error error = {};
  error.size = sizeof(error);
  shaar_error_code status = submit([runtime privateEngineHandle], scope, window, tab,
      static_cast<shaar_operation>(operation), {(const char *)json.bytes, json.length},
      requestID, callback, context, &error);
  if (status != SHAAR_OK) {
    if (token) ARCShaarRepliesInternal::ShaarReplies().Take(token);
    if (completion) completion(nil, ShaarDevToolsEngineError(status, error.message));
    return NO;
  }
  return YES;
}

}  // namespace

@implementation ARCShaarRuntime (DevToolsDecoding)

- (dispatch_queue_t)devToolsDecodeQueueForTabID:(NSString *)tabID {
  NSAssert(NSThread.isMainThread, @"DevTools decode queues require the main thread");
  NSString *key = tabID.length ? tabID : @"";
  NSMutableDictionary<NSString *, dispatch_queue_t> *queues = ShaarDecodeQueues(self);
  dispatch_queue_t queue = queues[key];
  if (!queue) {
    dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
    NSString *label = [NSString stringWithFormat:@"org.arcusis.shaar.devtools.decode.%@", key];
    queue = dispatch_queue_create(label.UTF8String, attr);
    queues[key] = queue;
  }
  return queue;
}

- (void)decodeDevToolsPayload:(NSData *)payload
                     forTabID:(NSString *)tabID
                   completion:(DevToolsCompletion)completion {
  DecodeDevToolsPayloadOnQueue(payload, [self devToolsDecodeQueueForTabID:tabID], completion);
}

+ (void)decodeDevToolsPayload:(NSData *)payload completion:(DevToolsCompletion)completion {
  static dispatch_queue_t fallbackQueue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
    fallbackQueue = dispatch_queue_create("org.arcusis.shaar.devtools.decode.shared", attr);
  });
  DecodeDevToolsPayloadOnQueue(payload, fallbackQueue, completion);
}

@end

@interface ARCShaarRuntime (NativeFrontend)
- (NSView *)shaarNativeFrontendViewForTabID:(NSString *)tabID
                                 profileID:(NSString *)profileID windowID:(NSString *)windowID;
@end

@implementation ARCChromiumRuntime (ViewportTransport)

- (void)viewportRequest:(ARCViewportOperation)operation payload:(NSDictionary *)payload
                    tabID:(NSString *)tabID profileID:(NSString *)profileID
                 windowID:(NSString *)windowID
               completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> *, NSError *))completion {
  completion(nil, ShaarDevToolsError(@"Shaar engine unavailable."));
}

@end

@implementation ARCShaarRuntime (DevToolsTransport)

- (void)pageRecordRequest:(ARCPageRecordOperation)operation payload:(NSDictionary *)payload
                    tabID:(NSString *)tabID profileID:(NSString *)profileID
                 windowID:(NSString *)windowID
               completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> *, NSError *))completion {
  NSUInteger engineOperation = 0;
  switch (operation) {
    case ARCPageRecordOperationOpen: engineOperation = SHAAR_OP_DEVTOOLS_PANEL_OPEN; break;
    case ARCPageRecordOperationClose: engineOperation = SHAAR_OP_DEVTOOLS_PANEL_CLOSE; break;
    case ARCPageRecordOperationResponseBody:
      engineOperation = SHAAR_OP_DEVTOOLS_PANEL_GET_RESPONSE_BODY; break;
    case ARCPageRecordOperationPhase2Command:
      engineOperation = SHAAR_OP_DEVTOOLS_PANEL_PHASE2_COMMAND; break;
    default:
      completion(nil, ShaarDevToolsError(@"Invalid page record operation."));
      return;
  }
  NSMutableDictionary *request = [payload mutableCopy];
  request[@"schemaVersion"] = @1;
  [self shaarDevToolsSubmit:engineOperation tabID:tabID profileID:profileID windowID:windowID
                    payload:request completion:completion];
}

- (void)viewportRequest:(ARCViewportOperation)operation payload:(NSDictionary *)payload
                    tabID:(NSString *)tabID profileID:(NSString *)profileID
                 windowID:(NSString *)windowID
               completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> *, NSError *))completion {
  NSUInteger engineOperation = 0;
  switch (operation) {
    case ARCViewportOperationOpen: engineOperation = SHAAR_OP_DEVTOOLS_VIEWPORT_OPEN; break;
    case ARCViewportOperationClose: engineOperation = SHAAR_OP_DEVTOOLS_VIEWPORT_CLOSE; break;
    case ARCViewportOperationAdd: engineOperation = SHAAR_OP_DEVTOOLS_VIEWPORT_ADD; break;
    case ARCViewportOperationRemove: engineOperation = SHAAR_OP_DEVTOOLS_VIEWPORT_REMOVE; break;
    case ARCViewportOperationAction: engineOperation = SHAAR_OP_DEVTOOLS_VIEWPORT_ACTION; break;
    case ARCViewportOperationFrame: engineOperation = SHAAR_OP_DEVTOOLS_VIEWPORT_FRAME; break;
    default:
      completion(nil, ShaarDevToolsError(@"Invalid viewport operation."));
      return;
  }
  NSMutableDictionary *request = [payload mutableCopy];
  request[@"schemaVersion"] = @1;
  [self shaarDevToolsSubmit:engineOperation tabID:tabID profileID:profileID windowID:windowID
                    payload:request completion:completion];
}

- (void)agentBridgeRequest:(NSUInteger)operation forTabID:(NSString *)tabID
                 profileID:(NSString *)profileID windowID:(NSString *)windowID
                completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> *, NSError *))completion {
  if (operation != SHAAR_OP_DEVTOOLS_CONTROL_ENABLE &&
      operation != SHAAR_OP_DEVTOOLS_CONTROL_DISABLE &&
      operation != SHAAR_OP_DEVTOOLS_CONTROL_STATUS) {
    completion(nil, ShaarDevToolsError(@"This agent bridge operation is unavailable."));
    return;
  }
  [self shaarDevToolsSubmit:operation tabID:tabID profileID:profileID windowID:windowID
                   payload:@{@"schemaVersion": @1} completion:completion];
}

- (NSString *)shaarDevToolsProfileIDForTabID:(NSString *)tabID {
  NSString *profileID = [self shaarProfileIDForTabID:tabID];
  NSString *windowID = [self shaarWindowIDForTabID:tabID];
  return [self shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]
    ? profileID : nil;
}

- (BOOL)shaarDevToolsOwnsTabID:(NSString *)tabID profileID:(NSString *)profileID
                    windowID:(NSString *)windowID {
  if (!tabID.length || !profileID.length || !windowID.length) return NO;
  return [self shaarEngineHandle] && [[self shaarProfileIDForTabID:tabID] isEqual:profileID] &&
         [[self shaarWindowIDForTabID:tabID] isEqual:windowID] &&
         [self shaarTabHandleForID:tabID] && [self shaarWindowHandleForID:windowID] &&
         [self shaarProfileHandleForID:profileID];
}

- (BOOL)shaarDevToolsSubmit:(NSUInteger)operation tabID:(NSString *)tabID
                 profileID:(NSString *)profileID windowID:(NSString *)windowID
                   payload:(NSDictionary *)payload
                completion:(void (^)(NSDictionary *, NSError *))completion {
  NSAssert(NSThread.isMainThread, @"Shaar DevTools requires the main thread");
  if (![self shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]) {
    if (completion) completion(nil, ShaarDevToolsError(@"The DevTools target is no longer available."));
    return NO;
  }
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = [self shaarProfileHandleForID:profileID];
  auto *window = [self shaarWindowHandleForID:windowID];
  auto *tab = [self shaarTabHandleForID:tabID];
  return SubmitShaarDevTools(self, scope, window, tab, tabID, operation, payload, completion);
}

- (void)forgetDevToolsDecodeQueueForTabID:(NSString *)tabID {
  if (!tabID.length) return;
  NSMutableDictionary<NSString *, dispatch_queue_t> *queues =
      objc_getAssociatedObject(self, &kShaarDecodeQueues);
  [queues removeObjectForKey:tabID];
}

- (void)shaarDevToolsCall:(NSString *)method params:(NSDictionary *)params
              capability:(NSUInteger)capability tabID:(NSString *)tabID
               profileID:(NSString *)profileID windowID:(NSString *)windowID
              completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> *, NSError *))completion {
  if (capability == kShaarDevToolsCapabilityAutomation && !self.automationSupported) {
    if (completion) {
      completion(nil, [NSError errorWithDomain:@"org.arcusis.shaar.engine.devtools"
                                          code:SHAAR_UNSUPPORTED_CAPABILITY
                                      userInfo:@{NSLocalizedDescriptionKey: @"Automation requires engine ABI 1.28 or newer."}]);
    }
    return;
  }
  NSUInteger command = ShaarDevToolsCommandID(method);
  if (command == NSNotFound || (capability != SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR &&
                             capability != SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER &&
                             capability != kShaarDevToolsCapabilityAutomation)) {
    if (completion) completion(nil, ShaarDevToolsError(@"This DevTools command is unavailable."));
    return;
  }
  NSDictionary *payload = @{@"schemaVersion": @1, @"capability": @(capability),
                            @"command": @(command), @"params": params ?: @{}};
  [self shaarDevToolsSubmit:SHAAR_OP_DEVTOOLS_CALL tabID:tabID profileID:profileID
                   windowID:windowID payload:payload completion:completion];
}

- (void)automationCall:(NSString *)method params:(NSDictionary *)params tabID:(NSString *)tabID
             profileID:(NSString *)profileID windowID:(NSString *)windowID
            completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> *, NSError *))completion {
  NSAssert(NSThread.isMainThread, @"Shaar DevTools automation requires the main thread");
  if (!self.automationSupported) {
    if (completion) {
      completion(nil, [NSError errorWithDomain:@"org.arcusis.shaar.engine.devtools"
                                          code:SHAAR_UNSUPPORTED_CAPABILITY
                                      userInfo:@{NSLocalizedDescriptionKey: @"Automation requires engine ABI 1.28 or newer."}]);
    }
    return;
  }
  if (![self shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]) {
    if (completion) {
      completion(nil, ShaarDevToolsError(@"The automation target is no longer available."));
    }
    return;
  }
  __weak ARCShaarRuntime *weakSelf = self;
  [self shaarDevToolsCall:method params:params capability:kShaarDevToolsCapabilityAutomation
                    tabID:tabID profileID:profileID windowID:windowID
               completion:^(NSDictionary *result, NSError *error) {
    if (!error && ![weakSelf shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]) {
      if (completion) completion(nil, ShaarDevToolsError(@"The automation target changed."));
      return;
    }
    if (completion) completion(result, error);
  }];
}

- (void)shaarPrivateDevToolsCall:(NSString *)method params:(NSDictionary *)params
                     capability:(NSUInteger)capability tabID:(NSString *)tabID
                       windowID:(NSString *)windowID contextID:(NSString *)contextID
                     completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> *, NSError *))completion {
  NSAssert(NSThread.isMainThread, @"Shaar DevTools requires the main thread");
  NSUInteger command = ShaarDevToolsCommandID(method);
  if (command == NSNotFound || (capability != SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR &&
                             capability != SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER)) {
    completion(nil, ShaarDevToolsError(@"This DevTools command is unavailable."));
    return;
  }
  NSDictionary *payload = @{@"schemaVersion": @1, @"capability": @(capability),
                            @"command": @(command), @"params": params ?: @{}};
  [self shaarPrivateDevToolsSubmit:SHAAR_OP_DEVTOOLS_CALL tabID:tabID
                         windowID:windowID contextID:contextID payload:payload completion:completion];
}

- (BOOL)shaarPrivateDevToolsSubmit:(NSUInteger)operation tabID:(NSString *)tabID
                        windowID:(NSString *)windowID contextID:(NSString *)contextID
                         payload:(NSDictionary *)payload
                      completion:(void (^)(NSDictionary *, NSError *))completion {
  if (![self privateTabOwned:tabID windowID:windowID contextID:contextID]) {
    completion(nil, ShaarDevToolsError(@"The private DevTools target is no longer available."));
    return NO;
  }
  NSDictionary *state = ARCPrivateShaarState(self);
  NSDictionary *context = state[@"contexts"][contextID];
  NSDictionary *window = state[@"windows"][windowID];
  NSDictionary *tab = state[@"tabs"][tabID];
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.private_session = static_cast<shaar_private_session *>(
      [context[@"session"] pointerValue]);
  auto *windowHandle = static_cast<shaar_window *>([window[@"handle"] pointerValue]);
  auto *tabHandle = static_cast<shaar_tab *>([tab[@"handle"] pointerValue]);
  return SubmitShaarDevTools(self, scope, windowHandle, tabHandle, tabID,
                             operation, payload, completion);
}

- (void)toggleDevToolsForPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                          contextID:(NSString *)contextID
                         completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError *))completion {
  NSDictionary *payload = @{@"schemaVersion": @1};
  [self shaarPrivateDevToolsSubmit:SHAAR_OP_DEVTOOLS_UI_STATE tabID:tabID
                         windowID:windowID contextID:contextID payload:payload
                      completion:^(NSDictionary *result, NSError *error) {
    if (error) { completion(error); return; }
    if (![result[@"open"] isKindOfClass:NSNumber.class]) {
      completion(ShaarDevToolsError(@"DevTools returned an invalid reply."));
      return;
    }
    NSUInteger operation = [result[@"open"] boolValue] ? SHAAR_OP_DEVTOOLS_UI_CLOSE : SHAAR_OP_DEVTOOLS_UI_SHOW;
    [self shaarPrivateDevToolsSubmit:operation tabID:tabID windowID:windowID
                          contextID:contextID payload:payload
                         completion:^(NSDictionary *reply, NSError *failure) { completion(failure); }];
  }];
}

- (NSView *)devToolsViewForTabID:(NSString *)tabID {
  if (!tabID.length) return nil;
  NSString *profileID = [self shaarProfileIDForTabID:tabID];
  NSString *windowID = [self shaarWindowIDForTabID:tabID];
  if (![self shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID]) {
    [ShaarFrontendViews(self) removeObjectForKey:tabID];
    [ShaarDockTabs(self) removeObject:tabID];
    return nil;
  }
  NSView *native = [self shaarNativeFrontendViewForTabID:tabID
                                             profileID:profileID windowID:windowID];
  if (native) [ShaarDockTabs(self) addObject:tabID];
  if ([ShaarDockTabs(self) containsObject:tabID]) return native;
  // An engine without shaar_devtools_frontend_view opens an undocked native
  // window and exposes no view.
  return ShaarFrontendViews(self)[tabID];
}

- (NSView *)shaarNativeFrontendViewForTabID:(NSString *)tabID
                                 profileID:(NSString *)profileID windowID:(NSString *)windowID {
  static auto frontend = reinterpret_cast<decltype(&shaar_devtools_frontend_view)>(
      dlsym(RTLD_DEFAULT, "shaar_devtools_frontend_view"));
  if (!frontend) return nil;
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = [self shaarProfileHandleForID:profileID];
  auto *window = [self shaarWindowHandleForID:windowID];
  auto *tab = [self shaarTabHandleForID:tabID];
  if (!scope.profile || !window || !tab) return nil;
  return (__bridge NSView *)frontend([self shaarEngineHandle], scope, window, tab);
}

- (BOOL)showDevToolsForTabID:(NSString *)tabID {
  NSString *profileID = [self shaarProfileIDForTabID:tabID];
  NSString *windowID = [self shaarWindowIDForTabID:tabID];
  BOOL accepted = [self shaarDevToolsSubmit:SHAAR_OP_DEVTOOLS_UI_SHOW tabID:tabID
                                 profileID:profileID windowID:windowID
                                   payload:@{@"schemaVersion": @1}
                                completion:^(NSDictionary *result, NSError *error) {
    if (error) {
      [ShaarFrontendViews(self) removeObjectForKey:tabID];
      if (self.onNotice) self.onNotice(error.localizedDescription);
      return;
    }
    ShaarFrontendViews(self)[tabID] = [NSView new];
    if ([self shaarNativeFrontendViewForTabID:tabID profileID:profileID windowID:windowID]) {
      [ShaarDockTabs(self) addObject:tabID];
    }
  }];
  return accepted;
}

- (void)toggleDevToolsForTabID:(NSString *)tabID
                   completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError *))completion {
  NSString *profileID = [self shaarProfileIDForTabID:tabID];
  NSString *windowID = [self shaarWindowIDForTabID:tabID];
  NSDictionary *payload = @{@"schemaVersion": @1};
  [self shaarDevToolsSubmit:SHAAR_OP_DEVTOOLS_UI_STATE tabID:tabID profileID:profileID
                   windowID:windowID payload:payload
                 completion:^(NSDictionary *result, NSError *error) {
    if (error) { completion(error); return; }
    if (![result[@"open"] isKindOfClass:NSNumber.class]) {
      completion(ShaarDevToolsError(@"DevTools returned an invalid reply."));
      return;
    }
    BOOL open = ![result[@"open"] boolValue];
    NSUInteger operation = open ? SHAAR_OP_DEVTOOLS_UI_SHOW : SHAAR_OP_DEVTOOLS_UI_CLOSE;
    [self shaarDevToolsSubmit:operation tabID:tabID profileID:profileID windowID:windowID
                      payload:payload completion:^(NSDictionary *reply, NSError *failure) {
      if (!failure) {
        if (open) {
          ShaarFrontendViews(self)[tabID] = [NSView new];
          if ([self shaarNativeFrontendViewForTabID:tabID
                                         profileID:profileID windowID:windowID]) {
            [ShaarDockTabs(self) addObject:tabID];
          }
        } else {
          [ShaarFrontendViews(self) removeObjectForKey:tabID];
          [ShaarDockTabs(self) removeObject:tabID];
        }
      }
      completion(failure);
    }];
  }];
}

- (BOOL)closeDevToolsForTabID:(NSString *)tabID {
  NSString *profileID = [self shaarProfileIDForTabID:tabID];
  NSString *windowID = [self shaarWindowIDForTabID:tabID];
  NSView *marker = ShaarFrontendViews(self)[tabID];
  BOOL accepted = [self shaarDevToolsSubmit:SHAAR_OP_DEVTOOLS_UI_CLOSE tabID:tabID
                                 profileID:profileID windowID:windowID
                                   payload:@{@"schemaVersion": @1}
                                completion:^(NSDictionary *result, NSError *error) {
    if (error && marker) ShaarFrontendViews(self)[tabID] = marker;
  }];
  if (accepted) {
    [ShaarFrontendViews(self) removeObjectForKey:tabID];
    [ShaarDockTabs(self) removeObject:tabID];
  }
  return accepted;
}

@end
