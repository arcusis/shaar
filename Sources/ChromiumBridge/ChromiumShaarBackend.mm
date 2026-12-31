// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "include/ChromiumBridge.h"
#import "include/ChromiumShaarHttpsOnly.h"
#import "ChromiumRuntimeInternal.h"
#import "ChromiumLocalState.h"
#import "ChromiumHttpsOnly.h"
#import "ChromiumShaarExtensionsInternal.h"
#import "ChromiumShaarPrivateSupport.h"
#import "ChromiumShaarFeatureTransport.h"
#import "ChromiumMediaSession.h"
#import "ChromiumShaarActivation.h"
#import "ChromiumShaarRuntimeInternal.h"


#import <Security/Security.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>

#include <dlfcn.h>
#include <climits>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include <crt_externs.h>

#include "../../ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h"
#import "ChromiumShaarReplyRegistry.h"

// Private to the startup path.
BOOL ARCPrepareLaunchLocalState(NSURL *userDataDirectory);

// Optional for older engine builds that do not emit tab "opened" events.
extern "C" shaar_error_code shaar_tab_find(
    shaar_engine *engine, shaar_bytes window_id, shaar_bytes tab_id,
    shaar_tab **out, shaar_error *error);

// Patch 0072. shaar.28 does not export this; a null pointer skips the reply.
typedef shaar_error_code (*ShaarShareReplyFunction)(const char *request_id, int shared);
// Patch 0073. Older engine builds do not export this; a null pointer skips the reply.
typedef shaar_error_code (*ShaarPrintReplyFunction)(const char *request_id, int accepted);
typedef shaar_error_code (*ShaarExternalAppReplyFunction)(const char *request_id, int accepted);

@implementation ARCRequestedWindowBounds
- (instancetype)initWithContentSize:(NSSize)contentSize hasOrigin:(BOOL)hasOrigin
                             origin:(NSPoint)origin {
  if ((self = [super init])) {
    _contentSize = contentSize;
    _hasOrigin = hasOrigin;
    _origin = origin;
  }
  return self;
}
@end

ARCRequestedWindowBounds *ARCWindowBoundsFromRequest(const shaar_window_request *request) {
  if (!request->has_bounds || request->width <= 0 || request->height <= 0) return nil;
  return [[ARCRequestedWindowBounds alloc]
      initWithContentSize:NSMakeSize(request->width, request->height)
                hasOrigin:request->has_origin != 0
                   origin:NSMakePoint(request->x, request->y)];
}

namespace {

using ShaarSendEventIMP = void (*)(id, SEL, NSEvent *);
ShaarSendEventIMP gOriginalShaarPageHostSendEvent = nullptr;

using ShaarOrderWindowIMP = void (*)(id, SEL, NSWindowOrderingMode, NSInteger);
ShaarOrderWindowIMP gOriginalHiddenBrowserOrderWindow = nullptr;

void ShaarHiddenBrowserOrderWindow(id self, SEL _cmd, NSWindowOrderingMode place,
                                   NSInteger otherWin) {
  if (ARCShaarShouldSuppressHiddenBrowserOrder(place)) {
    return;
  }
  if (gOriginalHiddenBrowserOrderWindow) {
    gOriginalHiddenBrowserOrderWindow(self, _cmd, place, otherWin);
  }
}

BOOL ShaarHiddenBrowserCannotBecomeKeyOrMain(id self, SEL _cmd) {
  return NO;
}

static ARCActivationGuard *gShaarActivationGuard = nil;

void KeepShaarBehindOtherApps(Class hiddenBrowserClass) {
  gShaarActivationGuard = [[ARCActivationGuard alloc] init];
  [gShaarActivationGuard watchApplicationWithCenter:NSNotificationCenter.defaultCenter];
  [gShaarActivationGuard guardWindowClass:hiddenBrowserClass];
  [gShaarActivationGuard
      watchNotificationDelegateClass:NSClassFromString(@"AlertUNNotificationCenterDelegate")];
}

void InstallHiddenBrowserWindowSuppressionGuard(void) {
  Class hiddenBrowserClass = NSClassFromString(@"BrowserNativeWidgetWindow");
  if (!hiddenBrowserClass) return;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    KeepShaarBehindOtherApps(hiddenBrowserClass);
    SEL orderSel = @selector(orderWindow:relativeTo:);
    Method orderMethod = class_getInstanceMethod(hiddenBrowserClass, orderSel);
    if (orderMethod) {
      gOriginalHiddenBrowserOrderWindow =
          reinterpret_cast<ShaarOrderWindowIMP>(method_getImplementation(orderMethod));
      const char *types = method_getTypeEncoding(orderMethod);
      if (!class_addMethod(hiddenBrowserClass, orderSel,
                           reinterpret_cast<IMP>(ShaarHiddenBrowserOrderWindow), types)) {
        method_setImplementation(orderMethod,
                                 reinterpret_cast<IMP>(ShaarHiddenBrowserOrderWindow));
      }
    }
    const SEL keySels[] = { @selector(canBecomeKeyWindow), @selector(canBecomeMainWindow) };
    for (SEL keySel : keySels) {
      Method m = class_getInstanceMethod(hiddenBrowserClass, keySel);
      if (!m) continue;
      const char *types = method_getTypeEncoding(m);
      if (!class_addMethod(hiddenBrowserClass, keySel,
                           reinterpret_cast<IMP>(ShaarHiddenBrowserCannotBecomeKeyOrMain),
                           types)) {
        method_setImplementation(
            m, reinterpret_cast<IMP>(ShaarHiddenBrowserCannotBecomeKeyOrMain));
      }
    }
  });
}

using ShaarCanBecomeKeyOrMainIMP = BOOL (*)(id, SEL);
ShaarCanBecomeKeyOrMainIMP gOriginalNativeWidgetCanBecomeKey = nullptr;
ShaarCanBecomeKeyOrMainIMP gOriginalNativeWidgetCanBecomeMain = nullptr;

BOOL ShaarNativeWidgetCanBecomeKey(id self, SEL _cmd) {
  if ([self isKindOfClass:NSWindow.class] &&
      ARCShaarShouldSuppressStatusSurfaceFocus((NSWindow *)self)) {
    return NO;
  }
  return gOriginalNativeWidgetCanBecomeKey
             ? gOriginalNativeWidgetCanBecomeKey(self, _cmd)
             : NO;
}

BOOL ShaarNativeWidgetCanBecomeMain(id self, SEL _cmd) {
  if ([self isKindOfClass:NSWindow.class] &&
      ARCShaarShouldSuppressStatusSurfaceFocus((NSWindow *)self)) {
    return NO;
  }
  return gOriginalNativeWidgetCanBecomeMain
             ? gOriginalNativeWidgetCanBecomeMain(self, _cmd)
             : NO;
}

void InstallStatusSurfaceFocusGuard(void) {
  Class nativeWidgetClass = NSClassFromString(@"NativeWidgetMacNSWindow");
  if (!nativeWidgetClass) return;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    SEL keySel = @selector(canBecomeKeyWindow);
    Method keyMethod = class_getInstanceMethod(nativeWidgetClass, keySel);
    if (keyMethod) {
      gOriginalNativeWidgetCanBecomeKey =
          reinterpret_cast<ShaarCanBecomeKeyOrMainIMP>(method_getImplementation(keyMethod));
      const char *types = method_getTypeEncoding(keyMethod);
      if (!class_addMethod(nativeWidgetClass, keySel,
                           reinterpret_cast<IMP>(ShaarNativeWidgetCanBecomeKey), types)) {
        method_setImplementation(keyMethod, reinterpret_cast<IMP>(ShaarNativeWidgetCanBecomeKey));
      }
    }
    SEL mainSel = @selector(canBecomeMainWindow);
    Method mainMethod = class_getInstanceMethod(nativeWidgetClass, mainSel);
    if (mainMethod) {
      gOriginalNativeWidgetCanBecomeMain =
          reinterpret_cast<ShaarCanBecomeKeyOrMainIMP>(method_getImplementation(mainMethod));
      const char *types = method_getTypeEncoding(mainMethod);
      if (!class_addMethod(nativeWidgetClass, mainSel,
                           reinterpret_cast<IMP>(ShaarNativeWidgetCanBecomeMain), types)) {
        method_setImplementation(mainMethod,
                                 reinterpret_cast<IMP>(ShaarNativeWidgetCanBecomeMain));
      }
    }
  });
}

void ShaarPageHostWindowSendEvent(id self, SEL _cmd, NSEvent *event) {
  if ([self isKindOfClass:NSWindow.class] &&
      ARCShaarShouldDropRedispatchedKeyEvent((NSWindow *)self, event)) {
    return;
  }
  if (gOriginalShaarPageHostSendEvent) {
    gOriginalShaarPageHostSendEvent(self, _cmd, event);
  }
}

void InstallShaarPageHostWindowRedispatchGuard(NSWindow *window) {
  if (!window) return;
  Class hostClass = object_getClass(window);
  if (!hostClass ||
      ![NSStringFromClass(hostClass) isEqualToString:@"ShaarPageHostWindow"]) {
    return;
  }
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    SEL sel = @selector(sendEvent:);
    Method method = class_getInstanceMethod(hostClass, sel);
    if (!method) return;
    gOriginalShaarPageHostSendEvent =
        reinterpret_cast<ShaarSendEventIMP>(method_getImplementation(method));
    const char *types = method_getTypeEncoding(method);
    if (!class_addMethod(hostClass, sel,
                         reinterpret_cast<IMP>(ShaarPageHostWindowSendEvent), types)) {
      method_setImplementation(method, reinterpret_cast<IMP>(ShaarPageHostWindowSendEvent));
    }
  });
}

NSError *ShaarError(NSString *message) {
  return [NSError errorWithDomain:@"org.arcusis.shaar.engine" code:1
                         userInfo:@{NSLocalizedDescriptionKey: message}];
}

NSError *ShaarStatusError(NSString *message, shaar_error_code status) {
  return [NSError errorWithDomain:@"org.arcusis.shaar.engine" code:status
                         userInfo:@{NSLocalizedDescriptionKey: message}];
}

BOOL ShaarUTF8Field(id value, NSUInteger maxUTF8Length, BOOL required) {
  if (![value isKindOfClass:NSString.class]) return !required && value == nil;
  // Reject oversized strings before encoding. NSString.length alone counts UTF-16 code units.
  if ([(NSString *)value length] > maxUTF8Length) return NO;
  NSData *data = [(NSString *)value dataUsingEncoding:NSUTF8StringEncoding];
  return data && data.length <= maxUTF8Length && (!required || data.length > 0);
}

shaar_bytes Bytes(NSString *value) {
  const char *text = value.UTF8String;
  return {text, text ? std::strlen(text) : 0};
}

NSString *String(shaar_bytes bytes) {
  if (!bytes.data || !bytes.size) return @"";
  return [[NSString alloc] initWithBytes:bytes.data length:bytes.size
                               encoding:NSUTF8StringEncoding] ?: @"";
}

static os_log_t ShaarRequestLog() {
  static os_log_t log = os_log_create("com.arcusis.browser", "EngineRequests");
  return log;
}

// A failed reply keeps the engine's code; the engine's message goes to the debug description,
// since the ABI reserves it for logs (#3849).
static NSError *ShaarResultError(const shaar_result *result, NSString *failure) {
  const shaar_error_code code = ARCShaarRepliesInternal::ShaarResultCode(result);
  if (code == SHAAR_OK) return nil;
  NSString *detail = ARCShaarRepliesInternal::ShaarResultReadable(result)
      ? String(result->error.message) : nil;
  NSMutableDictionary *info = [@{NSLocalizedDescriptionKey: failure} mutableCopy];
  if (detail.length) info[NSDebugDescriptionErrorKey] = detail;
  return [NSError errorWithDomain:@"org.arcusis.shaar.engine" code:code userInfo:info];
}

shaar_error_code RequestAppWindow(
    void *context,
    shaar_bytes profile_id,
    shaar_bytes request_type,
    int user_gesture,
    ARCRequestedWindowBounds *bounds,
    char *window_id_buffer,
    size_t buffer_capacity,
    size_t *window_id_size) {
  if (window_id_size) *window_id_size = 0;
  if (!NSThread.isMainThread || !context || !window_id_buffer ||
      !buffer_capacity || !window_id_size || user_gesture != 1)
    return SHAAR_INVALID_ARGUMENT;
  ARCShaarRuntime *runtime = (__bridge ARCShaarRuntime *)context;
  if (!runtime.onWindowRequest) return SHAAR_CANCELLED;
  NSString *windowID = runtime.onWindowRequest(
      String(profile_id), String(request_type), YES, bounds);
  NSData *bytes = [windowID dataUsingEncoding:NSUTF8StringEncoding];
  if (!bytes.length || bytes.length > buffer_capacity) return SHAAR_CANCELLED;
  std::memcpy(window_id_buffer, bytes.bytes, bytes.length);
  *window_id_size = bytes.length;
  return SHAAR_OK;
}

// Engines before ABI minor 25 call this one and send no bounds.
shaar_error_code ShaarWindowRequestCallback(
    void *context, shaar_bytes profile_id, shaar_bytes request_type, int user_gesture,
    char *window_id_buffer, size_t buffer_capacity, size_t *window_id_size) {
  return RequestAppWindow(context, profile_id, request_type, user_gesture, nil,
                          window_id_buffer, buffer_capacity, window_id_size);
}

shaar_error_code ShaarBoundedWindowRequestCallback(
    void *context, const shaar_window_request *request, char *window_id_buffer,
    size_t buffer_capacity, size_t *window_id_size) {
  if (window_id_size) *window_id_size = 0;
  if (!request || request->size < sizeof(*request)) return SHAAR_INVALID_ARGUMENT;
  return RequestAppWindow(context, request->profile_id, request->request_type,
                          request->user_gesture, ARCWindowBoundsFromRequest(request),
                          window_id_buffer, buffer_capacity, window_id_size);
}

shaar_error EmptyError() {
  shaar_error error = {};
  error.size = sizeof(error);
  return error;
}

static BOOL ARCValidMediaDeviceID(NSString *deviceID) {
  if (![deviceID isKindOfClass:NSString.class]) return NO;
  NSUInteger bytes = [deviceID lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
  return bytes > 0 && bytes <= 512;
}

// Camera and microphone keep the websiteMedia* names. Later prompts use
// websitePermission* with the same payload, so one sheet can answer both.
BOOL ShaarWebsitePermissionEvent(NSString *kind, BOOL *dismissed) {
  if ([kind isEqualToString:@"websiteMediaDismissed"] ||
      [kind isEqualToString:@"websitePermissionDismissed"]) {
    *dismissed = YES;
    return YES;
  }
  if ([kind isEqualToString:@"websiteMediaRequested"] ||
      [kind isEqualToString:@"websitePermissionRequested"]) {
    *dismissed = NO;
    return YES;
  }
  return NO;
}

NSInteger HistoryQueryVisitsPerURL(NSInteger limit) {
  const NSInteger maximumVisitsPerURL = 50;
  const NSInteger pageHeadroom = 5000;
  return MIN(maximumVisitsPerURL, MAX(2, pageHeadroom / limit + 1));
}

// Patch 0069 adds the device chooser at ABI minor 13. This decision is submitted
// only when the loaded engine reports minor 13 or newer.
static const uint32_t kShaarDeviceChooserABIMinor = 13;
// The media consent reply accepts the chosen camera and microphone from ABI minor 21.
static const uint32_t kShaarMediaDeviceChoiceABIMinor = 21;
// Explicit local file tab open requires ABI minor 26 and shaar_tab_open_file.
static const uint32_t kShaarTabOpenFileABIMinor = 26;
// The permission decision reply accepts explicit "allow", "dismiss", and "block" from ABI minor 27.
static const uint32_t kShaarPermissionDecisionABIMinor = 27;
// SHAAR_OP_DEVICE_CHOOSER_DECISION from patch 0069. The layer header does not
// declare it, so the value is copied here.
// Tests/EngineMigrationTests/test_devtools_command_ids.py compares it with the patched header.
static constexpr shaar_operation kShaarDeviceChooserDecision = static_cast<shaar_operation>(1600);
static const shaar_operation kShaarHTTPCredentialsReply = SHAAR_OP_HTTP_AUTH_CREDENTIALS_REPLY;

static BOOL ShaarDeviceChooserKind(NSString *kind, BOOL *dismissed, BOOL *updated) {
  if ([kind isEqualToString:@"deviceChooserDismissed"]) {
    *dismissed = YES;
    *updated = NO;
    return YES;
  }
  if ([kind isEqualToString:@"deviceChooserUpdated"]) {
    *dismissed = NO;
    *updated = YES;
    return YES;
  }
  if ([kind isEqualToString:@"deviceChooserRequested"]) {
    *dismissed = NO;
    *updated = NO;
    return YES;
  }
  return NO;
}

static BOOL ShaarDeviceChooserID(NSString *value) {
  if (![value isKindOfClass:NSString.class] || value.length < 1 || value.length > 64) return NO;
  NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
      @"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-"];
  return [value rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

struct Symbols {
  using WindowChromeIDFunction = shaar_error_code (*)(
      shaar_engine *, shaar_profile *, shaar_window *, int32_t *, shaar_error *);
  decltype(&shaar_abi_minor) abi_minor = nullptr;
  decltype(&shaar_abi_major) abi_major = nullptr;
  decltype(&shaar_engine_create) create = nullptr;
  decltype(&shaar_engine_run) run = nullptr;
  decltype(&shaar_engine_request_quit) request_quit = nullptr;
  // ABI 1.23; absent from older engines.
  decltype(&shaar_engine_request_quit_with_options) request_quit_with_options = nullptr;
  decltype(&shaar_engine_release) release = nullptr;
  decltype(&shaar_profile_open) profile_open = nullptr;
  decltype(&shaar_window_open) window_open = nullptr;
  decltype(&shaar_window_close) window_close = nullptr;
  WindowChromeIDFunction window_chrome_id = nullptr;
  decltype(&shaar_window_host_view) window_host_view = nullptr;
  decltype(&shaar_window_host_resize) window_host_resize = nullptr;
  decltype(&shaar_window_native_window) window_native_window = nullptr;
  decltype(&shaar_tab_open) tab_open = nullptr;
  // ABI 1.26 (`shaar_tab_open_file`); identical signature to `shaar_tab_open`, absent from older engines.
  decltype(&shaar_tab_open) tab_open_file = nullptr;
  decltype(&shaar_tab_find) tab_find = nullptr;
  decltype(&shaar_tab_print) tab_print = nullptr;
  decltype(&shaar_tab_save_page) tab_save_page = nullptr;
  // ABI 1.31; absent from older engines.
  decltype(&shaar_tab_set_local_network_refused) tab_set_local_network_refused = nullptr;
  decltype(&shaar_tab_load_allowed_local_url) tab_load_allowed_local_url = nullptr;
  decltype(&shaar_tab_close) tab_close = nullptr;
  decltype(&shaar_tab_favicon_png) tab_favicon_png = nullptr;
  decltype(&shaar_tab_host_view) tab_host_view = nullptr;
  decltype(&shaar_tab_view_attach) tab_view_attach = nullptr;
  decltype(&shaar_tab_view_detach) tab_view_detach = nullptr;
  decltype(&shaar_tab_view_focus) tab_view_focus = nullptr;
  decltype(&shaar_submit) submit = nullptr;

  bool Load(void *library) {
#define SHAAR_LOAD(field, symbol) \
  field = reinterpret_cast<decltype(field)>(dlsym(library, "shaar_" #symbol))
    SHAAR_LOAD(abi_minor, abi_minor);
    SHAAR_LOAD(abi_major, abi_major);
    SHAAR_LOAD(create, engine_create);
    SHAAR_LOAD(run, engine_run);
    SHAAR_LOAD(request_quit, engine_request_quit);
    SHAAR_LOAD(request_quit_with_options, engine_request_quit_with_options);
    SHAAR_LOAD(release, engine_release);
    SHAAR_LOAD(profile_open, profile_open);
    SHAAR_LOAD(window_open, window_open);
    SHAAR_LOAD(window_close, window_close);
    window_chrome_id = reinterpret_cast<WindowChromeIDFunction>(
        dlsym(library, "shaar_window_chrome_id"));
    SHAAR_LOAD(window_host_view, window_host_view);
    SHAAR_LOAD(window_host_resize, window_host_resize);
    SHAAR_LOAD(window_native_window, window_native_window);
    SHAAR_LOAD(tab_open, tab_open);
    SHAAR_LOAD(tab_open_file, tab_open_file);
    SHAAR_LOAD(tab_print, tab_print);
    SHAAR_LOAD(tab_save_page, tab_save_page);
    SHAAR_LOAD(tab_set_local_network_refused, tab_set_local_network_refused);
    SHAAR_LOAD(tab_load_allowed_local_url, tab_load_allowed_local_url);
    SHAAR_LOAD(tab_close, tab_close);
    SHAAR_LOAD(tab_favicon_png, tab_favicon_png);
    SHAAR_LOAD(tab_host_view, tab_host_view);
    SHAAR_LOAD(tab_view_attach, tab_view_attach);
    SHAAR_LOAD(tab_view_detach, tab_view_detach);
    SHAAR_LOAD(tab_view_focus, tab_view_focus);
    SHAAR_LOAD(submit, submit);
#undef SHAAR_LOAD
    return library && abi_major && abi_minor && create && run && request_quit && release && profile_open &&
           window_open && window_close && window_host_view && window_host_resize &&
           window_native_window && tab_open && tab_close && tab_favicon_png && tab_host_view &&
           tab_view_attach && tab_view_detach && tab_view_focus && submit;
  }
};

}  // namespace

NSDictionary<NSString *, id> *ARCWebsiteMediaDecisionPayload(
    NSString *requestID, BOOL accepted, NSString *audioDeviceID, NSString *videoDeviceID,
    BOOL deviceChoiceSupported) {
  NSMutableDictionary *payload =
      [@{@"schemaVersion": @1, @"id": requestID, @"accepted": @(accepted)} mutableCopy];
  if (!accepted || !deviceChoiceSupported) return payload;
  if (ARCValidMediaDeviceID(audioDeviceID)) payload[@"audioDeviceID"] = audioDeviceID;
  if (ARCValidMediaDeviceID(videoDeviceID)) payload[@"videoDeviceID"] = videoDeviceID;
  return payload;
}

BOOL ARCIsAllowedLocalFileURL(NSString *url) {
  if (![url isKindOfClass:NSString.class] || !url.length) return NO;
  NSData *utf8 = [url dataUsingEncoding:NSUTF8StringEncoding];
  if (!utf8 || !utf8.length || utf8.length > 2 * 1024 * 1024) return NO;
  const unsigned char *bytes = static_cast<const unsigned char *>(utf8.bytes);
  for (NSUInteger i = 0; i < utf8.length; ++i) {
    if (bytes[i] <= 0x20 || bytes[i] == 0x7f) return NO;
  }
  NSString *rawLower = url.lowercaseString;
  if (![rawLower hasPrefix:@"file://"]) return NO;
  NSRange slashAfterHost = [rawLower rangeOfString:@"/"
                                           options:0
                                             range:NSMakeRange(7, rawLower.length - 7)];
  if (slashAfterHost.location == NSNotFound) return NO;
  NSString *rawPath = [rawLower substringFromIndex:slashAfterHost.location];
  if (rawPath.length <= 1 || ![rawPath hasPrefix:@"/"] || [rawPath hasSuffix:@"/"]) return NO;
  for (NSString *forbidden in @[@"%00", @"%2e", @"%2f", @"%5c", @"\\", @"?", @"#"]) {
    if ([rawPath containsString:forbidden]) return NO;
  }
  for (NSString *segment in [rawPath componentsSeparatedByString:@"/"]) {
    if ([segment isEqualToString:@"."] || [segment isEqualToString:@".."]) return NO;
  }
  NSURLComponents *components = [NSURLComponents componentsWithString:url];
  if (!components || ![components.scheme.lowercaseString isEqualToString:@"file"]) return NO;
  NSString *host = components.host.lowercaseString;
  if (host.length && ![host isEqualToString:@"localhost"]) return NO;
  if (components.user != nil || components.password != nil || components.port != nil ||
      components.query != nil || components.fragment != nil) {
    return NO;
  }
  NSString *decodedPath = components.path;
  if (decodedPath.length <= 1 || ![decodedPath hasPrefix:@"/"] || [decodedPath hasSuffix:@"/"]) {
    return NO;
  }
  for (NSString *segment in [decodedPath componentsSeparatedByString:@"/"]) {
    if ([segment isEqualToString:@"."] || [segment isEqualToString:@".."]) return NO;
  }
  return components.URL != nil;
}

NSDictionary<NSString *, id> *ARCWebsitePermissionDecisionPayload(
    NSString *requestID, NSString *decision, NSString *audioDeviceID, NSString *videoDeviceID,
    BOOL deviceChoiceSupported, BOOL decisionSupported) {
  BOOL accepted = [decision isEqualToString:@"allow"];
  NSMutableDictionary *payload =
      [ARCWebsiteMediaDecisionPayload(requestID, accepted, audioDeviceID, videoDeviceID,
                                      deviceChoiceSupported) mutableCopy];
  if (!decisionSupported) return payload;
  if ([decision isEqualToString:@"allow"] || [decision isEqualToString:@"dismiss"] ||
      [decision isEqualToString:@"block"]) {
    payload[@"decision"] = decision;
  } else {
    payload[@"decision"] = @"dismiss";
  }
  return payload;
}

// One Inspector and one developer model per tab. Both may begin repeatedly as
// documents or settings change, so membership, not the number of calls, matters.
@interface ARCDevToolsSession : NSObject
@property(nonatomic, copy) NSString *profileID;
@property(nonatomic, copy) NSString *contextID;
@property(nonatomic, copy) NSString *windowID;
@property(nonatomic) BOOL inspector;
@property(nonatomic) BOOL developer;
@end

@implementation ARCDevToolsSession
@end

@interface ARCShaarRuntime () {
  void *_shaarLibrary;
  shaar_engine *_shaarEngine;
  Symbols _symbols;
  NSString *_shaarPrimaryWindowID;
  NSMutableDictionary<NSString *, NSValue *> *_shaarProfiles;
  NSMutableDictionary<NSString *, NSMutableArray *> *_shaarProfileWaiters;
  NSMutableDictionary<NSString *, id> *_shaarProfileDeleteWaiters;
  NSMutableDictionary<NSString *, NSValue *> *_shaarWindows;
  NSMutableSet<NSString *> *_shaarClosingWindowIDs;
  NSMutableSet<NSString *> *_shaarRetiredWindowIDs;
  NSMutableDictionary<NSString *, NSValue *> *_shaarTabs;
  NSMutableDictionary<NSString *, ARCDevToolsSession *> *_devToolsSessions;
  NSMutableDictionary<NSString *, NSString *> *_shaarTabWindows;
  NSMutableDictionary<NSString *, NSString *> *_shaarTabProfiles;
  NSMutableDictionary<NSString *, NSString *> *_shaarSelectedTabs;
  NSMutableSet<NSString *> *_shaarClearedActiveTabs;
  NSMutableDictionary<NSString *, id> *_hostCloseObservers;
  NSMutableDictionary<NSString *, NSString *> *_shaarFindTokens;
  NSMutableDictionary<NSString *, NSString *> *_shaarFindRequests;
  NSMutableDictionary<NSString *, NSString *> *_shaarMediaRequests;
  NSMutableDictionary<NSString *, NSString *> *_shaarCaptureRequests;
  NSMutableDictionary<NSString *, NSString *> *_shaarDeviceChooserRequests;
  NSMutableDictionary<NSString *, NSString *> *_shaarHTTPAuthRequests;
  NSMutableDictionary<NSString *, NSString *> *_shaarShareRequests;
  ShaarShareReplyFunction _shaarShareReply;
  NSMutableDictionary<NSString *, NSString *> *_shaarExternalAppRequests;
  ShaarExternalAppReplyFunction _shaarExternalAppReply;
  NSMutableDictionary<NSString *, NSDictionary *> *_shaarInstallRequests;
  NSMutableDictionary<NSString *, NSString *> *_shaarPrintRequests;
  NSMutableDictionary<NSString *, NSString *> *_shaarJavaScriptDialogRequests;
  // Pending beforeunload prompts. A quit waits for the user's answer, so they hold the fail-safe.
  NSMutableSet<NSString *> *_shaarBeforeUnloadRequests;
  ShaarPrintReplyFunction _shaarPrintReply;
  NSMutableDictionary<NSString *, NSString *> *_shaarSavePrompts;
  uint64_t _nextRequestID;
  BOOL _shaarQuitting;
  // Identifies the latest fail-safe timer, so an earlier one cannot fire.
  NSUInteger _shaarQuitGeneration;
  // Set while this quit has a fail-safe, so progress starts its time anew.
  BOOL _shaarQuitFailSafeArmed;
  // Set when a tab ended during this quit. Until then the engine still asks the pages.
  BOOL _shaarQuitEndsTabs;
  BOOL _shaarTesting;
  BOOL _shaarMediaConsentAvailable;
  BOOL _shaarDesktopCaptureAvailable;
  BOOL _shaarDeviceChooserAvailable;
  BOOL _shaarWebShareAvailable;
  BOOL _shaarPrintAvailable;
  BOOL _shaarJavaScriptDialogsAvailable;
  BOOL _shaarSavePromptsAvailable;
  NSString *_shaarStartupNotice;
  NSURL *_shaarUserDataDirectory;
  NSMutableDictionary<NSString *, NSNumber *> *_shaarHttpsOnly;
  // Zero until the app has named a time.
  NSInteger _shaarHistoryDays;
  NSMutableSet<NSString *> *_shaarHttpsOnlyDirtyProfiles;
  NSMutableDictionary<NSString *, NSArray<NSString *> *> *_shaarProfileFilesBeforeOpen;
}
- (void)receiveEvent:(const shaar_event *)event;
- (void)receiveDesktopCaptureRequest:(const shaar_event *)event
                             payload:(NSDictionary *)payload
                               tabID:(NSString *)tabID
                           profileID:(NSString *)profileID;
- (void)receiveDesktopCaptureDismissal:(NSDictionary *)payload tabID:(NSString *)tabID;
- (void)cancelUnroutedCaptureRequestID:(NSString *)requestID profileID:(NSString *)profileID;
- (void)receiveWebShareRequest:(const shaar_event *)event
                       payload:(NSDictionary *)payload
                         tabID:(NSString *)tabID
                     profileID:(NSString *)profileID;
- (void)receiveExtensionInstallEvent:(const shaar_event *)event
                             payload:(NSDictionary *)payload
                           profileID:(NSString *)profileID
                               tabID:(NSString *)tabID;
- (void)cancelExtensionInstallRequestsForTabID:(NSString *)tabID;
- (BOOL)shaarExtensionIDIsAcceptable:(NSString *)extensionID;
- (BOOL)shaarInstallList:(id)value maxCount:(NSUInteger)maxCount maxItem:(NSUInteger)maxItem;
- (void)receivePrintRequest:(const shaar_event *)event
                    payload:(NSDictionary *)payload
                      tabID:(NSString *)tabID
                  profileID:(NSString *)profileID;
- (void)receivePrivatePrintRequest:(NSDictionary *)payload
                         contextID:(NSString *)contextID
                         profileID:(NSString *)profileID
                          windowID:(NSString *)windowID
                            tabID:(NSString *)tabID;
- (void)adoptOpenedTabFromEvent:(const shaar_event *)event
                        payload:(NSDictionary *)payload
                      profileID:(NSString *)profileID;
- (BOOL)submitTabID:(NSString *)tabID operation:(shaar_operation)operation
            payload:(NSDictionary *)payload;
- (void)submitTabID:(NSString *)tabID operation:(shaar_operation)operation
            payload:(NSDictionary *)payload
         completion:(void (^)(NSDictionary *, NSError *))completion;
- (BOOL)submitWindowID:(NSString *)windowID profileID:(NSString *)profileID
             operation:(shaar_operation)operation payload:(NSDictionary *)payload;
- (void)finishProfileLoadID:(NSString *)profileID error:(NSError *)error;
- (void)storeProfileValue:(NSValue *)value forID:(NSString *)profileID;
- (void)clearProfileHandlesForTeardown;
- (void)finishWindowID:(NSString *)windowID;
- (void)submitProfileID:(NSString *)profileID operation:(shaar_operation)operation
                payload:(NSDictionary *)payload
             completion:(void (^)(NSDictionary *, NSError *))completion;
- (shaar_error_code)submitScope:(shaar_scope)scope window:(shaar_window *)window
                            tab:(shaar_tab *)tab operation:(shaar_operation)operation
                           json:(NSData *)json
                          reply:(ARCShaarRepliesInternal::ShaarReplyHandler)reply
                          error:(shaar_error *)error;
@end

#include "ChromiumShaarFeatureTransport.inc"

static const shaar_operation kShaarOpTabDiscard = SHAAR_OP_TAB_DISCARD;
static const shaar_operation kShaarOpTabFreeze = SHAAR_OP_TAB_FREEZE;
static const shaar_operation kShaarOpTabWake = SHAAR_OP_TAB_WAKE;
static const shaar_operation kShaarOpTabLifecycleGet = SHAAR_OP_TAB_LIFECYCLE_GET;

static void ShaarFinishOnMain(void (^completion)(BOOL), BOOL accepted) {
  if (!completion) return;
  if (NSThread.isMainThread) completion(accepted);
  else dispatch_async(dispatch_get_main_queue(), ^{ completion(accepted); });
}

static os_log_t ShaarLifecycleLog() {
  static os_log_t log = os_log_create("com.arcusis.browser", "TabLifecycle");
  return log;
}

static BOOL ShaarLifecycleAccepted(NSDictionary *reply, NSError *error,
                                   NSArray<NSString *> *states) {
  if (error) return NO;
  NSString *state = [reply[@"state"] isKindOfClass:NSString.class] ? reply[@"state"] : @"";
  return [states containsObject:state];
}

/// A failed submit, including INVALID_ARGUMENT and UNSUPPORTED_CAPABILITY, is not a lifecycle.
static BOOL ShaarLifecycleProbeCapable(NSDictionary *reply, NSError *error) {
  if (error || [reply[@"error"] isKindOfClass:NSString.class] ||
      [reply[@"error"] isKindOfClass:NSNumber.class]) return NO;
  NSString *state = [reply[@"state"] isKindOfClass:NSString.class] ? reply[@"state"] : @"";
  return [@[@"active", @"frozen", @"discarded"] containsObject:state];
}

// Patch 0066 adds the save prompt event at ABI minor 12. An older engine never emits it.
static const uint32_t kShaarSavePromptABIMinor = 12;
// ABI minor 22 accepts "ignore", which ends a card or address offer without a decline strike.
// Older engines reject it, so the bridge sends their "dismiss" instead.
static const uint32_t kShaarIgnoredSaveOfferABIMinor = 22;
// ABI minor 22 cancels a screen-sharing request by prompt ID without a tab handle.
static const uint32_t kShaarUnroutedCaptureCancelABIMinor = 22;
// Engines from ABI 1.23 show a page's beforeunload prompt during a quit and take quit options.
static const uint32_t kShaarQuitOptionsABIMinor = 23;
// The regular-tab automation capability (4) exists from ABI minor 28. The app needs minor 31,
// because only from there an agent's tab can be kept away from this Mac and the local network.
static const uint32_t kShaarAutomationABIMinor = 31;
// Patch 0192 adds the regular-window unhandled external OS file drop tab event at ABI minor 29.
static const uint32_t kShaarUnhandledFileDropABIMinor = 29;
// Engines from ABI 1.30 decide whether a page is visible by the window that its view is in.
static const uint32_t kShaarPageVisibilityOwnerABIMinor = 30;
// SHAAR_OP_HISTORY_DELETE takes "all" and local files from ABI minor 30.
static const uint32_t kShaarHistoryClearABIMinor = 30;
// Engines before ABI minor 30 clear the cache and site data without an answer.
static const uint32_t kShaarDataClearingAnswerABIMinor = 30;
// From ABI minor 32 the engine ends a question for the camera, the microphone or the screen
// together with the document that asks, and takes the choice to share a tab's sound.
static const uint32_t kShaarDocumentQuestionsABIMinor = 32;
// From ABI minor 33 it does the same with the other website questions.
static const uint32_t kShaarDocumentPermissionsABIMinor = 33;
// From ABI minor 34 the app says how long history is kept, and SHAAR_OP_HISTORY_DELETE takes times.
static const uint32_t kShaarHistoryTimesABIMinor = 34;
static const shaar_operation kShaarOpHistoryKeep = static_cast<shaar_operation>(605);
static const shaar_operation kShaarOpHistoryDays = static_cast<shaar_operation>(606);
// ABI minor 35 adds the count of pages for each day.
static const uint32_t kShaarHistoryCountABIMinor = 35;
static const shaar_operation kShaarOpHistoryCountDays = static_cast<shaar_operation>(607);
static const NSUInteger kShaarMaxUnhandledFileDropURLs = 64;

static NSNumber *ShaarMilliseconds(NSDate *date) {
  return @(floor(date.timeIntervalSince1970 * 1000));
}

BOOL ARCWebsiteQuestionIsBoundToDocument(NSString *kind, uint32_t abiMinor) {
  return abiMinor >= ([kind isEqualToString:@"websiteMediaRequested"]
                          ? kShaarDocumentQuestionsABIMinor
                          : kShaarDocumentPermissionsABIMinor);
}

NSArray<NSString *> *ARCUnhandledFileDropURLsFromPayload(
    NSDictionary<NSString *, id> *payload, uint32_t abiMinor, BOOL isPrivateSession) {
  if (abiMinor < kShaarUnhandledFileDropABIMinor || isPrivateSession) return nil;
  if (![payload isKindOfClass:NSDictionary.class]) return nil;
  if (![payload[@"kind"] isEqualToString:@"unhandled_file_drop"]) return nil;
  if (![payload[@"schemaVersion"] isEqual:@1]) return nil;
  NSArray *rawURLs = payload[@"urls"];
  if (![rawURLs isKindOfClass:NSArray.class] || !rawURLs.count) return nil;
  const NSUInteger limit = MIN(rawURLs.count, kShaarMaxUnhandledFileDropURLs);
  NSMutableArray<NSString *> *urls = [NSMutableArray arrayWithCapacity:limit];
  for (NSUInteger index = 0; index < limit; ++index) {
    id item = rawURLs[index];
    if (![item isKindOfClass:NSString.class]) continue;
    NSString *urlString = (NSString *)item;
    if (!urlString.length || urlString.length > 4096) continue;
    if ([urlString rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location !=
        NSNotFound) {
      continue;
    }
    [urls addObject:urlString];
  }
  return urls.count ? [urls copy] : nil;
}

BOOL ARCUnhandledFileDropForegroundFromPayload(NSDictionary<NSString *, id> *payload) {
  if (![payload isKindOfClass:NSDictionary.class]) return YES;
  id value = payload[@"foreground"];
  if ([value isKindOfClass:NSNumber.class] &&
      CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) {
    return [value boolValue];
  }
  return YES;
}

/// The decision string the engine accepts. Unknown values fall back to "dismiss", and "ignore"
/// becomes "dismiss" for an engine before ABI minor 22.
static NSString *ShaarSavePromptDecision(NSString *decision, uint32_t abiMinor) {
  if ([decision isEqualToString:@"ignore"])
    return abiMinor >= kShaarIgnoredSaveOfferABIMinor ? @"ignore" : @"dismiss";
  if ([decision isEqualToString:@"save"] || [decision isEqualToString:@"never"]) return decision;
  return @"dismiss";
}

static BOOL ShaarScalarIsFormatOrBidi(UTF32Char scalar) {
  if (scalar == 0x00AD || scalar == 0x061C || scalar == 0x06DD || scalar == 0x070F ||
      scalar == 0x08E2 || scalar == 0x180E || scalar == 0xFEFF || scalar == 0x110BD ||
      scalar == 0x110CD || scalar == 0xE0001)
    return YES;
  if ((scalar >= 0x0600 && scalar <= 0x0605) || (scalar >= 0x0890 && scalar <= 0x0891) ||
      (scalar >= 0x200B && scalar <= 0x200F) || (scalar >= 0x202A && scalar <= 0x202E) ||
      (scalar >= 0x2060 && scalar <= 0x2064) || (scalar >= 0x2066 && scalar <= 0x206F) ||
      (scalar >= 0xFFF9 && scalar <= 0xFFFB) || (scalar >= 0x13430 && scalar <= 0x1343F) ||
      (scalar >= 0x1BCA0 && scalar <= 0x1BCA3) || (scalar >= 0x1D173 && scalar <= 0x1D17A) ||
      (scalar >= 0xE0020 && scalar <= 0xE007F))
    return YES;
  return NO;
}

static BOOL ShaarTextUsesFormatOrBidi(NSString *text) {
  NSUInteger index = 0;
  while (index < text.length) {
    const unichar unit = [text characterAtIndex:index];
    UTF32Char scalar = unit;
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      if (index + 1 >= text.length) return YES;
      const unichar trail = [text characterAtIndex:index + 1];
      if (trail < 0xDC00 || trail > 0xDFFF) return YES;
      scalar = 0x10000 + ((unit - 0xD800) << 10) + (trail - 0xDC00);
      index += 2;
    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
      return YES;
    } else {
      index += 1;
    }
    if (ShaarScalarIsFormatOrBidi(scalar)) return YES;
  }
  return NO;
}

static BOOL ShaarPlainText(id value, NSUInteger maxLength) {
  if (![value isKindOfClass:NSString.class]) return NO;
  NSString *text = value;
  if (!text.length || text.length > maxLength) return NO;
  if ([text rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)
    return NO;
  return !ShaarTextUsesFormatOrBidi(text);
}

static BOOL ShaarSavePromptRequestIsValid(NSDictionary *payload) {
  NSSet *allowed = [NSSet setWithArray:@[
    @"schemaVersion", @"kind", @"id", @"prompt", @"origin", @"pageURL", @"detail", @"update"]];
  if (![[NSSet setWithArray:payload.allKeys] isEqualToSet:allowed]) return NO;
  if (![payload[@"schemaVersion"] isEqual:@1]) return NO;
  if (![payload[@"kind"] isEqualToString:@"savePromptRequested"]) return NO;
  if (!ShaarPlainText(payload[@"id"], 128)) return NO;
  NSString *prompt = payload[@"prompt"];
  if (![prompt isKindOfClass:NSString.class]) return NO;
  if (![prompt isEqualToString:@"password"] && ![prompt isEqualToString:@"card"] &&
      ![prompt isEqualToString:@"address"]) return NO;
  if (!ShaarPlainText(payload[@"origin"], 256) || !ShaarPlainText(payload[@"pageURL"], 2048))
    return NO;
  NSString *detail = payload[@"detail"];
  if (![detail isKindOfClass:NSString.class] || detail.length > 120) return NO;
  if ([detail rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)
    return NO;
  if (ShaarTextUsesFormatOrBidi(detail)) return NO;
  if (![payload[@"update"] isKindOfClass:NSNumber.class]) return NO;
  return ![payload[@"update"] boolValue] || [prompt isEqualToString:@"password"];
}

static BOOL ShaarSavePromptDismissIsValid(NSDictionary *payload) {
  NSSet *allowed = [NSSet setWithArray:@[@"schemaVersion", @"kind", @"id"]];
  if (![[NSSet setWithArray:payload.allKeys] isEqualToSet:allowed]) return NO;
  if (![payload[@"schemaVersion"] isEqual:@1]) return NO;
  if (![payload[@"kind"] isEqualToString:@"savePromptDismissed"]) return NO;
  return ShaarPlainText(payload[@"id"], 128);
}

static void ShaarEventCallback(void *context, const shaar_event *event) {
  ARCPerformShaarEventCallback(^{
    [(__bridge ARCShaarRuntime *)context receiveEvent:event];
  });
}

static BOOL ARCInfoBool(id value) {
  return [value respondsToSelector:@selector(boolValue)] && [value boolValue];
}

static BOOL ARCReadJSONInteger(id value, int *result) {
  if (![value isKindOfClass:NSNumber.class] ||
      CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NO;
  double number = [value doubleValue];
  if (!std::isfinite(number) || std::trunc(number) != number ||
      number < INT_MIN || number > INT_MAX) return NO;
  *result = static_cast<int>(number);
  return YES;
}

static BOOL ARCEnvironmentRequestsMockKeychain(void) {
  const char *value = getenv("SHAAR_MOCK_KEYCHAIN");
  if (!value) return NO;
  if (std::strcmp(value, "1") == 0) return YES;
  if (std::strcmp(value, "true") == 0 || std::strcmp(value, "TRUE") == 0) return YES;
  if (std::strcmp(value, "yes") == 0 || std::strcmp(value, "YES") == 0) return YES;
  return NO;
}

void ARCRemoveTestSettings(void) {
  std::vector<std::string> names;
  for (char **entry = *_NSGetEnviron(); entry && *entry; entry++) {
    const std::string setting = *entry;
    if (setting.rfind("SHAAR_", 0) == 0) names.push_back(setting.substr(0, setting.find('=')));
  }
  for (const std::string &name : names) unsetenv(name.c_str());
}

static BOOL ARCSignatureIsAdHoc(CFDictionaryRef information) {
  CFTypeRef flags = CFDictionaryGetValue(information, kSecCodeInfoFlags);
  int32_t value = 0;
  if (!flags || CFGetTypeID(flags) != CFNumberGetTypeID()) return NO;
  if (!CFNumberGetValue((CFNumberRef)flags, kCFNumberSInt32Type, &value)) return NO;
  if ((value & kSecCodeSignatureAdhoc) == 0) return NO;
  CFTypeRef certificates = CFDictionaryGetValue(information, kSecCodeInfoCertificates);
  if (certificates && CFGetTypeID(certificates) == CFArrayGetTypeID()
      && CFArrayGetCount((CFArrayRef)certificates) > 0) {
    return NO;
  }
  CFTypeRef team = CFDictionaryGetValue(information, kSecCodeInfoTeamIdentifier);
  if (team && CFGetTypeID(team) == CFStringGetTypeID() && CFStringGetLength((CFStringRef)team) > 0) {
    return NO;
  }
  return YES;
}

BOOL ARCMockKeychainEnabled(BOOL requested, BOOL adHocSigned) {
  return requested && adHocSigned;
}

BOOL ARCBundleIsAdHocSigned(NSBundle *bundle) {
  NSURL *url = bundle.bundleURL;
  if (!url.isFileURL) return NO;
  SecStaticCodeRef code = NULL;
  OSStatus status = SecStaticCodeCreateWithPath((__bridge CFURLRef)url, kSecCSDefaultFlags, &code);
  if (status != errSecSuccess || !code) return NO;
  CFDictionaryRef information = NULL;
  status = SecCodeCopySigningInformation(code, kSecCSSigningInformation, &information);
  CFRelease(code);
  if (status != errSecSuccess || !information) return NO;
  BOOL adHoc = ARCSignatureIsAdHoc(information);
  CFRelease(information);
  return adHoc;
}

@implementation ARCShaarRuntime

- (NSString *)startupNotice { return _shaarStartupNotice; }

- (instancetype)initWithFrameworkURL:(NSURL *)url error:(NSError **)error {
  if (!(self = [super init])) return nil;
  self.languageIdentifier = @"en";
  _shaarPrimaryWindowID = NSUUID.UUID.UUIDString;
  _shaarProfiles = [NSMutableDictionary dictionary];
  _shaarProfileWaiters = [NSMutableDictionary dictionary];
  _shaarProfileDeleteWaiters = [NSMutableDictionary dictionary];
  _shaarWindows = [NSMutableDictionary dictionary];
  _shaarClosingWindowIDs = [NSMutableSet set];
  _shaarRetiredWindowIDs = [NSMutableSet set];
  _shaarTabs = [NSMutableDictionary dictionary];
  _shaarTabWindows = [NSMutableDictionary dictionary];
  _shaarTabProfiles = [NSMutableDictionary dictionary];
  _shaarSelectedTabs = [NSMutableDictionary dictionary];
  _shaarClearedActiveTabs = [NSMutableSet set];
  _hostCloseObservers = [NSMutableDictionary dictionary];
  _shaarFindTokens = [NSMutableDictionary dictionary];
  _shaarFindRequests = [NSMutableDictionary dictionary];
  _shaarMediaRequests = [NSMutableDictionary dictionary];
  _shaarHttpsOnly = [NSMutableDictionary dictionary];
  _shaarHttpsOnlyDirtyProfiles = [NSMutableSet set];
  _shaarCaptureRequests = [NSMutableDictionary dictionary];
  _shaarInstallRequests = [NSMutableDictionary dictionary];
  _shaarProfileFilesBeforeOpen = [NSMutableDictionary dictionary];
  _shaarDeviceChooserRequests = [NSMutableDictionary dictionary];
  _shaarHTTPAuthRequests = [NSMutableDictionary dictionary];
  _shaarShareRequests = [NSMutableDictionary dictionary];
  _shaarExternalAppRequests = [NSMutableDictionary dictionary];
  _shaarPrintRequests = [NSMutableDictionary dictionary];
  _shaarJavaScriptDialogRequests = [NSMutableDictionary dictionary];
  _shaarBeforeUnloadRequests = [NSMutableSet set];
  _shaarSavePrompts = [NSMutableDictionary dictionary];
  _nextRequestID = 1;
  NSURL *binary = [url URLByAppendingPathComponent:@"Versions/Current/Chromium Framework"];
  _shaarLibrary = dlopen(binary.fileSystemRepresentation, RTLD_LAZY | RTLD_GLOBAL);
  if (!_shaarLibrary || !_symbols.Load(_shaarLibrary) || _symbols.abi_major() != 1) {
    if (error) {
      NSString *format = ARCBridgeLocalizedString(@"Cannot load Chromium: %@");
      NSString *message = [NSString stringWithFormat:format, binary.path];
      *error = [NSError errorWithDomain:@"com.arcusis.browser.chromium" code:1
                              userInfo:@{NSLocalizedDescriptionKey: message}];
    }
    if (_shaarLibrary) dlclose(_shaarLibrary);
    _shaarLibrary = nullptr;
    return nil;
  }
  _shaarMediaConsentAvailable = _symbols.abi_minor() >= 8;
  // Desktop capture requests arrive with patch 0071. Minor 14 is that bump.
  _shaarDesktopCaptureAvailable = _symbols.abi_minor() >= 14;
  _shaarDeviceChooserAvailable = _symbols.abi_minor() >= kShaarDeviceChooserABIMinor;
  _symbols.tab_find = _shaarLibrary ? reinterpret_cast<decltype(_symbols.tab_find)>(dlsym(_shaarLibrary, "shaar_tab_find")) : nullptr;
  _shaarShareReply = _shaarLibrary ? reinterpret_cast<ShaarShareReplyFunction>(dlsym(_shaarLibrary, "shaar_share_reply")) : nullptr;
  _shaarWebShareAvailable = _symbols.abi_minor() >= 15 && _shaarShareReply != nullptr;
  _shaarExternalAppReply = _shaarLibrary ? reinterpret_cast<ShaarExternalAppReplyFunction>(dlsym(_shaarLibrary, "shaar_external_app_reply")) : nullptr;
  _shaarPrintReply = _shaarLibrary ? reinterpret_cast<ShaarPrintReplyFunction>(dlsym(_shaarLibrary, "shaar_print_reply")) : nullptr;
  _shaarPrintAvailable = _symbols.abi_minor() >= 16 && _shaarPrintReply != nullptr;
  _shaarJavaScriptDialogsAvailable = _symbols.abi_minor() >= 17;
  _shaarSavePromptsAvailable = _symbols.abi_minor() >= kShaarSavePromptABIMinor;
  return self;
}

- (int)runWithDataDirectory:(NSURL *)directory testing:(BOOL)testing {
#if !defined(SHAAR_VERIFICATION)
  ARCRemoveTestSettings();
#endif
  NSAssert(NSThread.isMainThread, @"Shaar engine requires the main thread");
  if (![NSFileManager.defaultManager createDirectoryAtURL:directory
                              withIntermediateDirectories:YES attributes:nil error:nil]) return 1;
  _shaarUserDataDirectory = directory;
  ARCPrepareLaunchLocalState(directory);
  ARCDisableFedCm(directory, _symbols.abi_minor());
  char *resolved = realpath(directory.fileSystemRepresentation, nullptr);
  if (!resolved) return 1;
  NSString *path = [NSString stringWithUTF8String:resolved];
  free(resolved);
  shaar_config config = {};
  config.size = sizeof(config);
  config.requested_major = SHAAR_ENGINE_ABI_MAJOR;
  // Keep the startup contract at the original baseline; newer operations are gated by
  // the loaded framework's reported ABI minor so older compatible engines can still launch.
  config.requested_minor = 7;
  config.data_root = Bytes(path);
  config.locale = Bytes(self.languageIdentifier ?: @"en");
  config.on_event = ShaarEventCallback;
  config.event_context = (__bridge void *)self;
  config.on_window_request = ShaarWindowRequestCallback;
  config.window_request_context = (__bridge void *)self;
  config.on_bounded_window_request = ShaarBoundedWindowRequestCallback;
  // Engines before ABI minor 32 do not know this field and list the windows and screens themselves.
  config.use_system_capture_picker = 1;
  shaar_error error = EmptyError();
  // Verification builds alone enable the engine's mock keychain and test fixtures.
#if defined(SHAAR_VERIFICATION)
  id mockKeychainSetting = [NSBundle.mainBundle objectForInfoDictionaryKey:@"ShaarUseMockKeychain"];
  BOOL requested = ARCInfoBool(mockKeychainSetting) || ARCEnvironmentRequestsMockKeychain();
  BOOL adHoc = NO;
  if (requested) adHoc = ARCBundleIsAdHocSigned(NSBundle.mainBundle);
  BOOL mockKeychain = ARCMockKeychainEnabled(requested, adHoc);
  const char *engineTesting = "0";
  if (testing) engineTesting = "1";
  if (mockKeychain) engineTesting = "1";
  setenv("SHAAR_ENGINE_TESTING", engineTesting, 1);
#endif
  if (_symbols.create(&config, &_shaarEngine, &error) != SHAAR_OK) {
#if defined(SHAAR_VERIFICATION)
    unsetenv("SHAAR_ENGINE_TESTING");
#endif
    return 1;
  }
  _shaarTesting = testing;
  InstallHiddenBrowserWindowSuppressionGuard();
  InstallStatusSurfaceFocusGuard();
  const shaar_error_code result = _symbols.run(_shaarEngine, &error);
#if defined(SHAAR_VERIFICATION)
  unsetenv("SHAAR_ENGINE_TESTING");
#endif
  // Remaining native handles are being torn down, not closed by the user.
  _shaarQuitting = YES;
  if (self.onQuitRequested) self.onQuitRequested();
  for (NSString *windowID in [_shaarWindows.allKeys copy]) [self finishWindowID:windowID];
  for (id observer in _hostCloseObservers.allValues)
    [NSNotificationCenter.defaultCenter removeObserver:observer];
  [_hostCloseObservers removeAllObjects];
  [_shaarWindows removeAllObjects];
  [_shaarClosingWindowIDs removeAllObjects];
  [_shaarTabs removeAllObjects];
  [_devToolsSessions removeAllObjects];
  [self clearProfileHandlesForTeardown];
  [_shaarFindTokens removeAllObjects];
  [_shaarFindRequests removeAllObjects];
  [_shaarMediaRequests removeAllObjects];
  [_shaarCaptureRequests removeAllObjects];
  [_shaarHTTPAuthRequests removeAllObjects];
  [_shaarPrintRequests removeAllObjects];
  [_shaarDeviceChooserRequests removeAllObjects];
  [_shaarShareRequests removeAllObjects];
  [_shaarExternalAppRequests removeAllObjects];
  [_shaarInstallRequests removeAllObjects];
  [_shaarJavaScriptDialogRequests removeAllObjects];
  [_shaarBeforeUnloadRequests removeAllObjects];
  [_shaarSavePrompts removeAllObjects];
  for (void (^waiter)(NSError *) in _shaarProfileDeleteWaiters.allValues)
    waiter(ShaarError(@"Shaar engine is shutting down."));
  [_shaarProfileDeleteWaiters removeAllObjects];
  ARCShaarRepliesInternal::ShaarReplies().Drain();
  ARCClearPrivateShaarState(self);
  _symbols.release(_shaarEngine);
  _shaarEngine = nullptr;
  return result == SHAAR_OK ? 0 : 1;
}

- (void)receiveEvent:(const shaar_event *)event {
  if (!event || event->size < sizeof(*event) || !event->payload_json.data ||
      !event->payload_json.size) return;
  NSData *data = [NSData dataWithBytes:event->payload_json.data
                                length:event->payload_json.size];
  NSDictionary *payload = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (![payload isKindOfClass:NSDictionary.class] ||
      (payload[@"kind"] && ![payload[@"kind"] isKindOfClass:NSString.class]) ||
      (event->kind == SHAAR_EVENT_NAVIGATION && payload[@"phase"] &&
       ![payload[@"phase"] isKindOfClass:NSString.class])) return;
  [self shaarExtensionEvent:event payload:payload];
  if (event->kind == SHAAR_EVENT_TAB && [payload[@"kind"] isEqual:@"closed"]) [self tabEndedInQuit];
  if (event->session_id.size) {
    [self receivePrivateEvent:event payload:payload];
    return;
  }
  NSString *kind = payload[@"kind"];
  NSString *tabID = String(event->tab_id);
  NSString *profileID = String(event->profile_id).uppercaseString;
  switch (event->kind) {
    case SHAAR_EVENT_ENGINE:
      [self handleEngineEvent:kind payload:payload];
      break;
    case SHAAR_EVENT_PROFILE:
      [self handleProfileEvent:kind profileID:profileID];
      break;
    case SHAAR_EVENT_PERMISSION:
      [self handlePermissionEvent:event kind:kind payload:payload tabID:tabID profileID:profileID];
      break;
    case SHAAR_EVENT_JAVASCRIPT_DIALOG:
    case SHAAR_EVENT_SAVE_PROMPT:
      [self handlePromptEvent:event kind:kind payload:payload tabID:tabID profileID:profileID];
      break;
    case SHAAR_EVENT_EXTENSION:
      if ([kind isEqualToString:@"installRequested"])
        [self receiveExtensionInstallEvent:event payload:payload profileID:profileID tabID:tabID];
      else if ([kind isEqualToString:@"installDeclined"])
        [self receiveExtensionInstallDeclined:payload profileID:profileID tabID:tabID
                                     windowID:String(event->window_id)];
      else
        [self shaarSharedExtensionInstallEvent:kind payload:payload profileID:profileID];
      break;
    case SHAAR_EVENT_DEVTOOLS:
      [self handleDevToolsEvent:event kind:kind payload:payload data:data tabID:tabID
                      profileID:profileID];
      break;
    case SHAAR_EVENT_FIND:
      [self handleFindEvent:payload tabID:tabID];
      break;
    case SHAAR_EVENT_BOOKMARK:
    case SHAAR_EVENT_HISTORY:
      if (_shaarProfiles[profileID] && self.onLibraryChanged) {
        self.onLibraryChanged(profileID,
                              event->kind == SHAAR_EVENT_BOOKMARK ? @"bookmarks" : @"history");
      }
      break;
    case SHAAR_EVENT_SITE_DATA: {
      int schemaVersion = 0;
      if (_shaarProfiles[profileID] &&
          [kind isEqualToString:@"settingsChanged"] &&
          ARCReadJSONInteger(payload[@"schemaVersion"], &schemaVersion) &&
          schemaVersion == 1 &&
          self.onSiteSettingsChanged) {
        self.onSiteSettingsChanged(profileID);
      }
      break;
    }
    case SHAAR_EVENT_WINDOW:
    case SHAAR_EVENT_TAB:
      [self handleWindowAndTabEvent:event kind:kind payload:payload tabID:tabID profileID:profileID];
      break;
    case SHAAR_EVENT_DOWNLOAD:
    case SHAAR_EVENT_MEDIA:
      [self handleDownloadAndMediaEvent:event payload:payload tabID:tabID profileID:profileID];
      break;
    case SHAAR_EVENT_NAVIGATION:
      [self handleNavigationEvent:payload tabID:tabID];
      break;
    default:
      break;
  }
}

- (void)handleEngineEvent:(NSString *)kind payload:(NSDictionary *)payload {
  if ([kind isEqualToString:@"storage.keychainUnavailable"] &&
      [payload[@"schemaVersion"] isEqual:@1] &&
      [payload[@"restartRequired"] isEqual:@YES] &&
      [payload[@"persistentCookiesAvailable"] isEqual:@NO]) {
    _shaarStartupNotice = ARCBridgeLocalizedString(@"Browsing is available, but saved cookies and passwords are unavailable for this launch. Unlock your keychain or approve access, then restart Shaar.");
    if (self.onNotice) self.onNotice(_shaarStartupNotice);
    return;
  }
  if ([kind isEqualToString:@"engine.ready"]) {
    if (_shaarTesting) [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
    NSError *error = nil;
    if (![self createWindowID:_shaarPrimaryWindowID error:&error]) {
      if (self.onNotice) self.onNotice(error.localizedDescription);
      [self quit];
      return;
    }
    if (self.onReady) self.onReady();
    return;
  }
  if ([kind isEqualToString:@"engine.quitRequested"] ||
      [kind isEqualToString:@"engine.willShutDown"]) {
    _shaarQuitting = YES;
    if (self.onQuitRequested) self.onQuitRequested();
    return;
  }
  if ([kind isEqualToString:@"engine.quitCancelled"]) {
    _shaarQuitting = NO;
    [self stopQuitFailSafe];
    if (self.onQuitCancelled) self.onQuitCancelled();
  }
}

- (void)handleProfileEvent:(NSString *)kind profileID:(NSString *)profileID {
  if (![kind isEqualToString:@"deleted"] && ![kind isEqualToString:@"delete_failed"]) return;
  void (^completion)(NSError *) = _shaarProfileDeleteWaiters[profileID];
  [_shaarProfileDeleteWaiters removeObjectForKey:profileID];
  if (completion) {
    completion([kind isEqualToString:@"deleted"]
                   ? nil
                   : ShaarError(@"Chromium could not finish deleting the profile."));
  }
}

- (void)handlePermissionEvent:(const shaar_event *)event kind:(NSString *)kind
                      payload:(NSDictionary *)payload tabID:(NSString *)tabID
                    profileID:(NSString *)profileID {
  if ([kind isEqualToString:@"httpAuthRequested"]) {
    NSString *requestID = payload[@"id"];
    NSString *windowID = String(event->window_id);
    NSString *realm = payload[@"realm"];
    NSString *host = payload[@"host"];
    if (![payload[@"schemaVersion"] isEqual:@1] ||
        ![requestID isKindOfClass:NSString.class] || !requestID.length ||
        requestID.length > 128 || _shaarHTTPAuthRequests[requestID] ||
        !_shaarTabs[tabID] || ![profileID isEqualToString:_shaarTabProfiles[tabID]] ||
        ![windowID isEqualToString:_shaarTabWindows[tabID]] ||
        ![realm isKindOfClass:NSString.class] || realm.length > 512 ||
        ![host isKindOfClass:NSString.class] || !host.length || host.length > 255) return;
    _shaarHTTPAuthRequests[requestID] = tabID;
    NSMutableDictionary *request = [payload mutableCopy];
    request[@"profileID"] = profileID; request[@"tabID"] = tabID; request[@"windowID"] = windowID;
    if (self.onHTTPAuthRequest) self.onHTTPAuthRequest(request);
    else [self resolveHTTPAuthRequestID:requestID tabID:tabID username:nil password:nil];
    return;
  }
  if ([kind isEqualToString:@"httpAuthDismissed"]) {
    NSString *requestID = payload[@"id"];
    if (![payload[@"schemaVersion"] isEqual:@1] || ![requestID isKindOfClass:NSString.class] ||
        ![_shaarHTTPAuthRequests[requestID] isEqualToString:tabID]) return;
    [_shaarHTTPAuthRequests removeObjectForKey:requestID];
    if (self.onHTTPAuthDismissed) self.onHTTPAuthDismissed(requestID);
    return;
  }
  BOOL websitePermissionDismissed = NO;
  if (ShaarWebsitePermissionEvent(kind, &websitePermissionDismissed)) {
    if (websitePermissionDismissed) {
      NSString *requestID = payload[@"id"];
      if (![payload[@"schemaVersion"] isEqual:@1] ||
          ![requestID isKindOfClass:NSString.class] ||
          ![_shaarMediaRequests[requestID] isEqualToString:tabID]) return;
      [_shaarMediaRequests removeObjectForKey:requestID];
      if (self.onWebsiteMediaDismissed) self.onWebsiteMediaDismissed(requestID);
      return;
    }
    NSString *windowID = String(event->window_id);
    NSString *requestID = payload[@"id"];
    if (!_shaarMediaConsentAvailable ||
        ![payload[@"schemaVersion"] isEqual:@1] ||
        ![requestID isKindOfClass:NSString.class] || !requestID.length ||
        requestID.length > 128 || _shaarMediaRequests[requestID] ||
        !_shaarTabs[tabID] ||
        ![profileID isEqualToString:_shaarTabProfiles[tabID]] ||
        ![windowID isEqualToString:_shaarTabWindows[tabID]]) return;
    _shaarMediaRequests[requestID] = tabID;
    NSMutableDictionary *request = [payload mutableCopy];
    request[@"profileID"] = profileID;
    request[@"tabID"] = tabID;
    request[@"windowID"] = windowID;
    request[@"boundToDocument"] = @(
        ARCWebsiteQuestionIsBoundToDocument(kind, _symbols.abi_minor ? _symbols.abi_minor() : 0));
    if (self.onWebsiteMediaRequest) {
      self.onWebsiteMediaRequest(request);
    } else {
      [self resolveWebsiteMediaRequestID:requestID accepted:NO];
    }
    return;
  }
  if ([kind isEqualToString:@"desktopCaptureDismissed"]) {
    [self receiveDesktopCaptureDismissal:payload tabID:tabID];
    return;
  }
  if ([kind isEqualToString:@"desktopCaptureRequested"]) {
    [self receiveDesktopCaptureRequest:event payload:payload tabID:tabID profileID:profileID];
    return;
  }
  BOOL chooserDismissed = NO;
  BOOL chooserUpdated = NO;
  if (_shaarDeviceChooserAvailable &&
      ShaarDeviceChooserKind(kind, &chooserDismissed, &chooserUpdated)) {
    NSString *requestID = payload[@"id"];
    NSString *windowID = String(event->window_id);
    if (![payload[@"schemaVersion"] isEqual:@1] || !ShaarDeviceChooserID(requestID)) return;
    if (chooserDismissed || chooserUpdated) {
      if (![_shaarDeviceChooserRequests[requestID] isEqualToString:tabID]) return;
      if (chooserDismissed) [_shaarDeviceChooserRequests removeObjectForKey:requestID];
      NSMutableDictionary *chooserEvent = [payload mutableCopy];
      chooserEvent[@"profileID"] = profileID;
      chooserEvent[@"tabID"] = tabID;
      chooserEvent[@"windowID"] = windowID;
      if (self.onDeviceChooserEvent) self.onDeviceChooserEvent(chooserEvent);
      return;
    }
    if (_shaarDeviceChooserRequests[requestID] ||
        !_shaarTabs[tabID] ||
        ![profileID isEqualToString:_shaarTabProfiles[tabID]] ||
        ![windowID isEqualToString:_shaarTabWindows[tabID]]) return;
    _shaarDeviceChooserRequests[requestID] = tabID;
    NSMutableDictionary *chooserEvent = [payload mutableCopy];
    chooserEvent[@"profileID"] = profileID;
    chooserEvent[@"tabID"] = tabID;
    chooserEvent[@"windowID"] = windowID;
    if (self.onDeviceChooserEvent) {
      self.onDeviceChooserEvent(chooserEvent);
    } else {
      [self resolveDeviceChooserRequestID:requestID optionID:nil];
    }
    return;
  }
  if ([kind isEqualToString:@"webShareRequested"] && _shaarWebShareAvailable) {
    [self receiveWebShareRequest:event payload:payload tabID:tabID profileID:profileID];
    return;
  }
  if ([kind isEqualToString:@"externalAppRequested"] && _shaarExternalAppReply) {
    NSString *requestID = payload[@"id"];
    NSString *windowID = String(event->window_id);
    NSString *pageURL = payload[@"pageURL"];
    NSString *scheme = payload[@"scheme"];
    id app = payload[@"app"];
    id origin = payload[@"origin"];
    if (![payload[@"schemaVersion"] isEqual:@1] ||
        ![requestID isKindOfClass:NSString.class] ||
        ![requestID hasPrefix:@"x"] || requestID.length < 2 || requestID.length > 11 ||
        _shaarExternalAppRequests[requestID] ||
        ![_shaarTabProfiles[tabID] isEqualToString:profileID] ||
        ![_shaarTabWindows[tabID] isEqualToString:windowID] ||
        !ShaarUTF8Field(pageURL, 4096, YES) || !ShaarUTF8Field(scheme, 64, YES) ||
        (app != NSNull.null && (!app || !ShaarUTF8Field(app, 256, NO))) ||
        (origin != NSNull.null && !ShaarUTF8Field(origin, 4096, YES))) {
      if ([requestID isKindOfClass:NSString.class] && requestID.UTF8String)
        _shaarExternalAppReply(requestID.UTF8String, 0);
      return;
    }
    _shaarExternalAppRequests[requestID] = tabID;
    NSDictionary *request = @{
      @"id": requestID, @"profileID": profileID, @"tabID": tabID,
      @"windowID": windowID, @"pageURL": pageURL,
      @"scheme": scheme, @"origin": origin, @"app": app,
    };
    if (self.onExternalAppRequest) self.onExternalAppRequest(request);
    else [self resolveExternalAppRequestID:requestID accepted:NO];
    return;
  }
  if ([kind isEqualToString:@"externalAppDismissed"] && _shaarExternalAppReply) {
    NSString *requestID = payload[@"id"];
    if (![payload[@"schemaVersion"] isEqual:@1] ||
        ![requestID isKindOfClass:NSString.class] ||
        ![_shaarExternalAppRequests[requestID] isEqualToString:tabID]) return;
    [_shaarExternalAppRequests removeObjectForKey:requestID];
    if (self.onExternalAppDismissed) self.onExternalAppDismissed(requestID);
    return;
  }
  if ([kind isEqualToString:@"printRequested"] && _shaarPrintAvailable) {
    [self receivePrintRequest:event payload:payload tabID:tabID profileID:profileID];
  }
}

- (void)handlePromptEvent:(const shaar_event *)event kind:(NSString *)kind
                  payload:(NSDictionary *)payload tabID:(NSString *)tabID
                profileID:(NSString *)profileID {
  if (event->kind == SHAAR_EVENT_JAVASCRIPT_DIALOG) {
    if (!_shaarJavaScriptDialogsAvailable) return;
    if ([kind isEqualToString:@"javascriptDialogRequested"]) {
      NSString *requestID = payload[@"id"];
      NSString *windowID = String(event->window_id);
      if (![payload[@"schemaVersion"] isEqual:@1] ||
          ![requestID isKindOfClass:NSString.class] || !requestID.length ||
          requestID.length > 64 || _shaarJavaScriptDialogRequests[requestID]) return;
      if (!_shaarTabs[tabID] || ![profileID isEqualToString:_shaarTabProfiles[tabID]] ||
          ![windowID isEqualToString:_shaarTabWindows[tabID]]) {
        // Nobody can see this page. If it stayed, it could not be closed, and Shaar not quit.
        const BOOL leaves = [payload[@"dialogType"] isEqual:@"beforeUnload"];
        [self answerDialogRequestID:requestID ofEvent:event profileID:profileID accepted:leaves];
        return;
      }
      _shaarJavaScriptDialogRequests[requestID] = tabID;
      if ([payload[@"dialogType"] isEqual:@"beforeUnload"]) [self pageAsksToLeave:requestID];
      NSMutableDictionary *request = [payload mutableCopy];
      request[@"profileID"] = profileID; request[@"tabID"] = tabID; request[@"windowID"] = windowID;
      if (self.onJavaScriptDialogRequest) self.onJavaScriptDialogRequest(request);
      else [self resolveJavaScriptDialogRequestID:requestID accepted:NO input:nil];
      return;
    }
    if ([kind isEqualToString:@"javascriptDialogDismissed"]) {
      NSString *requestID = payload[@"id"];
      if (![payload[@"schemaVersion"] isEqual:@1] || ![requestID isKindOfClass:NSString.class] ||
          ![_shaarJavaScriptDialogRequests[requestID] isEqualToString:tabID]) return;
      [_shaarJavaScriptDialogRequests removeObjectForKey:requestID];
      [_shaarBeforeUnloadRequests removeObject:requestID];
      [self restartQuitFailSafe];
      if (self.onJavaScriptDialogDismissed) self.onJavaScriptDialogDismissed(requestID);
    }
    return;
  }
  if (!_shaarSavePromptsAvailable) return;
  NSString *requestID = payload[@"id"];
  if ([kind isEqualToString:@"savePromptDismissed"]) {
    if (!ShaarSavePromptDismissIsValid(payload) ||
        ![_shaarSavePrompts[requestID] isEqualToString:tabID]) return;
    [_shaarSavePrompts removeObjectForKey:requestID];
    if (self.onSavePromptDismissed) self.onSavePromptDismissed(requestID);
    return;
  }
  NSString *windowID = String(event->window_id);
  if (!ShaarSavePromptRequestIsValid(payload) || _shaarSavePrompts[requestID] ||
      !_shaarTabs[tabID] ||
      ![profileID isEqualToString:_shaarTabProfiles[tabID]] ||
      ![windowID isEqualToString:_shaarTabWindows[tabID]]) return;
  _shaarSavePrompts[requestID] = tabID;
  NSMutableDictionary *request = [payload mutableCopy];
  request[@"profileID"] = profileID;
  request[@"tabID"] = tabID;
  request[@"windowID"] = windowID;
  if (self.onSavePromptRequest) self.onSavePromptRequest(request);
  else [self resolveSavePromptRequestID:requestID decision:@"ignore"];
}

- (BOOL)beginDevToolsOwner:(NSUInteger)owner tabID:(NSString *)tabID
                 profileID:(NSString *)profileID windowID:(NSString *)windowID
                 contextID:(NSString *)contextID {
  BOOL owned = contextID ? [self privateTabOwned:tabID windowID:windowID contextID:contextID]
                         : [self shaarDevToolsOwnsTabID:tabID profileID:profileID windowID:windowID];
  if (!owned) return NO;
  if (!_devToolsSessions) _devToolsSessions = [NSMutableDictionary dictionary];
  ARCDevToolsSession *session = _devToolsSessions[tabID];
  if (![session.windowID isEqual:windowID] ||
      !(contextID ? [session.contextID isEqual:contextID] : [session.profileID isEqual:profileID])) {
    session = [ARCDevToolsSession new];
    session.profileID = profileID;
    session.windowID = windowID;
    session.contextID = contextID;
    _devToolsSessions[tabID] = session;
  }
  if (owner == SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR) session.inspector = YES;
  else session.developer = YES;
  return YES;
}

- (void)endDevToolsOwner:(NSUInteger)owner tabID:(NSString *)tabID
               profileID:(NSString *)profileID windowID:(NSString *)windowID {
  ARCDevToolsSession *session = _devToolsSessions[tabID];
  if (!session) return;
  if (owner == SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR) {
    if (!session.inspector) return;
    session.inspector = NO;
  } else {
    if (!session.developer || ![session.profileID isEqual:profileID] ||
        ![session.windowID isEqual:windowID]) return;
    session.developer = NO;
  }
  if (session.inspector || session.developer) return;
  [_devToolsSessions removeObjectForKey:tabID];

  // The command client is separate from the panel recording. The current ABI
  // exposes these two domain disables but no ProtocolClient detach operation.
  for (NSString *method in @[@"Overlay.disable", @"Page.disable"]) {
    if (session.contextID) {
      if (![self privateTabOwned:tabID windowID:session.windowID contextID:session.contextID]) return;
      [self shaarPrivateDevToolsCall:method params:@{} capability:owner tabID:tabID
                           windowID:session.windowID contextID:session.contextID
                         completion:^(NSDictionary *, NSError *) {}];
    } else {
      if (![self shaarDevToolsOwnsTabID:tabID profileID:session.profileID windowID:session.windowID]) return;
      [self shaarDevToolsCall:method params:@{} capability:owner tabID:tabID
                   profileID:session.profileID windowID:session.windowID
                  completion:^(NSDictionary *, NSError *) {}];
    }
  }
}

- (void)handleDevToolsEvent:(const shaar_event *)event kind:(NSString *)kind
                    payload:(NSDictionary *)payload data:(NSData *)data
                      tabID:(NSString *)tabID profileID:(NSString *)profileID {
  if ([kind isEqualToString:@"panelEvent"] &&
      [payload[@"schemaVersion"] isEqual:@1] &&
      _shaarTabs[tabID] && [profileID isEqualToString:_shaarTabProfiles[tabID]] &&
      [String(event->window_id) isEqualToString:_shaarTabWindows[tabID]] &&
      self.onDevToolsPanelEvent) {
    self.onDevToolsPanelEvent(tabID, profileID, String(event->window_id), data,
                              event->sequence);
    return;
  }
  if ([kind isEqualToString:@"openURLRequested"]) {
    NSString *windowID = String(event->window_id);
    NSString *requestedProfile = payload[@"profileID"];
    if ([payload[@"schemaVersion"] intValue] != 1 ||
        ![payload[@"sourceWindowID"] isEqualToString:windowID] ||
        ![payload[@"sourceTabID"] isEqualToString:tabID] ||
        ![requestedProfile isKindOfClass:NSString.class] ||
        ![requestedProfile.uppercaseString isEqualToString:profileID]) return;
    NSMutableDictionary *request = [payload mutableCopy];
    request[@"profileID"] = profileID;
    NSString *contextID = String(event->session_id).uppercaseString;
    if (contextID.length) request[@"contextID"] = contextID;
    if (self.onDevToolsOpenURLRequest) self.onDevToolsOpenURLRequest(request);
    return;
  }
  if ([kind isEqualToString:@"controlStatus"] &&
      [payload[@"schemaVersion"] isEqual:@1] &&
      [[NSSet setWithArray:payload.allKeys] isSubsetOfSet:
          [NSSet setWithArray:@[@"schemaVersion", @"kind", @"enabled", @"connectionCount"]]] &&
      _shaarTabs[tabID] && [profileID isEqualToString:_shaarTabProfiles[tabID]] &&
      [String(event->window_id) isEqualToString:_shaarTabWindows[tabID]] &&
      [payload[@"enabled"] isKindOfClass:NSNumber.class] &&
      [payload[@"connectionCount"] isKindOfClass:NSNumber.class] &&
      self.onAgentBridgeStatus) {
    self.onAgentBridgeStatus(tabID, profileID, payload);
  }
}

- (void)handleFindEvent:(NSDictionary *)payload tabID:(NSString *)tabID {
  id nativeRequestID = payload[@"requestID"];
  NSString *token = [nativeRequestID isKindOfClass:NSString.class]
      ? _shaarFindTokens[nativeRequestID] : nil;
  int schemaVersion = 0, matchCount = 0, activeMatch = 0;
  id finalValue = payload[@"final"];
  if ([payload[@"kind"] isEqual:@"result"] &&
      ARCReadJSONInteger(payload[@"schemaVersion"], &schemaVersion) && schemaVersion == 1 &&
      ARCReadJSONInteger(payload[@"matchCount"], &matchCount) && matchCount >= 0 &&
      ARCReadJSONInteger(payload[@"activeMatch"], &activeMatch) && activeMatch >= -1 &&
      [finalValue isKindOfClass:NSNumber.class] &&
      CFGetTypeID((__bridge CFTypeRef)finalValue) == CFBooleanGetTypeID() &&
      token && [_shaarFindRequests[tabID] isEqualToString:nativeRequestID] &&
      _shaarTabs[tabID] && self.onFindResult)
    self.onFindResult(tabID, token, matchCount, activeMatch, [finalValue boolValue]);
}

- (void)handleWindowAndTabEvent:(const shaar_event *)event kind:(NSString *)kind
                        payload:(NSDictionary *)payload tabID:(NSString *)tabID
                      profileID:(NSString *)profileID {
  if (event->kind == SHAAR_EVENT_WINDOW) {
    if ([kind isEqualToString:@"closed"])
      [self finishWindowID:String(event->window_id)];
    return;
  }
  if ([kind isEqualToString:@"opened"]) {
    [self adoptOpenedTabFromEvent:event payload:payload profileID:profileID];
    return;
  }
  if ([kind isEqualToString:@"unhandled_file_drop"]) {
    if (event->session_id.size) return;
    NSString *windowID = String(event->window_id);
    if (!_shaarTabs[tabID] ||
        ![profileID isEqualToString:_shaarTabProfiles[tabID]] ||
        ![windowID isEqualToString:_shaarTabWindows[tabID]]) return;
    NSArray<NSString *> *urls = ARCUnhandledFileDropURLsFromPayload(
        payload, _symbols.abi_minor(), event->session_id.size != 0);
    if (urls.count && self.onUnhandledFileDrop) {
      self.onUnhandledFileDrop(windowID, tabID, urls,
                               ARCUnhandledFileDropForegroundFromPayload(payload));
    }
    return;
  }
  if ([kind isEqualToString:@"activated"]) {
    NSString *windowID = String(event->window_id);
    if (!_shaarTabs[tabID] ||
        ![profileID isEqualToString:_shaarTabProfiles[tabID]] ||
        ![windowID isEqualToString:_shaarTabWindows[tabID]]) return;
    // A nested page/extension activation can inherit source=host while the
    // engine is inside ActivateTabAt. Drop only the host's requested target;
    // accepting a different tab also invalidates stale host completions.
    if (ARCShouldIgnoreHostTabActivation(payload[@"source"], tabID,
                                         _shaarSelectedTabs[windowID])) return;
    NSString *previousTabID = _shaarSelectedTabs[windowID];
    _shaarSelectedTabs[windowID] = tabID;
    if (![previousTabID isEqualToString:tabID]) {
      [self shaarReconcileExtensionPopupForWindowID:windowID
                                      selectedTabID:tabID
                                          profileID:profileID];
    }
    if (self.onTabActivated)
      self.onTabActivated(tabID, profileID);
    return;
  }
  if ([kind isEqualToString:@"closed"]) {
    for (NSString *requestID in [_shaarMediaRequests allKeysForObject:tabID])
      [self resolveWebsiteMediaRequestID:requestID accepted:NO];
    for (NSString *requestID in [_shaarCaptureRequests allKeysForObject:tabID])
      [self resolveDesktopCaptureRequestID:requestID sourceID:nil];
    for (NSString *requestID in [_shaarDeviceChooserRequests allKeysForObject:tabID])
      [self resolveDeviceChooserRequestID:requestID optionID:nil];
    for (NSString *requestID in [_shaarShareRequests allKeysForObject:tabID])
      [self resolveWebShareRequestID:requestID outcome:@"cancelled"];
    for (NSString *requestID in [_shaarExternalAppRequests allKeysForObject:tabID])
      [self resolveExternalAppRequestID:requestID accepted:NO];
    [self cancelExtensionInstallRequestsForTabID:tabID];
    for (NSString *requestID in [_shaarPrintRequests allKeysForObject:tabID])
      [self resolvePrintRequestID:requestID accepted:NO];
    for (NSString *requestID in [_shaarHTTPAuthRequests allKeysForObject:tabID])
      [self resolveHTTPAuthRequestID:requestID tabID:tabID username:nil password:nil];
    [self endJavaScriptDialogsOfTabID:tabID];
    for (NSString *requestID in [_shaarSavePrompts allKeysForObject:tabID])
      [self resolveSavePromptRequestID:requestID decision:@"ignore"];
    NSString *mappedWindowID = _shaarTabWindows[tabID];
    NSString *windowID = String(event->window_id);
    if (!windowID.length) windowID = mappedWindowID;
    if (windowID && [_shaarSelectedTabs[windowID] isEqualToString:tabID])
      [_shaarSelectedTabs removeObjectForKey:windowID];
    [_devToolsSessions removeObjectForKey:tabID];
    [self forgetDevToolsDecodeQueueForTabID:tabID];
    [_shaarTabs removeObjectForKey:tabID];
    [_shaarClearedActiveTabs removeObject:tabID];
    [self forgetShaarMediaForTabID:tabID];
    [self stopFindingInTabID:tabID];
    [_shaarTabWindows removeObjectForKey:tabID];
    [_shaarTabProfiles removeObjectForKey:tabID];
    if (self.onTabClosed && windowID.length) self.onTabClosed(tabID, windowID);
    return;
  }
  if ([kind isEqualToString:@"fullscreen"]) {
    id active = payload[@"active"];
    if ([payload[@"schemaVersion"] isEqual:@1] && _shaarTabs[tabID] &&
        [profileID isEqualToString:_shaarTabProfiles[tabID]] &&
        [String(event->window_id) isEqualToString:_shaarTabWindows[tabID]] &&
        [active isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)active) == CFBooleanGetTypeID() &&
        self.onTabFullscreenChanged)
      self.onTabFullscreenChanged(tabID, [active boolValue]);
    return;
  }
  if ([kind isEqualToString:@"activationRequested"]) {
    NSString *reason = payload[@"reason"];
    if ([payload[@"schemaVersion"] isEqual:@1] && _shaarTabs[tabID] &&
        [profileID isEqualToString:_shaarTabProfiles[tabID]] &&
        [String(event->window_id) isEqualToString:_shaarTabWindows[tabID]] &&
        [reason isKindOfClass:NSString.class] && self.onTabActivationRequest)
      self.onTabActivationRequest(tabID, reason);
    return;
  }
  if ([kind isEqualToString:@"lifecycle"]) {
    if (_shaarTabs[tabID] && self.onTabLifecycle) {
      NSString *state = [payload[@"state"] isKindOfClass:NSString.class] ? payload[@"state"] : @"";
      self.onTabLifecycle(tabID, state, [payload[@"audible"] boolValue],
                          [payload[@"capturing"] boolValue]);
    }
  }
}

- (void)handleDownloadAndMediaEvent:(const shaar_event *)event payload:(NSDictionary *)payload
                              tabID:(NSString *)tabID profileID:(NSString *)profileID {
  if (event->kind == SHAAR_EVENT_DOWNLOAD) {
    [self shaarReceiveDownloadEventForProfileID:
        [self shaarProfileIDForNativeID:String(event->profile_id)] payload:payload];
    return;
  }
  if (_shaarTabs[tabID] && [profileID isEqualToString:_shaarTabProfiles[tabID]] &&
      [String(event->window_id) isEqualToString:_shaarTabWindows[tabID]])
    [self receiveShaarMediaEventForTabID:tabID payload:payload];
}

- (void)handleNavigationEvent:(NSDictionary *)payload tabID:(NSString *)tabID {
  if (!_shaarTabs[tabID]) return;
  NSString *url = [payload[@"url"] isKindOfClass:NSString.class] ? payload[@"url"] : @"";
  NSString *title = [payload[@"title"] isKindOfClass:NSString.class] ? payload[@"title"] : @"";
  if (self.onTabChanged) {
    self.onTabChanged(tabID, url, title, [payload[@"loading"] boolValue],
                      [payload[@"canGoBack"] boolValue], [payload[@"canGoForward"] boolValue]);
  }
  if ([payload[@"phase"] isEqualToString:@"committed"] && self.onDocumentCommitted)
    self.onDocumentCommitted(tabID, _shaarTabProfiles[tabID] ?: @"",
                             payload[@"sameDocument"] == (__bridge id)kCFBooleanTrue);
  if ([payload[@"phase"] isEqualToString:@"committed"] && self.onLibraryChanged)
    self.onLibraryChanged(_shaarTabProfiles[tabID] ?: @"", @"history");
  NSDictionary *failure = [payload[@"failure"] isKindOfClass:NSDictionary.class]
      ? payload[@"failure"] : nil;
  if ([failure[@"descriptionCode"] isEqualToString:@"renderer_gone"] && self.onRendererGone)
    self.onRendererGone(tabID, _shaarTabProfiles[tabID] ?: @"", @"renderer_gone", 0);
}

- (void)resolveHTTPAuthRequestID:(NSString *)requestID tabID:(NSString *)tabID
                        username:(NSString *)username password:(NSString *)password {
  if (![_shaarHTTPAuthRequests[requestID] isEqualToString:tabID]) return;
  [_shaarHTTPAuthRequests removeObjectForKey:requestID];
  NSMutableDictionary *payload = [@{@"schemaVersion": @1, @"id": requestID,
                                    @"cancelled": @(username == nil || password == nil)} mutableCopy];
  if (username && password) {
    payload[@"username"] = username;
    payload[@"password"] = password;
  }
  [self submitTabID:tabID operation:kShaarHTTPCredentialsReply payload:payload];
}

- (NSValue *)loadedProfileValueForID:(NSString *)profileID {
  if (!_shaarEngine) return nil;
  NSValue *value = _shaarProfiles[profileID];
  if (value) return value;
  for (NSString *key in _shaarProfiles) {
    if ([key caseInsensitiveCompare:profileID] == NSOrderedSame) return _shaarProfiles[key];
  }
  return nil;
}

- (BOOL)applyLiveHttpsOnly:(BOOL)enabled profileID:(NSString *)profileID {
  NSValue *value = [self loadedProfileValueForID:profileID];
  if (!_shaarEngine || !_shaarLibrary || !value) return NO;
  auto setter = _shaarLibrary ? reinterpret_cast<shaar_error_code (*)(shaar_profile *, int, shaar_error *)>(dlsym(_shaarLibrary, "shaar_profile_set_https_only")) : nullptr;
  shaar_profile *profile = static_cast<shaar_profile *>(value.pointerValue);
  if (!setter || !profile) return NO;
  shaar_error error = EmptyError();
  return setter(profile, enabled ? 1 : 0, &error) == SHAAR_OK;
}

- (void)seedHttpsOnlyForProfileID:(NSString *)profileID {
  NSString *canonical = ARCCanonicalProfileID(profileID);
  if (!canonical || !_shaarUserDataDirectory) return;
  NSNumber *applied = ARCSeedHttpsOnlyPreference(
      _shaarUserDataDirectory, canonical, _shaarHttpsOnly[canonical]);
  if (applied) _shaarHttpsOnly[canonical] = applied;
}

- (BOOL)setHttpsOnlyModeEnabled:(BOOL)enabled forProfileID:(NSString *)profileID {
  NSString *canonical = ARCCanonicalProfileID(profileID);
  if (!canonical) return NO;
  BOOL loaded = [self loadedProfileValueForID:profileID] != nil;
  return ARCCommitHttpsOnlyModeChange(
      _shaarHttpsOnly, _shaarHttpsOnlyDirtyProfiles, canonical, enabled, loaded,
      ^BOOL(BOOL value) {
        // Loaded profiles persist through the engine's PrefService below. A stored
        // choice can also arrive before loadProfileID creates a new profile.
        if (loaded || !_shaarUserDataDirectory) return YES;
        return ARCPrepareFedCmForProfile(_shaarUserDataDirectory, canonical, _symbols.abi_minor()) &&
               ARCWriteHttpsOnlyPreference(_shaarUserDataDirectory, canonical, value);
      },
      ^BOOL(BOOL value) {
        return [self applyLiveHttpsOnly:value profileID:profileID];
      });
}

- (NSArray<NSString *> *)profileDirectoryEntriesBeforeOpenForProfileID:(NSString *)profileID {
  return _shaarProfileFilesBeforeOpen[profileID] ?: @[];
}

- (void)loadProfileID:(NSString *)profileID completion:(void (^)(NSError *))completion {
  NSString *canonicalID = ARCCanonicalProfileID(profileID);
  NSString *validatedID = ARCValidatedProfileID(profileID);
  if (!canonicalID || !validatedID || [self isPrivateIdentity:validatedID]) {
    completion(ShaarError(@"Invalid profile identity or engine not ready."));
    return;
  }
  profileID = validatedID;
  if (_shaarProfiles[profileID]) {
    NSMutableArray *waiters = _shaarProfileWaiters[profileID];
    if (waiters) [waiters addObject:[completion copy]];
    else completion(nil);
    return;
  }
  if (_shaarUserDataDirectory &&
      !ARCPrepareFedCmForProfile(_shaarUserDataDirectory, canonicalID, _symbols.abi_minor())) {
    completion(ShaarError(@"Shaar could not open the profile."));
    return;
  }
  [self seedHttpsOnlyForProfileID:profileID];
  _shaarProfileWaiters[profileID] = [NSMutableArray arrayWithObject:[completion copy]];
  NSString *directory = [@"Profile " stringByAppendingString:canonicalID];
  NSArray<NSString *> *entries = nil;
  if (_shaarUserDataDirectory) {
    NSURL *profileDirectory = [_shaarUserDataDirectory URLByAppendingPathComponent:directory
                                                                       isDirectory:YES];
    entries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:profileDirectory.path
                                                                 error:nil];
  }
  _shaarProfileFilesBeforeOpen[profileID] =
      [entries sortedArrayUsingSelector:@selector(compare:)] ?: @[];
  __weak ARCShaarRuntime *weakSelf = self;
  void (^reply)(NSError *) = ^(NSError *failure) {
    if (failure) {
      [weakSelf finishProfileLoadID:profileID error:failure];
      return;
    }
    [weakSelf submitProfileID:profileID operation:SHAAR_OP_BOOKMARK_WATCH
                       payload:@{@"schemaVersion": @1, @"enabled": @YES}
                    completion:nil];
    [weakSelf keepHistoryOfProfileID:profileID completion:nil];
    [weakSelf shaarPrimeSiteControlsForProfileID:profileID completion:^{
      [weakSelf shaarPrimeEngineServicesForProfileID:profileID completion:^{
        [weakSelf finishProfileLoadID:profileID error:nil];
      }];
    }];
  };
  uintptr_t token = ARCShaarRepliesInternal::ShaarReplies().Insert(^(const shaar_result *result) {
    reply(result && result->size >= sizeof(*result) &&
          result->error.size >= sizeof(result->error) && result->error.code == SHAAR_OK
        ? nil : ShaarError(@"Shaar could not load the profile."));
  });
  void *context = reinterpret_cast<void *>(token);
  shaar_profile *profile = nullptr;
  shaar_error error = EmptyError();
  shaar_error_code status = _symbols.profile_open(
      _shaarEngine, Bytes(canonicalID), Bytes(directory), 1, _nextRequestID++,
      ARCShaarRepliesInternal::ShaarReplyCallback, context, &profile, &error);
  if (status != SHAAR_OK) {
    ARCShaarRepliesInternal::ShaarReplies().Take(token);
    [self finishProfileLoadID:profileID error:ShaarError(@"Shaar could not open the profile.")];
    return;
  }
  [self storeProfileValue:[NSValue valueWithPointer:profile] forID:profileID];
}

- (void)storeProfileValue:(NSValue *)value forID:(NSString *)profileID {
  if (_shaarProfileWaiters[profileID]) _shaarProfiles[profileID] = value;
}

- (void)clearProfileHandlesForTeardown {
  for (NSString *profileID in [_shaarProfileWaiters.allKeys copy]) {
    [self finishProfileLoadID:profileID
                        error:ShaarError(@"Shaar engine is shutting down.")];
  }
  [_shaarProfiles removeAllObjects];
  [_shaarProfileWaiters removeAllObjects];
  [_shaarTabProfiles removeAllObjects];
}

- (void)finishProfileLoadID:(NSString *)profileID error:(NSError *)error {
  NSArray *waiters = [_shaarProfileWaiters[profileID] copy];
  [_shaarProfileWaiters removeObjectForKey:profileID];
  if (error) [_shaarProfiles removeObjectForKey:profileID];
  for (id pending in waiters) {
    void (^complete)(NSError *) = pending;
    complete(error);
  }
}

- (shaar_engine *)privateEngineHandle { return _shaarEngine; }
- (shaar_engine *)shaarEngineHandle { return _shaarEngine; }
- (uint64_t)nextRequestID { return _nextRequestID++; }
- (shaar_profile *)shaarProfileHandleForID:(NSString *)profileID {
  return (shaar_profile *)[self loadedProfileValueForID:profileID].pointerValue;
}
- (shaar_window *)shaarWindowHandleForID:(NSString *)windowID {
  return (shaar_window *)_shaarWindows[windowID].pointerValue;
}
- (shaar_tab *)shaarTabHandleForID:(NSString *)tabID {
  return (shaar_tab *)_shaarTabs[tabID].pointerValue;
}
- (uint64_t)nextPrivateDevToolsRequestID { return _nextRequestID++; }
- (shaar_profile *)privateProfileHandleForID:(NSString *)profileID {
  return _shaarEngine ? (shaar_profile *)_shaarProfiles[profileID].pointerValue : nullptr;
}

- (NSString *)primaryWindowID { return _shaarPrimaryWindowID; }
- (BOOL)isQuitting { return _shaarQuitting; }
- (NSString *)chromiumVersion { return @"159.0.8154.113"; }
- (NSWindow *)window { return [self windowForID:_shaarPrimaryWindowID]; }
- (NSView *)hostView { return [self hostViewForWindowID:_shaarPrimaryWindowID]; }

- (BOOL)createWindowID:(NSString *)windowID error:(NSError **)error {
  if ([_shaarRetiredWindowIDs containsObject:windowID] ||
      [self privateIdentityOccupied:windowID]) {
    if (error) *error = ShaarError(@"Invalid or reused native window identity.");
    return NO;
  }
  if (!_shaarEngine || _shaarWindows[windowID]) return NO;
  shaar_window *window = nullptr;
  shaar_error nativeError = EmptyError();
  const shaar_error_code status = _symbols.window_open(
      _shaarEngine, SHAAR_WINDOW_REGULAR, nullptr, Bytes(windowID), &window,
      &nativeError);
  if (status != SHAAR_OK) {
    if (error) *error = ShaarError(@"Shaar could not open the window.");
    return NO;
  }
  _shaarWindows[windowID] = [NSValue valueWithPointer:window];
  NSWindow *nativeWindow = (__bridge NSWindow *)_symbols.window_native_window(window);
  if (nativeWindow) {
    InstallShaarPageHostWindowRedispatchGuard(nativeWindow);
    InstallHiddenBrowserWindowSuppressionGuard();
    InstallStatusSurfaceFocusGuard();
    [self observeHostWindowClose:nativeWindow windowID:windowID];
  }
  return YES;
}

- (void)observeHostWindowClose:(NSWindow *)nativeWindow windowID:(NSString *)windowID {
  if (!nativeWindow || !windowID.length) return;
  if (!_hostCloseObservers) _hostCloseObservers = [NSMutableDictionary dictionary];
  NSString *key = [windowID copy];
  id existing = _hostCloseObservers[key];
  if (existing) {
    [NSNotificationCenter.defaultCenter removeObserver:existing];
    [_hostCloseObservers removeObjectForKey:key];
  }
  __weak ARCShaarRuntime *weakSelf = self;
  _hostCloseObservers[key] = [NSNotificationCenter.defaultCenter
      addObserverForName:NSWindowWillCloseNotification object:nativeWindow
                   queue:nil usingBlock:^(NSNotification *notification) {
    ARCShaarRuntime *owner = weakSelf;
    if (!owner) return;
    id closeObserver = owner->_hostCloseObservers[key];
    if (closeObserver) {
      [NSNotificationCenter.defaultCenter removeObserver:closeObserver];
      [owner->_hostCloseObservers removeObjectForKey:key];
    }
    BOOL alreadyClosing = [owner->_shaarClosingWindowIDs containsObject:key];
    BOOL notifiedClosing = alreadyClosing;
    if (!alreadyClosing && !owner->_shaarQuitting) {
      notifiedClosing = [owner closeWindowID:key];
    }
    if (!notifiedClosing && owner.onWindowClosing) {
      owner.onWindowClosing(key, YES);
    }
    [owner finishWindowID:key];
  }];
}

- (BOOL)closeWindowID:(NSString *)windowID {
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  if (!window) return NO;
  if (!_shaarClosingWindowIDs) _shaarClosingWindowIDs = [NSMutableSet set];
  [_shaarClosingWindowIDs addObject:windowID];
  if (self.onWindowClosing) self.onWindowClosing(windowID, YES);
  shaar_error error = EmptyError();
  if (_symbols.window_close(window, &error) != SHAAR_OK) {
    [_shaarClosingWindowIDs removeObject:windowID];
    if (self.onWindowClosing) self.onWindowClosing(windowID, NO);
    return NO;
  }
  return YES;
}

- (BOOL)isWindowOpenID:(NSString *)windowID {
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  return window && _symbols.window_native_window(window) != nullptr;
}

- (void)retireClosedWindowID:(NSString *)windowID {
  [self finishWindowID:windowID];
}

- (void)finishWindowID:(NSString *)windowID {
  if (!_shaarWindows[windowID]) return;
  [_shaarClosingWindowIDs removeObject:windowID];
  [_shaarRetiredWindowIDs addObject:windowID];
  id closeObserver = _hostCloseObservers[windowID];
  if (closeObserver) [NSNotificationCenter.defaultCenter removeObserver:closeObserver];
  [_hostCloseObservers removeObjectForKey:windowID];
  [_shaarSelectedTabs removeObjectForKey:windowID];
  for (NSString *requestID in [_shaarShareRequests.allKeys copy]) {
    NSString *tabID = _shaarShareRequests[requestID];
    if ([_shaarTabWindows[tabID] isEqualToString:windowID])
      [self resolveWebShareRequestID:requestID outcome:@"cancelled"];
  }
  for (NSString *requestID in [_shaarExternalAppRequests.allKeys copy]) {
    NSString *tabID = _shaarExternalAppRequests[requestID];
    if ([_shaarTabWindows[tabID] isEqualToString:windowID])
      [self resolveExternalAppRequestID:requestID accepted:NO];
  }
  NSMutableArray<NSString *> *closedTabIDs = [NSMutableArray array];
  for (NSString *tabID in [_shaarTabWindows.allKeys copy]) {
    if (![_shaarTabWindows[tabID] isEqualToString:windowID]) continue;
    [closedTabIDs addObject:tabID];
    for (NSString *requestID in [_shaarMediaRequests allKeysForObject:tabID]) [self resolveWebsiteMediaRequestID:requestID accepted:NO];
    for (NSString *requestID in [_shaarCaptureRequests allKeysForObject:tabID]) [self resolveDesktopCaptureRequestID:requestID sourceID:nil];
    for (NSString *requestID in [_shaarDeviceChooserRequests allKeysForObject:tabID]) [self resolveDeviceChooserRequestID:requestID optionID:nil];
    [self cancelExtensionInstallRequestsForTabID:tabID];
    for (NSString *requestID in [_shaarPrintRequests allKeysForObject:tabID]) [self resolvePrintRequestID:requestID accepted:NO];
    for (NSString *requestID in [_shaarHTTPAuthRequests allKeysForObject:tabID]) [self resolveHTTPAuthRequestID:requestID tabID:tabID username:nil password:nil];
    [self endJavaScriptDialogsOfTabID:tabID];
    for (NSString *requestID in [_shaarSavePrompts allKeysForObject:tabID]) [self resolveSavePromptRequestID:requestID decision:@"ignore"];
    NSString *findID = _shaarFindRequests[tabID];
    if (findID) { [_shaarFindTokens removeObjectForKey:findID]; [_shaarFindRequests removeObjectForKey:tabID]; }
    [_shaarClearedActiveTabs removeObject:tabID];
    [_devToolsSessions removeObjectForKey:tabID];
    [self forgetDevToolsDecodeQueueForTabID:tabID];
    [_shaarTabs removeObjectForKey:tabID];
    [_shaarTabWindows removeObjectForKey:tabID];
    [_shaarTabProfiles removeObjectForKey:tabID];
  }
  [_shaarWindows removeObjectForKey:windowID];
  [self closeExtensionPopupForWindowID:windowID];
  if (self.onWindowClosed) self.onWindowClosed(windowID, _shaarQuitting);
  if (self.onTabClosed) {
    for (NSString *tabID in closedTabIDs) self.onTabClosed(tabID, windowID);
  }
  if (self.onWindowClosing) self.onWindowClosing(windowID, NO);
}

- (NSWindow *)windowForID:(NSString *)windowID {
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  return window ? (__bridge NSWindow *)_symbols.window_native_window(window) : nil;
}

- (NSView *)hostViewForWindowID:(NSString *)windowID {
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  if (!window) return nil;
  // PageViewHost observes its own frame changes.
  return (__bridge NSView *)_symbols.window_host_view(window);
}

/// The tab as the engine knows it, also one that Shaar has not taken over yet.
- (shaar_tab *)engineTabForID:(NSString *)tabID windowID:(NSString *)windowID {
  if (!_symbols.tab_find || !_shaarEngine) return nullptr;
  shaar_tab *tab = nullptr;
  shaar_error error = EmptyError();
  const shaar_error_code found =
      _symbols.tab_find(_shaarEngine, Bytes(windowID), Bytes(tabID), &tab, &error);
  return found == SHAAR_OK ? tab : nullptr;
}

/// Nobody can answer the dialog of a tab that Shaar does not know, and its page would wait.
- (void)answerDialogRequestID:(NSString *)requestID ofEvent:(const shaar_event *)event
                    profileID:(NSString *)profileID accepted:(BOOL)accepted {
  NSString *windowID = String(event->window_id);
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = (shaar_profile *)_shaarProfiles[profileID].pointerValue;
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  shaar_tab *tab = [self engineTabForID:String(event->tab_id) windowID:windowID];
  if (!scope.profile || !window || !tab) return;
  NSData *json = [NSJSONSerialization
      dataWithJSONObject:@{@"schemaVersion": @1, @"id": requestID,
                           @"accepted": @(accepted), @"input": @""}
                 options:0 error:nil];
  shaar_error error = EmptyError();
  [self submitScope:scope window:window tab:tab operation:SHAAR_OP_JAVASCRIPT_DIALOG_REPLY
               json:json reply:nil error:&error];
}

- (void)adoptOpenedTabFromEvent:(const shaar_event *)event
                        payload:(NSDictionary *)payload
                      profileID:(NSString *)profileID {
  if (!_symbols.tab_find || !_shaarEngine || event->session_id.size) return;
  if ([payload[@"schemaVersion"] intValue] != 1) return;
  NSString *tabID = String(event->tab_id);
  NSString *windowID = String(event->window_id);
  if (!tabID.length || !windowID.length || _shaarTabs[tabID]) return;
  NSString *openerID = [payload[@"openerTabID"] isKindOfClass:NSString.class]
      ? payload[@"openerTabID"] : nil;
  NSString *storedProfile = openerID.length ? _shaarTabProfiles[openerID] : nil;
  if (storedProfile.length) profileID = storedProfile;
  shaar_tab *tab = [self engineTabForID:tabID windowID:windowID];
  if (!tab) return;
  if (!_shaarWindows[windowID] || !_shaarProfiles[profileID]) {
    _shaarTabs[tabID] = [NSValue valueWithPointer:tab];
    [self closeTabID:tabID];
    return;
  }
  _shaarTabs[tabID] = [NSValue valueWithPointer:tab];
  _shaarTabWindows[tabID] = windowID;
  _shaarTabProfiles[tabID] = profileID;
  NSString *url = [payload[@"url"] isKindOfClass:NSString.class] ? payload[@"url"] : @"";
  if (self.onNewTab) {
    self.onNewTab(tabID, profileID, url, openerID, [payload[@"foreground"] boolValue]);
  } else {
    [self closeTabID:tabID];
  }
}

- (NSString *)windowIDForTabID:(NSString *)tabID { return _shaarTabWindows[tabID]; }
- (NSString *)profileIDForTabID:(NSString *)tabID { return _shaarTabProfiles[tabID]; }

- (NSArray<NSString *> *)shaarTabIDsForProfileID:(NSString *)profileID {
  if (!profileID.length || !_shaarEngine) return @[];
  NSMutableArray<NSString *> *tabIDs = [NSMutableArray array];
  [_shaarTabProfiles enumerateKeysAndObjectsUsingBlock:^(NSString *tabID, NSString *owner, BOOL *stop) {
    (void)stop;
    if (_shaarTabs[tabID] && [owner caseInsensitiveCompare:profileID] == NSOrderedSame)
      [tabIDs addObject:tabID];
  }];
  return tabIDs;
}

- (BOOL)openTabID:(NSString *)tabID profileID:(NSString *)profileID windowID:(NSString *)windowID
               url:(NSString *)url error:(NSError **)error {
  if ([self isPrivateIdentity:tabID] || [self isPrivateIdentity:profileID]) {
    if (error) *error = ShaarError(@"Private identities cannot enter regular tab ownership.");
    return NO;
  }
  if (![self isWindowOpenID:windowID]) {
    if (error) *error = ShaarStatusError(@"Shaar window is closed.", SHAAR_NOT_FOUND);
    return NO;
  }
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  shaar_profile *profile = (shaar_profile *)_shaarProfiles[profileID].pointerValue;
  if (!window || !profile || _shaarTabs[tabID]) {
    if (error) *error = ShaarError(@"Shaar tab scope is unavailable.");
    return NO;
  }
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = profile;
  shaar_tab *tab = nullptr;
  shaar_error nativeError = EmptyError();
  const shaar_error_code status = _symbols.tab_open(
      scope, window, Bytes(tabID), Bytes(url), 0, &tab, &nativeError);
  if (status != SHAAR_OK) {
    if (_shaarTesting) {
      fprintf(stderr, "Shaar tab_open failed: status=%d native=%d profile=%s window=%s\n",
              (int)status, (int)nativeError.code, profileID.UTF8String,
              windowID.UTF8String);
    }
    if (error) *error = ShaarStatusError(@"Shaar could not open the tab.", status);
    return NO;
  }
  _shaarTabs[tabID] = [NSValue valueWithPointer:tab];
  _shaarTabWindows[tabID] = windowID;
  _shaarTabProfiles[tabID] = profileID;
  if (self.onTabChanged) self.onTabChanged(tabID, url, @"", url.length > 0, NO, NO);
  return YES;
}

- (BOOL)openTabID:(NSString *)tabID profileID:(NSString *)profileID url:(NSString *)url
              error:(NSError **)error {
  return [self openTabID:tabID profileID:profileID windowID:_shaarPrimaryWindowID
                    url:url error:error];
}

- (BOOL)supportsOpenFileTab {
  return _symbols.abi_minor != nullptr &&
         _symbols.abi_minor() >= kShaarTabOpenFileABIMinor &&
         _symbols.tab_open_file != nullptr;
}

- (BOOL)openFileTabID:(NSString *)tabID profileID:(NSString *)profileID windowID:(NSString *)windowID
                  url:(NSString *)url error:(NSError **)error {
  if ([self isPrivateIdentity:tabID] || [self isPrivateIdentity:profileID]) {
    if (error) *error = ShaarError(@"Private identities cannot enter regular tab ownership.");
    return NO;
  }
  if (!ARCIsAllowedLocalFileURL(url)) {
    if (error) *error = ShaarStatusError(@"Shaar could not open the tab.", SHAAR_POLICY_BLOCKED);
    return NO;
  }
  if (![self isWindowOpenID:windowID]) {
    if (error) *error = ShaarStatusError(@"Shaar window is closed.", SHAAR_NOT_FOUND);
    return NO;
  }
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  shaar_profile *profile = (shaar_profile *)_shaarProfiles[profileID].pointerValue;
  if (!window || !profile || _shaarTabs[tabID]) {
    if (error) *error = ShaarError(@"Shaar tab scope is unavailable.");
    return NO;
  }
  if (![self supportsOpenFileTab]) {
    if (error) {
      *error = ShaarStatusError(@"Shaar could not open the tab.", SHAAR_UNSUPPORTED_CAPABILITY);
    }
    return NO;
  }
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = profile;
  shaar_tab *tab = nullptr;
  shaar_error nativeError = EmptyError();
  const shaar_error_code status = _symbols.tab_open_file(
      scope, window, Bytes(tabID), Bytes(url), 0, &tab, &nativeError);
  if (status != SHAAR_OK || !tab) {
    if (_shaarTesting) {
      fprintf(stderr, "Shaar tab_open_file failed: status=%d native=%d profile=%s window=%s\n",
              (int)status, (int)nativeError.code, profileID.UTF8String,
              windowID.UTF8String);
    }
    if (error) {
      *error = ShaarStatusError(
          @"Shaar could not open the tab.", status != SHAAR_OK ? status : SHAAR_CHROMIUM_ERROR);
    }
    return NO;
  }
  _shaarTabs[tabID] = [NSValue valueWithPointer:tab];
  _shaarTabWindows[tabID] = windowID;
  _shaarTabProfiles[tabID] = profileID;
  if (self.onTabChanged) self.onTabChanged(tabID, url, @"", url.length > 0, NO, NO);
  return YES;
}

- (NSView *)viewForTabID:(NSString *)tabID {
  shaar_tab *tab = (shaar_tab *)_shaarTabs[tabID].pointerValue;
  return tab ? (__bridge NSView *)_symbols.tab_host_view(tab) : nil;
}

- (void)activateTabID:(NSString *)tabID {
  NSString *windowID = _shaarTabWindows[tabID];
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  shaar_tab *tab = (shaar_tab *)_shaarTabs[tabID].pointerValue;
  if (!window || !tab) return;
  shaar_error error = EmptyError();
  if (_symbols.tab_view_attach(_shaarEngine, window, tab, &error) != SHAAR_OK) return;
  NSString *previousTabID = _shaarSelectedTabs[windowID];
  NSString *nextProfileID = _shaarTabProfiles[tabID];
  _shaarSelectedTabs[windowID] = tabID;
  if (![previousTabID isEqualToString:tabID]) {
    [self shaarReconcileExtensionPopupForWindowID:windowID
                                    selectedTabID:tabID
                                        profileID:nextProfileID];
  }
  [_shaarClearedActiveTabs removeObject:tabID];
  // Native notifications must unwind before reentering TabStripModel. Host
  // actions can activate immediately, without waiting behind Chromium's pump.
  __weak ARCShaarRuntime *weakSelf = self;
  ARCDispatchShaarTabActivation(^{
    ARCShaarRuntime *owner = weakSelf;
    if (!owner || !owner->_shaarEngine || !owner->_shaarTabs[tabID] ||
        ![owner->_shaarSelectedTabs[windowID] isEqualToString:tabID]) return;
    [owner shaarSubmit:SHAAR_OP_WINDOW_ACTIVATE_TAB
            profileID:owner->_shaarTabProfiles[tabID] tabID:tabID
              payload:@{@"schemaVersion": @1, @"tabID": tabID}
           completion:^(NSDictionary *, NSError *error) {
      ARCShaarRuntime *current = weakSelf;
      // Wait for the native completion task, after Chromium's tab-strip update
      // unwinds. Swift can then restore the page once rather than cycling
      // reconcile/activate to repair presentation.
      if (error || !current || !current->_shaarTabs[tabID] ||
          ![current->_shaarSelectedTabs[windowID] isEqualToString:tabID]) return;
      if (current.onTabActivated)
        current.onTabActivated(tabID, current->_shaarTabProfiles[tabID]);
    }];
  });
}

- (void)focusTabID:(NSString *)tabID {
  NSString *windowID = _shaarTabWindows[tabID];
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  shaar_tab *tab = (shaar_tab *)_shaarTabs[tabID].pointerValue;
  if (!window || !tab) return;
  shaar_error error = EmptyError();
  _symbols.tab_view_focus(_shaarEngine, window, tab, &error);
}

- (BOOL)supportsNativePrint { return _symbols.tab_print != nullptr; }

/// The live tab handle when `tabID` is the selected tab of `windowID` in `profileID`.
- (nullable shaar_tab *)selectedTabHandleForID:(NSString *)tabID
                                      windowID:(NSString *)windowID
                                     profileID:(NSString *)profileID {
  if (!windowID.length || !tabID.length ||
      ![_shaarSelectedTabs[windowID] isEqualToString:tabID]) return nullptr;
  return [self tabHandleForID:tabID windowID:windowID profileID:profileID];
}

/// The live tab handle of `tabID` in `windowID` and `profileID`, selected or not.
- (nullable shaar_tab *)tabHandleForID:(NSString *)tabID
                              windowID:(NSString *)windowID
                             profileID:(NSString *)profileID {
  if (!NSThread.isMainThread || !_shaarEngine || !tabID.length || !windowID.length ||
      !profileID.length || ![_shaarTabWindows[tabID] isEqualToString:windowID] ||
      [_shaarTabProfiles[tabID] caseInsensitiveCompare:profileID] != NSOrderedSame) return nullptr;
  if (!_shaarWindows[windowID].pointerValue) return nullptr;
  return (shaar_tab *)_shaarTabs[tabID].pointerValue;
}

- (BOOL)printTabID:(NSString *)tabID windowID:(NSString *)windowID profileID:(NSString *)profileID {
  return [self printTabHandle:[self selectedTabHandleForID:tabID windowID:windowID
                                                 profileID:profileID]];
}

- (BOOL)printPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                contextID:(NSString *)contextID {
  return [self printTabHandle:[self selectedPrivateTabHandleForID:tabID windowID:windowID
                                                        contextID:contextID]];
}

- (BOOL)printTabHandle:(shaar_tab *)tab {
  if (!_symbols.tab_print || !tab) return NO;
  shaar_error error = EmptyError();
  return _symbols.tab_print(tab, &error) == SHAAR_OK;
}

- (BOOL)supportsSavePage { return _symbols.tab_save_page != nullptr; }

- (BOOL)supportsSeparatePageWindow {
  return _symbols.abi_minor != nullptr && _symbols.abi_minor() >= kShaarPageVisibilityOwnerABIMinor;
}

- (BOOL)savePageTabID:(NSString *)tabID
             windowID:(NSString *)windowID
            profileID:(NSString *)profileID
                toURL:(NSURL *)fileURL
               format:(ARCSavePageFormat)format {
  return [self savePageTabHandle:[self selectedTabHandleForID:tabID windowID:windowID
                                                    profileID:profileID]
                           toURL:fileURL format:format];
}

- (BOOL)savePagePrivateTabID:(NSString *)tabID
                    windowID:(NSString *)windowID
                   contextID:(NSString *)contextID
                       toURL:(NSURL *)fileURL
                      format:(ARCSavePageFormat)format {
  return [self savePageTabHandle:[self selectedPrivateTabHandleForID:tabID windowID:windowID
                                                           contextID:contextID]
                           toURL:fileURL format:format];
}

- (BOOL)savePageTabHandle:(shaar_tab *)tab toURL:(NSURL *)fileURL
                   format:(ARCSavePageFormat)format {
  if (!_symbols.tab_save_page || !tab || !fileURL.isFileURL ||
      (format != ARCSavePageFormatHTMLOnly && format != ARCSavePageFormatSingleFile)) return NO;
  const char *path = fileURL.fileSystemRepresentation;
  if (!path) return NO;
  shaar_error error = EmptyError();
  return _symbols.tab_save_page(tab, shaar_bytes{path, strlen(path)},
                                static_cast<shaar_save_page_format>(format), &error) == SHAAR_OK;
}

- (BOOL)setLocalNetworkRefused:(BOOL)refused
                         tabID:(NSString *)tabID
                      windowID:(NSString *)windowID
                     profileID:(NSString *)profileID {
  shaar_tab *tab = [self tabHandleForID:tabID windowID:windowID profileID:profileID];
  if (!_symbols.tab_set_local_network_refused || !tab) return NO;
  shaar_error error = EmptyError();
  return _symbols.tab_set_local_network_refused(tab, refused ? 1 : 0, &error) == SHAAR_OK;
}

- (BOOL)loadAllowedLocalURL:(NSURL *)url
                      tabID:(NSString *)tabID
                   windowID:(NSString *)windowID
                  profileID:(NSString *)profileID {
  shaar_tab *tab = [self tabHandleForID:tabID windowID:windowID profileID:profileID];
  NSData *address = [url.absoluteString dataUsingEncoding:NSUTF8StringEncoding];
  if (!_symbols.tab_load_allowed_local_url || !tab || !address.length) return NO;
  shaar_error error = EmptyError();
  return _symbols.tab_load_allowed_local_url(
             tab, shaar_bytes{static_cast<const char *>(address.bytes), address.length},
             &error) == SHAAR_OK;
}

- (BOOL)nativeFullscreenExitSupported {
  return _symbols.abi_minor() >= 19;
}

- (BOOL)nativeGlobalExtensionsSupported {
  return _symbols.abi_minor() >= 20;
}

- (BOOL)automationSupported {
  return _symbols.abi_minor != nullptr && _symbols.abi_minor() >= kShaarAutomationABIMinor;
}

- (BOOL)exitFullscreenForTabID:(NSString *)tabID windowID:(NSString *)windowID
                    profileID:(NSString *)profileID {
  if (!NSThread.isMainThread || !_shaarEngine || _shaarQuitting ||
      ![_shaarTabWindows[tabID] isEqualToString:windowID] ||
      ![self shaarHasTabID:tabID profileID:profileID selected:YES]) return NO;
  if ([self nativeFullscreenExitSupported])
    return [self submitTabID:tabID operation:kShaarOpTabExitFullscreen
                    payload:@{@"schemaVersion": @1}];
  [self evaluateInTabID:tabID script:kShaarLegacyFullscreenExit completion:^(NSString *) {}];
  return YES;
}

- (void)clearActiveTabInWindowID:(NSString *)windowID {
  NSString *tabID = _shaarSelectedTabs[windowID];
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  shaar_tab *tab = (shaar_tab *)_shaarTabs[tabID].pointerValue;
  if (window && tab) {
    shaar_error error = EmptyError();
    _symbols.tab_view_detach(_shaarEngine, window, tab, &error);
    [_shaarClearedActiveTabs addObject:tabID];
  }
  [_shaarSelectedTabs removeObjectForKey:windowID];
}

- (void)clearActiveTab { [self clearActiveTabInWindowID:_shaarPrimaryWindowID]; }
- (void)activateProfileID:(NSString *)profileID {
  [self activateProfileID:profileID windowID:_shaarPrimaryWindowID];
}
- (void)activateProfileID:(NSString *)profileID windowID:(NSString *)windowID {
  NSString *canonicalID = ARCCanonicalProfileID(profileID);
  if (!canonicalID) return;
  [self shaarReconcileExtensionPopupForWindowID:windowID
                                  selectedTabID:nil
                                      profileID:profileID];
  [self submitWindowID:windowID profileID:profileID
             operation:SHAAR_OP_WINDOW_SET_ACTIVE_PROFILE
               payload:@{@"schemaVersion": @1, @"profileID": canonicalID}];
}

- (BOOL)placeTabIDs:(NSArray<NSString *> *)tabIDs pinnedIDs:(NSArray<NSString *> *)pinnedIDs
          profileID:(NSString *)profileID windowID:(NSString *)windowID {
  return [self submitWindowID:windowID profileID:profileID
                   operation:SHAAR_OP_WINDOW_PLACE_TABS
                     payload:@{@"schemaVersion": @1, @"tabIDs": tabIDs,
                               @"pinnedIDs": pinnedIDs}];
}

- (BOOL)placeTabIDs:(NSArray<NSString *> *)tabIDs pinnedIDs:(NSArray<NSString *> *)pinnedIDs
          profileID:(NSString *)profileID {
  return [self placeTabIDs:tabIDs pinnedIDs:pinnedIDs profileID:profileID
                 windowID:_shaarPrimaryWindowID];
}

- (void)closeTabID:(NSString *)tabID {
  shaar_tab *tab = (shaar_tab *)_shaarTabs[tabID].pointerValue;
  if (!tab) return;
  shaar_error error = EmptyError();
  _symbols.tab_close(tab, &error);
}

- (void)discardTabID:(NSString *)tabID { [self closeTabID:tabID]; }

- (BOOL)tabLifecycleSupported {
  // Operations 208-211 arrive with ABI minor 11. An older engine must not
  // discard or freeze, even if a submit would return unsupported.
  return _symbols.abi_minor && _symbols.abi_minor() >= 11;
}

- (void)probeTabLifecycleForTabID:(NSString *)tabID completion:(void (^)(BOOL))completion {
  if (![self tabLifecycleSupported]) {
    ShaarFinishOnMain(completion, NO);
    return;
  }
  [self submitTabID:tabID operation:kShaarOpTabLifecycleGet
            payload:@{@"schemaVersion": @1}
         completion:^(NSDictionary *reply, NSError *error) {
    const BOOL capable = ShaarLifecycleProbeCapable(reply, error);
    if (!capable) {
      os_log_error(ShaarLifecycleLog(), "Lifecycle probe failed (ABI %u)",
                   _symbols.abi_minor ? _symbols.abi_minor() : 0);
    }
    ShaarFinishOnMain(completion, capable);
  }];
}

- (void)sleepTabID:(NSString *)tabID reason:(NSString *)reason
        completion:(void (^)(BOOL))completion {
  if (![self tabLifecycleSupported]) {
    ShaarFinishOnMain(completion, NO);
    return;
  }
  NSString *discardReason = reason.length ? reason : @"proactive";
  os_log_info(ShaarLifecycleLog(), "Tab discard requested");
  [self submitTabID:tabID operation:kShaarOpTabDiscard
            payload:@{@"schemaVersion": @1, @"reason": discardReason}
         completion:^(NSDictionary *reply, NSError *error) {
    const BOOL accepted = ShaarLifecycleAccepted(reply, error, @[@"discarded"]);
    if (!accepted) {
      os_log_error(ShaarLifecycleLog(), "Tab discard refused");
    }
    ShaarFinishOnMain(completion, accepted);
  }];
}

- (void)wakeTabID:(NSString *)tabID completion:(void (^)(BOOL))completion {
  if (![self tabLifecycleSupported]) {
    ShaarFinishOnMain(completion, NO);
    return;
  }
  [self submitTabID:tabID operation:kShaarOpTabWake payload:@{@"schemaVersion": @1}
         completion:^(NSDictionary *reply, NSError *error) {
    ShaarFinishOnMain(completion, ShaarLifecycleAccepted(reply, error, @[@"active"]));
  }];
}

- (void)freezeTabID:(NSString *)tabID completion:(void (^)(BOOL))completion {
  if (![self tabLifecycleSupported]) {
    ShaarFinishOnMain(completion, NO);
    return;
  }
  [self submitTabID:tabID operation:kShaarOpTabFreeze payload:@{@"schemaVersion": @1}
         completion:^(NSDictionary *reply, NSError *error) {
    ShaarFinishOnMain(completion, ShaarLifecycleAccepted(reply, error, @[@"frozen", @"discarded"]));
  }];
}

- (void)reportUnansweredOperation:(shaar_operation)operation code:(shaar_error_code)code
                          message:(shaar_bytes)message {
  if (code == SHAAR_OK) return;
  os_log_error(ShaarRequestLog(), "Shaar operation %{public}u failed with code %{public}d: %{public}@",
               (unsigned)operation, (int)code, String(message));
  if (!self.onRequestFailure) return;
  void (^report)(NSInteger, NSInteger) = self.onRequestFailure;
  if (NSThread.isMainThread) report(operation, code);
  else dispatch_async(dispatch_get_main_queue(), ^{ report(operation, code); });
}

- (uintptr_t)unansweredReplyTokenForOperation:(shaar_operation)operation {
  __weak ARCShaarRuntime *weakSelf = self;
  return ARCShaarRepliesInternal::ShaarReplies().Insert(^(const shaar_result *result) {
    // Teardown drains pending replies with no result; that is not an engine failure.
    if (!result) return;
    [weakSelf reportUnansweredOperation:operation
                                   code:ARCShaarRepliesInternal::ShaarResultCode(result)
                                message:ARCShaarRepliesInternal::ShaarResultReadable(result)
                                            ? result->error.message : shaar_bytes{}];
  });
}

// The one submit path for this runtime's own handles. A request with no reply handler still
// reaches the engine, and its failure, synchronous or in the reply, is reported (#3849). A
// synchronous rejection returns the engine's status and never calls `reply`.
- (shaar_error_code)submitScope:(shaar_scope)scope window:(shaar_window *)window
                            tab:(shaar_tab *)tab operation:(shaar_operation)operation
                           json:(NSData *)json
                          reply:(ARCShaarRepliesInternal::ShaarReplyHandler)reply
                          error:(shaar_error *)error {
  const uintptr_t token = reply ? ARCShaarRepliesInternal::ShaarReplies().Insert(reply)
                                : [self unansweredReplyTokenForOperation:operation];
  const shaar_error_code status = _symbols.submit(
      _shaarEngine, scope, window, tab, operation,
      {(const char *)json.bytes, json.length}, _nextRequestID++,
      ARCShaarRepliesInternal::ShaarReplyCallback, reinterpret_cast<void *>(token), error);
  if (status == SHAAR_OK) return SHAAR_OK;
  ARCShaarRepliesInternal::ShaarReplies().Take(token);
  if (!reply) [self reportUnansweredOperation:operation code:status message:error->message];
  return status;
}

- (BOOL)submitTabID:(NSString *)tabID operation:(shaar_operation)operation
            payload:(NSDictionary *)payload {
  NSString *windowID = _shaarTabWindows[tabID];
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  shaar_tab *tab = (shaar_tab *)_shaarTabs[tabID].pointerValue;
  shaar_profile *profile = (shaar_profile *)_shaarProfiles[_shaarTabProfiles[tabID]].pointerValue;
  if (!window || !tab || !profile || !_shaarEngine) return NO;
  NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
  if (!json) return NO;
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = profile;
  shaar_error error = EmptyError();
  return [self submitScope:scope window:window tab:tab operation:operation json:json
                     reply:nil error:&error] == SHAAR_OK;
}

- (void)submitTabID:(NSString *)tabID operation:(shaar_operation)operation
            payload:(NSDictionary *)payload
         completion:(void (^)(NSDictionary *, NSError *))completion {
  NSString *windowID = _shaarTabWindows[tabID];
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  shaar_tab *tab = (shaar_tab *)_shaarTabs[tabID].pointerValue;
  shaar_profile *profile = (shaar_profile *)_shaarProfiles[_shaarTabProfiles[tabID]].pointerValue;
  NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
  if (!window || !tab || !profile || !json || !_shaarEngine) {
    if (completion) completion(nil, ShaarError(@"Shaar tab operation is unavailable."));
    return;
  }
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = profile;
  ARCShaarRepliesInternal::ShaarReplyHandler reply = nil;
  if (completion) reply = ^(const shaar_result *result) {
    NSError *failure = ShaarResultError(result, @"Shaar tab operation failed.");
    if (failure) { completion(nil, failure); return; }
    NSDictionary *value = ARCShaarRepliesInternal::ShaarPayloadObject(result);
    completion(value, value ? nil : ShaarError(@"Shaar returned an invalid tab response."));
  };
  shaar_error error = EmptyError();
  shaar_error_code status = [self submitScope:scope window:window tab:tab operation:operation
                                         json:json reply:reply error:&error];
  if (status != SHAAR_OK && completion)
    completion(nil, ShaarStatusError(@"Shaar rejected the tab operation.", status));
}

- (void)submitProfileID:(NSString *)profileID operation:(shaar_operation)operation
                payload:(NSDictionary *)payload
             completion:(void (^)(NSDictionary *, NSError *))completion {
  shaar_profile *profile = (shaar_profile *)_shaarProfiles[profileID].pointerValue;
  NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
  if (!profile || !json || !_shaarEngine) {
    if (completion) completion(nil, ShaarError(@"Shaar profile operation is unavailable."));
    return;
  }
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = profile;
  ARCShaarRepliesInternal::ShaarReplyHandler reply = nil;
  if (completion) reply = ^(const shaar_result *result) {
    NSError *failure = ShaarResultError(result, @"Shaar profile operation failed.");
    if (operation == SHAAR_OP_BOOKMARK_TREE && ARCShaarRepliesInternal::ShaarResultReadable(result) &&
        result->payload_json.data && result->payload_json.size) {
      // The ABI owns the bytes only until this callback returns.
      NSData *bytes = [NSData dataWithBytes:result->payload_json.data length:result->payload_json.size];
      dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        id object = [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil];
        NSDictionary *tree = [object isKindOfClass:NSDictionary.class] ? object : nil;
        NSError *error = failure;
        if (failure && [tree[@"tooLarge"] isEqual:@YES]) {
          error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadTooLargeError userInfo:nil];
        } else if (!error && !tree) {
          error = ShaarError(@"Shaar returned an invalid profile response.");
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(error ? nil : tree, error); });
      });
      return;
    }
    if (failure) { completion(nil, failure); return; }
    NSDictionary *value = ARCShaarRepliesInternal::ShaarPayloadObject(result);
    completion(value, value ? nil : ShaarError(@"Shaar returned an invalid profile response."));
  };
  shaar_error error = EmptyError();
  shaar_error_code status = [self submitScope:scope window:nullptr tab:nullptr operation:operation
                                         json:json reply:reply error:&error];
  if (status != SHAAR_OK && completion)
    completion(nil, ShaarStatusError(@"Shaar rejected the profile operation.", status));
}

- (BOOL)submitWindowID:(NSString *)windowID profileID:(NSString *)profileID
             operation:(shaar_operation)operation payload:(NSDictionary *)payload {
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  shaar_profile *profile = (shaar_profile *)_shaarProfiles[profileID].pointerValue;
  if (!window || !profile || !_shaarEngine) return NO;
  NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
  if (!json) return NO;
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = profile;
  shaar_error error = EmptyError();
  return [self submitScope:scope window:window tab:nullptr operation:operation json:json
                     reply:nil error:&error] == SHAAR_OK;
}

- (BOOL)navigateTabID:(NSString *)tabID profileID:(NSString *)profileID
             windowID:(NSString *)windowID url:(NSString *)url {
  if (![_shaarTabProfiles[tabID] isEqualToString:profileID] ||
      ![_shaarTabWindows[tabID] isEqualToString:windowID]) return NO;
  return [self submitTabID:tabID operation:SHAAR_OP_TAB_NAVIGATE
                  payload:@{@"schemaVersion": @1, @"url": url,
                            @"userInitiated": @YES}];
}

- (void)goBackInTabID:(NSString *)tabID {
  [self submitTabID:tabID operation:SHAAR_OP_TAB_GO
            payload:@{@"schemaVersion": @1, @"direction": @"back"}];
}
- (void)goForwardInTabID:(NSString *)tabID {
  [self submitTabID:tabID operation:SHAAR_OP_TAB_GO
            payload:@{@"schemaVersion": @1, @"direction": @"forward"}];
}
- (BOOL)stopTabID:(NSString *)tabID profileID:(NSString *)profileID {
  if (![_shaarTabProfiles[tabID] isEqualToString:profileID] ||
      [_shaarClearedActiveTabs containsObject:tabID]) return NO;
  return [self submitTabID:tabID operation:SHAAR_OP_TAB_STOP
                  payload:@{@"schemaVersion": @1}];
}
- (void)reloadTabID:(NSString *)tabID {
  [self reloadTabID:tabID profileID:_shaarTabProfiles[tabID] mode:ARCPageReloadModeNormal];
}
- (BOOL)reloadTabID:(NSString *)tabID profileID:(NSString *)profileID {
  return [self reloadTabID:tabID profileID:profileID mode:ARCPageReloadModeNormal];
}
- (BOOL)reloadTabID:(NSString *)tabID profileID:(NSString *)profileID
                mode:(ARCPageReloadMode)mode {
  if (![_shaarTabProfiles[tabID] isEqualToString:profileID] ||
      [_shaarClearedActiveTabs containsObject:tabID] ||
      mode == ARCPageReloadModeNewRenderer) return NO;
  return [self submitTabID:tabID operation:SHAAR_OP_TAB_RELOAD
                  payload:@{@"schemaVersion": @1,
                            @"mode": mode == ARCPageReloadModeBypassingCache ?
                                @"bypass_cache" : @"normal"}];
}

- (NSImage *)faviconForTabID:(NSString *)tabID profileID:(NSString *)profileID
                    windowID:(NSString *)windowID {
  if (!_shaarEngine || ![_shaarTabProfiles[tabID] isEqualToString:profileID] ||
      ![_shaarTabWindows[tabID] isEqualToString:windowID]) return nil;
  shaar_profile *profile = (shaar_profile *)_shaarProfiles[profileID].pointerValue;
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  shaar_tab *tab = (shaar_tab *)_shaarTabs[tabID].pointerValue;
  if (!profile || !window || !tab) return nil;
  shaar_scope scope = {.size = sizeof(scope), .profile = profile};
  shaar_bytes png = {};
  shaar_error error = EmptyError();
  if (_symbols.tab_favicon_png(_shaarEngine, scope, window, tab, &png, &error) != SHAAR_OK ||
      !png.data || !png.size) return nil;
  return [[NSImage alloc] initWithData:[NSData dataWithBytes:png.data length:png.size]];
}

- (int)chromeWindowIDForProfileID:(NSString *)profileID windowID:(NSString *)windowID {
  if (!_shaarEngine || !_symbols.window_chrome_id) return -1;
  shaar_profile *profile = (shaar_profile *)_shaarProfiles[profileID].pointerValue;
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  if (!profile || !window) return -1;
  int32_t chromeID = -1;
  shaar_error error = EmptyError();
  const shaar_error_code status = _symbols.window_chrome_id(
      _shaarEngine, profile, window, &chromeID, &error);
  return status == SHAAR_OK ? chromeID : -1;
}

- (int)nativeTabIDForID:(NSString *)tabID {
  return -1;  // Chromium's integer tab ids are not part of the Shaar ABI.
}

- (void)resolveExternalAppRequestID:(NSString *)requestID accepted:(BOOL)accepted {
  if (!_shaarExternalAppReply || ![_shaarExternalAppRequests[requestID] isKindOfClass:NSString.class])
    return;
  [_shaarExternalAppRequests removeObjectForKey:requestID];
  if (requestID.UTF8String) _shaarExternalAppReply(requestID.UTF8String, accepted ? 1 : 0);
}

- (BOOL)findInTabID:(NSString *)tabID profileID:(NSString *)profileID
         requestID:(NSString *)requestID text:(NSString *)text forward:(BOOL)forward {
  NSString *windowID = _shaarTabWindows[tabID];
  if (!text.length || ![[NSUUID alloc] initWithUUIDString:requestID] ||
      ![_shaarTabProfiles[tabID] isEqualToString:profileID] ||
      ![_shaarSelectedTabs[windowID] isEqualToString:tabID]) return NO;
  NSString *previous = _shaarFindRequests[tabID];
  if (previous) [_shaarFindTokens removeObjectForKey:previous];
  NSString *nativeID = [NSString stringWithFormat:@"%llu", _nextRequestID];
  _shaarFindTokens[nativeID] = requestID;
  _shaarFindRequests[tabID] = nativeID;
  BOOL accepted = [self submitTabID:tabID operation:SHAAR_OP_TAB_FIND
                           payload:@{@"schemaVersion": @1, @"query": text,
                                     @"forward": @(forward)}];
  if (!accepted) {
    [_shaarFindTokens removeObjectForKey:nativeID];
    [_shaarFindRequests removeObjectForKey:tabID];
  }
  return accepted;
}

- (BOOL)performPageZoomAction:(NSString *)action tabID:(NSString *)tabID
                     profileID:(NSString *)profileID {
  NSString *windowID = _shaarTabWindows[tabID];
  if (![@[@"in", @"out", @"reset"] containsObject:action] ||
      ![_shaarTabProfiles[tabID] isEqualToString:profileID] ||
      ![_shaarSelectedTabs[windowID] isEqualToString:tabID]) return NO;
  return [self submitTabID:tabID operation:SHAAR_OP_TAB_ZOOM
                   payload:@{@"schemaVersion": @1, @"action": action}];
}

- (void)stopFindingInTabID:(NSString *)tabID {
  NSString *nativeID = _shaarFindRequests[tabID];
  if (!nativeID) return;
  [_shaarFindRequests removeObjectForKey:tabID];
  [_shaarFindTokens removeObjectForKey:nativeID];
  if (_shaarTabs[tabID])
    [self submitTabID:tabID operation:SHAAR_OP_TAB_STOP_FIND
              payload:@{@"schemaVersion": @1, @"selection": @"keep"}];
}

- (void)evaluateInTabID:(NSString *)tabID script:(NSString *)script
            completion:(void (^)(NSString *))completion {
  NSString *profileID = _shaarTabProfiles[tabID];
  NSString *windowID = _shaarTabWindows[tabID];
  if (!script.length || ![self shaarDevToolsOwnsTabID:tabID profileID:profileID
                                           windowID:windowID]) {
    completion(nil);
    return;
  }
  [self shaarDevToolsCall:@"Runtime.evaluate"
                  params:@{@"expression": script, @"returnByValue": @YES}
              capability:SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER tabID:tabID
               profileID:profileID windowID:windowID
              completion:^(NSDictionary *result, NSError *error) {
    NSDictionary *remote = [result[@"result"] isKindOfClass:NSDictionary.class]
                             ? result[@"result"] : nil;
    id value = remote[@"value"];
    if (error || result[@"exceptionDetails"] || !value) {
      completion(nil);
      return;
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:value
                                               options:NSJSONWritingFragmentsAllowed error:nil];
    completion(json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : nil);
  }];
}

- (void)bookmarksForProfileID:(NSString *)profileID
                  completion:(void (^)(NSDictionary *, NSError *))completion {
  [self submitProfileID:profileID operation:SHAAR_OP_BOOKMARK_TREE
                payload:@{@"schemaVersion": @1}
             completion:^(NSDictionary *result, NSError *error) {
    if (error || ![result[@"bar"] isKindOfClass:NSDictionary.class] ||
        ![result[@"other"] isKindOfClass:NSDictionary.class]) {
      completion(nil, error ?: ShaarError(@"Invalid Shaar bookmark tree."));
      return;
    }
    completion(result, nil);
  }];
}

- (void)applyBookmarkOperation:(NSDictionary *)operation profileID:(NSString *)profileID
                    completion:(void (^)(NSError *))completion {
  if (![operation isKindOfClass:NSDictionary.class]) {
    completion(ShaarError(@"Invalid Shaar bookmark action."));
    return;
  }
  [self submitProfileID:profileID operation:SHAAR_OP_BOOKMARK_APPLY
                payload:@{@"schemaVersion": @1, @"ops": @[operation]}
             completion:^(NSDictionary *result, NSError *error) {
    NSArray *invalid = result[@"invalid"];
    BOOL confirmed = [result[@"applied"] isEqual:@1] &&
                     [result[@"skipped"] isEqual:@0] &&
                     [invalid isKindOfClass:NSArray.class] && !invalid.count;
    if (error) { completion(error); return; }
    completion(confirmed ? nil : ShaarError(@"Shaar did not confirm the bookmark action."));
  }];
}

- (void)historyForProfileID:(NSString *)profileID limit:(NSInteger)limit
                 completion:(void (^)(NSArray<NSDictionary *> *, NSError *))completion {
  [self historyForProfileID:profileID matching:nil limit:limit completion:completion];
}

- (void)historyForProfileID:(NSString *)profileID matching:(NSString *)search limit:(NSInteger)limit
                 completion:(void (^)(NSArray<NSDictionary *> *, NSError *))completion {
  if (limit < 1 || limit > 5000) {
    completion(nil, ShaarError(@"Invalid Shaar history limit."));
    return;
  }
  // The engine rejects queries that fill its maxUrls * maxVisitsPerUrl bound.
  // Preserve the caller's URL limit and leave bounded room for repeated visits.
  NSInteger visitsPerURL = HistoryQueryVisitsPerURL(limit);
  NSMutableDictionary *payload = [@{@"schemaVersion": @1, @"maxUrls": @(limit),
                                    @"maxVisitsPerUrl": @(visitsPerURL)} mutableCopy];
  if (search.length) payload[@"search"] = search;
  [self submitProfileID:profileID operation:SHAAR_OP_HISTORY_QUERY payload:payload
             completion:^(NSDictionary *result, NSError *error) {
    NSArray *entries = result[@"entries"];
    if (error || ![entries isKindOfClass:NSArray.class]) {
      completion(nil, error ?: ShaarError(@"Invalid Shaar history response."));
      return;
    }
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray arrayWithCapacity:entries.count];
    for (id entry in entries) {
      if ((NSInteger)rows.count >= limit) break;
      if (![entry isKindOfClass:NSDictionary.class] ||
          ![entry[@"url"] isKindOfClass:NSString.class] ||
          ![entry[@"title"] isKindOfClass:NSString.class] ||
          ![entry[@"visitCount"] isKindOfClass:NSNumber.class] ||
          ![entry[@"visits"] isKindOfClass:NSArray.class]) {
        completion(nil, ShaarError(@"Invalid Shaar history entry."));
        return;
      }
      NSArray *visits = entry[@"visits"];
      NSArray *latestVisit = visits.count ? @[visits.firstObject] : @[];
      [rows addObject:@{@"u": entry[@"url"], @"t": entry[@"title"],
                        @"n": entry[@"visitCount"], @"v": latestVisit}];
    }
    completion(rows, nil);
  }];
}

- (void)deleteHistoryURL:(NSString *)url profileID:(NSString *)profileID
              completion:(void (^)(NSError *))completion {
  if (!url.length) {
    completion(ShaarError(@"Invalid Shaar history address."));
    return;
  }
  [self deleteHistory:@{@"urls": @[url]} confirmedBy:@"deleted" profileID:profileID completion:completion];
}

- (BOOL)clearsWholeHistory {
  return _symbols.abi_minor != nullptr && _symbols.abi_minor() >= kShaarHistoryClearABIMinor;
}

- (BOOL)answersDataClearing {
  return _symbols.abi_minor != nullptr && _symbols.abi_minor() >= kShaarDataClearingAnswerABIMinor;
}

- (void)clearHistoryForProfileID:(NSString *)profileID completion:(void (^)(NSError *))completion {
  [self deleteHistory:@{@"all": @YES} confirmedBy:@"all" profileID:profileID completion:completion];
}

- (BOOL)clearsRecentHistory {
  return _symbols.abi_minor != nullptr && _symbols.abi_minor() >= kShaarHistoryTimesABIMinor;
}

- (void)clearHistoryForProfileID:(NSString *)profileID since:(NSDate *)start
                      completion:(void (^)(NSError *))completion {
  [self deleteHistory:@{@"from": ShaarMilliseconds(start)} confirmedBy:@"between" profileID:profileID completion:completion];
}

- (BOOL)knowsHistoryByDay {
  return _symbols.abi_minor != nullptr && _symbols.abi_minor() >= kShaarHistoryCountABIMinor;
}

- (void)historyDaysForProfileID:(NSString *)profileID question:(NSDictionary<NSString *, id> *)question
                     completion:(void (^)(NSDictionary<NSString *, id> *, NSError *))completion {
  [self askHistory:kShaarOpHistoryDays question:question profileID:profileID completion:completion];
}

- (void)countHistoryDaysForProfileID:(NSString *)profileID question:(NSDictionary<NSString *, id> *)question
                          completion:(void (^)(NSDictionary<NSString *, id> *, NSError *))completion {
  [self askHistory:kShaarOpHistoryCountDays question:question profileID:profileID completion:completion];
}

- (void)askHistory:(shaar_operation)operation question:(NSDictionary<NSString *, id> *)question
         profileID:(NSString *)profileID
        completion:(void (^)(NSDictionary<NSString *, id> *, NSError *))completion {
  NSMutableDictionary *payload = [@{@"schemaVersion": @1} mutableCopy];
  [payload addEntriesFromDictionary:question];
  [self submitProfileID:profileID operation:operation payload:payload
             completion:^(NSDictionary *answer, NSError *error) {
    const BOOL stopped = [error.domain isEqualToString:@"org.arcusis.shaar.engine"] && error.code == SHAAR_CANCELLED;
    completion(answer, stopped ? [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil] : error);
  }];
}

- (void)deleteHistoryForProfileID:(NSString *)profileID from:(NSDate *)start to:(NSDate *)end
                       completion:(void (^)(NSError *))completion {
  NSDictionary *times = @{@"from": ShaarMilliseconds(start), @"to": ShaarMilliseconds(end)};
  [self deleteHistory:times confirmedBy:@"between" profileID:profileID completion:completion];
}

- (void)deleteHistoryForProfileID:(NSString *)profileID website:(NSString *)website
                       completion:(void (^)(NSError *))completion {
  [self deleteHistory:@{@"website": website} confirmedBy:@"website" profileID:profileID completion:completion];
}

- (void)deleteHistory:(NSDictionary *)what confirmedBy:(NSString *)key profileID:(NSString *)profileID
           completion:(void (^)(NSError *))completion {
  NSMutableDictionary *payload = [@{@"schemaVersion": @1} mutableCopy];
  [payload addEntriesFromDictionary:what];
  [self submitProfileID:profileID operation:SHAAR_OP_HISTORY_DELETE payload:payload
             completion:^(NSDictionary *result, NSError *error) {
    if (error) { completion(error); return; }
    // The engine repeats what it was asked to delete: "all" or the website. Otherwise it answers with a count or yes.
    id asked = what[key], answer = result[key];
    if (asked ? ![answer isEqual:asked] : ![answer isKindOfClass:NSNumber.class]) {
      completion(ShaarError(@"Shaar did not confirm history deletion."));
      return;
    }
    if (self.onLibraryChanged) self.onLibraryChanged(profileID, @"history");
    completion(nil);
  }];
}

- (BOOL)keepsHistoryForChosenTime {
  return _symbols.abi_minor != nullptr && _symbols.abi_minor() >= kShaarHistoryTimesABIMinor;
}

- (void)keepHistoryForDays:(NSInteger)days completion:(void (^)(NSError *))completion {
  if (!self.keepsHistoryForChosenTime || days < 1) {
    completion(ShaarError(@"The engine cannot keep history for this time."));
    return;
  }
  _shaarHistoryDays = days;
  dispatch_group_t answers = dispatch_group_create();
  __block NSError *failure = nil;
  for (NSString *profileID in _shaarProfiles.allKeys) {
    dispatch_group_enter(answers);
    [self keepHistoryOfProfileID:profileID completion:^(NSDictionary *result, NSError *error) {
      failure = failure ?: error;
      dispatch_group_leave(answers);
    }];
  }
  dispatch_group_notify(answers, dispatch_get_main_queue(), ^{ completion(failure); });
}

- (void)keepHistoryOfProfileID:(NSString *)profileID
                    completion:(void (^)(NSDictionary *, NSError *))completion {
  if (!_shaarHistoryDays) return;
  [self submitProfileID:profileID operation:kShaarOpHistoryKeep
                payload:@{@"schemaVersion": @1, @"days": @(_shaarHistoryDays)}
             completion:completion];
}

- (void)importHistoryRows:(NSArray<NSDictionary *> *)rows source:(NSString *)source
                profileID:(NSString *)profileID completion:(void (^)(NSError *))completion {
  if (![@[@"safari", @"chrome", @"arc", @"firefox"] containsObject:source] ||
      !rows.count || rows.count > 5000) {
    completion(ShaarError(@"Unsupported Shaar history import."));
    return;
  }
  NSMutableArray<NSDictionary *> *pages = [NSMutableArray arrayWithCapacity:rows.count];
  for (NSDictionary *row in rows) {
    if (![row isKindOfClass:NSDictionary.class] ||
        ![row[@"u"] isKindOfClass:NSString.class] ||
        ![row[@"t"] isKindOfClass:NSString.class] ||
        ![row[@"v"] isKindOfClass:NSArray.class]) {
      completion(ShaarError(@"Invalid Shaar history import row."));
      return;
    }
    [pages addObject:@{@"url": row[@"u"], @"title": row[@"t"],
                       @"visits": row[@"v"]}];
  }
  [self submitProfileID:profileID operation:SHAAR_OP_HISTORY_INSERT
                payload:@{@"schemaVersion": @1, @"source": source, @"pages": pages}
             completion:^(NSDictionary *result, NSError *error) {
    NSArray *rejected = result[@"rejected"];
    BOOL confirmed = [result[@"accepted"] isEqual:@(rows.count)] &&
                     [rejected isKindOfClass:NSArray.class] && !rejected.count;
    if (error) { completion(error); return; }
    if (!confirmed) {
      completion(ShaarError(@"Shaar did not import every history row."));
      return;
    }
    if (self.onLibraryChanged) self.onLibraryChanged(profileID, @"history");
    completion(nil);
  }];
}

- (BOOL)shaarSubmitExtensionOperation:(shaar_operation)operation
                           profileID:(NSString *)profileID tabID:(NSString *)tabID
                  allowsProfileOnly:(BOOL)allowsProfileOnly
                             payload:(NSDictionary *)payload
                          completion:(void (^)(NSString *, shaar_error_code))completion {
  return [self shaarSubmitExtensionOperation:operation profileID:profileID tabID:tabID
                         allowsProfileOnly:allowsProfileOnly payload:payload
                                  completion:completion syncCode:NULL];
}

- (BOOL)shaarSubmitExtensionOperation:(shaar_operation)operation
                           profileID:(NSString *)profileID tabID:(NSString *)tabID
                             payload:(NSDictionary *)payload
                          completion:(void (^)(NSString *, shaar_error_code))completion
                            syncCode:(shaar_error_code *)syncCode {
  return [self shaarSubmitExtensionOperation:operation profileID:profileID tabID:tabID
                         allowsProfileOnly:NO payload:payload completion:completion
                                  syncCode:syncCode];
}

- (BOOL)shaarSubmitExtensionOperation:(shaar_operation)operation
                           profileID:(NSString *)profileID tabID:(NSString *)tabID
                  allowsProfileOnly:(BOOL)allowsProfileOnly
                             payload:(NSDictionary *)payload
                          completion:(void (^)(NSString *, shaar_error_code))completion
                            syncCode:(shaar_error_code *)syncCode {
  shaar_profile *profile = (shaar_profile *)_shaarProfiles[profileID].pointerValue;
  NSString *windowID = tabID ? _shaarTabWindows[tabID] : _shaarPrimaryWindowID;
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  shaar_tab *tab = tabID ? (shaar_tab *)_shaarTabs[tabID].pointerValue : nullptr;
  const BOOL profileOnly = allowsProfileOnly && !tabID;
  if (!_shaarEngine || !profile || (!profileOnly && !window) || (tabID && (!tab ||
      ![_shaarTabProfiles[tabID] isEqualToString:profileID]))) {
    if (syncCode) *syncCode = SHAAR_NOT_READY;
    return NO;
  }
  NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
  if (!json) {
    if (syncCode) *syncCode = SHAAR_INVALID_ARGUMENT;
    return NO;
  }
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = profile;
  ARCShaarRepliesInternal::ShaarReplyHandler reply = nil;
  if (completion) reply = ^(const shaar_result *result) {
    completion(ARCShaarRepliesInternal::ShaarResultReadable(result)
                   ? String(result->payload_json) : nil,
               ARCShaarRepliesInternal::ShaarResultCode(result));
  };
  shaar_error error = EmptyError();
  shaar_error_code status = [self submitScope:scope window:window tab:tab operation:operation
                                         json:json reply:reply error:&error];
  if (status == SHAAR_OK) return YES;
  if (syncCode) *syncCode = status;
  return NO;
}

- (BOOL)shaarOwnsSelectedTabID:(NSString *)tabID profileID:(NSString *)profileID {
  NSString *windowID = _shaarTabWindows[tabID];
  return windowID && [_shaarTabProfiles[tabID] isEqualToString:profileID] &&
         [_shaarSelectedTabs[windowID] isEqualToString:tabID];
}

- (NSString *)shaarProfileIDForTabID:(NSString *)tabID {
  return _shaarTabProfiles[tabID];
}

- (NSString *)shaarWindowIDForTabID:(NSString *)tabID {
  return _shaarTabWindows[tabID];
}

- (NSURL *)shaarProfileDirectoryForID:(NSString *)profileID {
  NSString *canonical = ARCCanonicalProfileID(profileID);
  if (!canonical || !_shaarUserDataDirectory) return nil;
  NSString *directoryName = [@"Profile " stringByAppendingString:canonical.lowercaseString];
  return [_shaarUserDataDirectory URLByAppendingPathComponent:directoryName
                                                 isDirectory:YES];
}

- (NSView *)shaarExtensionPopupViewForID:(NSString *)popupID
                                 windowID:(NSString *)windowID {
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  if (!_shaarEngine || !window || !popupID.length) return nil;
  auto popupView = _shaarLibrary ? reinterpret_cast<decltype(&shaar_extension_popup_view)>(
      dlsym(_shaarLibrary, "shaar_extension_popup_view")) : nullptr;
  return popupView ? (__bridge NSView *)popupView(_shaarEngine, window, Bytes(popupID)) : nil;
}

- (nullable NSString *)shaarSelectedTabIDForWindowID:(NSString *)windowID
                                           profileID:(NSString *)profileID
                                      excludingTabID:(NSString *)excludedTabID {
  if (!windowID.length || !profileID.length) return nil;
  NSString *selected = _shaarSelectedTabs[windowID];
  if (selected.length && ![selected isEqualToString:excludedTabID] && _shaarTabs[selected] &&
      ARCProfileIDsMatch(_shaarTabProfiles[selected], profileID)) {
    return selected;
  }
  return nil;
}

- (BOOL)shaarHasRemainingTabInWindowID:(NSString *)windowID
                             profileID:(NSString *)profileID
                        excludingTabID:(NSString *)excludedTabID {
  if (!windowID.length || !profileID.length) return NO;
  for (NSString *candidate in _shaarTabs.allKeys) {
    if ([candidate isEqualToString:excludedTabID]) continue;
    if ([_shaarTabWindows[candidate] isEqualToString:windowID] &&
        ARCProfileIDsMatch(_shaarTabProfiles[candidate], profileID)) {
      return YES;
    }
  }
  return NO;
}

- (void)quit {
  [self quitWithOptions:0];
}

- (BOOL)quitWithoutBeforeUnloadPrompts {
  if (!_shaarEngine || !_symbols.request_quit_with_options ||
      _symbols.abi_minor() < kShaarQuitOptionsABIMinor)
    return NO;
  [self quitWithOptions:SHAAR_QUIT_SKIP_BEFORE_UNLOAD];
  return YES;
}

- (void)quitWithOptions:(uint32_t)options {
  if (!_shaarEngine) return;
  _shaarQuitting = YES;
  if (self.onQuitRequested) self.onQuitRequested();
  for (NSString *windowID in _shaarWindows.allKeys) {
    [self closeExtensionPopupForWindowID:windowID];
  }
  shaar_error error = EmptyError();
  shaar_error_code status = options
      ? _symbols.request_quit_with_options(_shaarEngine, options, &error)
      : _symbols.request_quit(_shaarEngine, &error);
  if (status != SHAAR_OK && status != SHAAR_SHUTTING_DOWN) {
    _shaarQuitting = NO;
    if (self.onQuitCancelled) self.onQuitCancelled();
    return;
  }
  if (!_shaarTesting) [self startQuitFailSafe];
}

- (void)startQuitFailSafe {
  _shaarQuitEndsTabs = NO;
  [self armQuitFailSafe];
}

/// The fail-safe measures only the time in which a quit makes no progress.
- (void)armQuitFailSafe {
  _shaarQuitFailSafeArmed = YES;
  const NSUInteger quitGeneration = ++_shaarQuitGeneration;
  __weak ARCShaarRuntime *weakSelf = self;
  [self after:[self quitDelay] run:^{ [weakSelf endQuitIfStalled:quitGeneration]; }];
}

/// Chromium asks every page before it ends the first tab, and reports none of that. A page that
/// hangs costs it about a second. Text that is lost is worse than a long wait for a stalled engine.
- (NSTimeInterval)quitDelay {
  const NSTimeInterval forOneEvent = 3.5, forOnePage = 1, atMost = 30;
  if (_shaarQuitEndsTabs) return forOneEvent;
  const NSUInteger pages = _shaarTabs.count + [ARCPrivateShaarState(self)[@"tabs"] count];
  return MIN(forOneEvent + pages * forOnePage, atMost);
}

- (void)tabEndedInQuit {
  if (!_shaarQuitting) return;
  _shaarQuitEndsTabs = YES;
  [self restartQuitFailSafe];
}

/// A tab can end by itself while Chromium still asks the others, as this question shows.
- (void)pageAsksToLeave:(NSString *)requestID {
  [_shaarBeforeUnloadRequests addObject:requestID];
  _shaarQuitEndsTabs = NO;
}

- (void)restartQuitFailSafe {
  if (_shaarQuitting && _shaarQuitFailSafeArmed) [self armQuitFailSafe];
}

- (void)stopQuitFailSafe {
  _shaarQuitFailSafeArmed = NO;
  _shaarQuitGeneration += 1;
}

- (void)after:(NSTimeInterval)delay run:(dispatch_block_t)check {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), check);
}

- (void)endQuitIfStalled:(NSUInteger)quitGeneration {
  if (!_shaarQuitting || !_shaarEngine || _shaarQuitGeneration != quitGeneration) return;
  // A page is asking whether to leave. The user's answer decides.
  if (_shaarBeforeUnloadRequests.count) return;
  [self endStalledQuit];
}

void ARCRunWithHardCap(
    NSTimeInterval timeoutSeconds, dispatch_block_t cleanup, dispatch_block_t onExit) {
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  __block _Atomic(bool) exited = false;
  dispatch_block_t exitOnce = ^{
    bool expected = false;
    if (__c11_atomic_compare_exchange_strong(&exited, &expected, true,
                                              __ATOMIC_ACQ_REL, __ATOMIC_RELAXED)) {
      onExit();
    }
  };
  int64_t timeoutNanos = (int64_t)(MAX(0.0, timeoutSeconds) * (double)NSEC_PER_SEC);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, timeoutNanos)) != 0) {
      exitOnce();
    }
  });
  cleanup();
  dispatch_semaphore_signal(done);
  exitOnce();
}

/// Chromium's shutdown stalls on an invisible modal or extension keep-alive. End at once, so
/// relaunching Shaar is never blocked. Release AppKit text input sessions (and any AutoFill panel)
/// before _exit(0) with a hard 200 ms cap so quit itself never hangs.
- (void)endStalledQuit {
  ARCRunWithHardCap(
      0.2,
      ^{
        for (NSWindow *window in [NSApp windows]) {
          [window endEditingFor:nil];
          if (window.firstResponder != window) {
            [window makeFirstResponder:nil];
          }
        }
        NSTextInputContext *context = [NSTextInputContext currentInputContext];
        [context discardMarkedText];
        [context deactivate];
        [NSApp updateWindows];
      },
      ^{
        _exit(0);
      });
}

- (void)resolveInstallRequestID:(NSString *)requestID accepted:(BOOL)accepted {
  NSDictionary *pending = _shaarInstallRequests[requestID];
  if (![pending isKindOfClass:NSDictionary.class]) {
    if (self.onNotice) {
      self.onNotice(ARCBridgeLocalizedString(
          @"Extension installation is unsupported by this Shaar engine."));
    }
    return;
  }
  [_shaarInstallRequests removeObjectForKey:requestID];
  NSString *profileID = pending[@"profileID"];
  NSString *tabID = pending[@"tabID"];
  BOOL submitted = [self shaarSubmitExtensionOperation:SHAAR_OP_EXTENSION_INSTALL_DECISION
      profileID:profileID tabID:tabID allowsProfileOnly:NO
      payload:@{@"schemaVersion": @1, @"consentRequestId": requestID, @"accepted": @(accepted)}
      completion:^(NSString *json, shaar_error_code code) {
        if (code == SHAAR_OK && accepted) {
          [self shaarForgetExtensionListForProfileID:profileID];
          return;
        }
        if (code != SHAAR_OK && self.onNotice) {
          self.onNotice(ARCBridgeLocalizedString(
              @"This Shaar engine cannot install extensions yet."));
        }
      }];
  if (!submitted && self.onNotice) {
    self.onNotice(ARCBridgeLocalizedString(@"This Shaar engine cannot install extensions yet."));
  }
}

- (void)cancelExtensionInstallRequestsForTabID:(NSString *)tabID {
  for (NSString *requestID in [_shaarInstallRequests allKeys]) {
    NSDictionary *pending = _shaarInstallRequests[requestID];
    if (![pending[@"tabID"] isEqualToString:tabID]) continue;
    [_shaarInstallRequests removeObjectForKey:requestID];
    [self shaarSubmitExtensionOperation:SHAAR_OP_EXTENSION_INSTALL_DECISION
        profileID:pending[@"profileID"] tabID:tabID allowsProfileOnly:NO
        payload:@{@"schemaVersion": @1, @"consentRequestId": requestID, @"accepted": @NO}
        completion:nil];
  }
}

/// Why this app cannot ask about an install request, or null when it can.
- (const char *)installRequestProblem:(NSDictionary *)payload profileID:(NSString *)profileID
                                tabID:(NSString *)tabID windowID:(NSString *)windowID {
  NSString *name = payload[@"name"];
  NSString *version = payload[@"version"];
  NSString *sourceURL = payload[@"sourceURL"];
  NSURL *page = [sourceURL isKindOfClass:NSString.class] ? [NSURL URLWithString:sourceURL] : nil;
  NSString *scheme = page.scheme.lowercaseString;
  if (![payload[@"schemaVersion"] isEqual:@1]) return "unsupported schema";
  if (![@[@"install", @"permissions", @"re-enable", @"repair"] containsObject:payload[@"type"]])
    return "unknown type";
  if (![self shaarExtensionIDIsAcceptable:payload[@"id"]]) return "invalid extension ID";
  if (![name isKindOfClass:NSString.class] || !name.length ||
      [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 1024) return "invalid name";
  if (![version isKindOfClass:NSString.class] || !version.length ||
      [version lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 128) return "invalid version";
  if (!page.host.length || ![@[@"http", @"https"] containsObject:scheme])
    return "invalid source page";
  if (![self shaarInstallList:payload[@"permissions"] maxCount:128 maxItem:8192] ||
      ![self shaarInstallList:payload[@"hostPermissions"] maxCount:128 maxItem:8192])
    return "invalid permissions";
  if (!_shaarTabs[tabID]) return "unknown tab";
  if (![profileID isEqualToString:_shaarTabProfiles[tabID]]) return "profile does not own the tab";
  if (![windowID isEqualToString:_shaarTabWindows[tabID]]) return "window does not own the tab";
  if (!self.onInstallRequest) return "no install handler";
  return nullptr;
}

- (void)receiveExtensionInstallEvent:(const shaar_event *)event
                             payload:(NSDictionary *)payload
                           profileID:(NSString *)profileID
                               tabID:(NSString *)tabID {
  NSString *windowID = String(event->window_id);
  NSString *requestID = payload[@"requestId"];
  BOOL identified = [requestID isKindOfClass:NSString.class] && requestID.length &&
      requestID.length <= 128;
  // A repeat of a request that is still being asked must not decline it.
  if (identified && _shaarInstallRequests[requestID]) return;
  const char *problem = identified
      ? [self installRequestProblem:payload profileID:profileID tabID:tabID windowID:windowID]
      : "invalid request ID";
  if (problem) {
    os_log_error(ShaarRequestLog(), "Extension install request %{public}@ dropped: %{public}s "
                 "(tab %{public}@, window %{public}@)", identified ? requestID : @"unknown",
                 problem, tabID, windowID);
    if (identified) [self declineUnroutedInstallRequestID:requestID profileID:profileID];
    if (self.onNotice) {
      self.onNotice(ARCBridgeLocalizedString(@"Couldn't start the installation. Try again."));
    }
    return;
  }
  _shaarInstallRequests[requestID] = @{@"profileID": profileID, @"tabID": tabID};
  NSMutableDictionary *request = [payload mutableCopy];
  request[@"profileID"] = profileID;
  request[@"tabID"] = tabID;
  request[@"windowID"] = windowID;
  self.onInstallRequest(request);
}

/// The engine ended a prompt before the app was asked, or before the user answered.
- (void)receiveExtensionInstallDeclined:(NSDictionary *)payload profileID:(NSString *)profileID
                                  tabID:(NSString *)tabID windowID:(NSString *)windowID {
  NSString *reason = payload[@"reason"];
  NSNumber *userGesture = payload[@"userGesture"];
  NSString *requestID = payload[@"requestId"];
  if (![payload[@"schemaVersion"] isEqual:@1] || ![reason isKindOfClass:NSString.class] ||
      ![userGesture isKindOfClass:NSNumber.class] ||
      (requestID && ![requestID isKindOfClass:NSString.class]) || !_shaarTabs[tabID] ||
      ![profileID isEqualToString:_shaarTabProfiles[tabID]] ||
      ![windowID isEqualToString:_shaarTabWindows[tabID]]) return;
  os_log_error(ShaarRequestLog(), "Extension install declined by the engine: %{public}@", reason);
  if (requestID) [_shaarInstallRequests removeObjectForKey:requestID];
  if (self.onInstallDeclined)
    self.onInstallDeclined(requestID, windowID, userGesture.boolValue);
}

/// The engine finds a declined request by ID and profile, so no tab is needed.
- (void)declineUnroutedInstallRequestID:(NSString *)requestID profileID:(NSString *)profileID {
  [self shaarSubmitExtensionOperation:SHAAR_OP_EXTENSION_INSTALL_DECISION
      profileID:profileID tabID:nil allowsProfileOnly:YES
      payload:@{@"schemaVersion": @1, @"consentRequestId": requestID, @"accepted": @NO}
      completion:nil];
}

- (BOOL)shaarExtensionIDIsAcceptable:(NSString *)extensionID {
  if (![extensionID isKindOfClass:NSString.class] || extensionID.length != 32) return NO;
  for (NSUInteger index = 0; index < extensionID.length; index++) {
    unichar character = [extensionID characterAtIndex:index];
    if (character < 'a' || character > 'p') return NO;
  }
  return YES;
}

- (BOOL)shaarInstallList:(id)value maxCount:(NSUInteger)maxCount maxItem:(NSUInteger)maxItem {
  if (!value) return YES;
  if (![value isKindOfClass:NSArray.class] || [(NSArray *)value count] > maxCount) return NO;
  for (id item in (NSArray *)value) {
    if (![item isKindOfClass:NSString.class] || ![(NSString *)item length]) return NO;
    if ([(NSString *)item lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > maxItem) return NO;
  }
  return YES;
}

- (void)resolveWebsiteMediaRequestID:(NSString *)requestID accepted:(BOOL)accepted {
  [self resolveWebsiteMediaRequestID:requestID accepted:accepted audioDeviceID:nil
                       videoDeviceID:nil];
}

- (void)resolveWebsiteMediaRequestID:(NSString *)requestID accepted:(BOOL)accepted
                       audioDeviceID:(NSString *)audioDeviceID
                       videoDeviceID:(NSString *)videoDeviceID {
  [self resolveWebsitePermissionRequestID:requestID decision:accepted ? @"allow" : @"dismiss"
                            audioDeviceID:audioDeviceID videoDeviceID:videoDeviceID];
}

- (void)resolveWebsitePermissionRequestID:(NSString *)requestID decision:(NSString *)decision
                            audioDeviceID:(NSString *)audioDeviceID
                            videoDeviceID:(NSString *)videoDeviceID {
  if (!_shaarMediaConsentAvailable) {
    if (self.onNotice) self.onNotice(@"Website media approval is unsupported by this Shaar engine.");
    return;
  }
  NSString *tabID = _shaarMediaRequests[requestID];
  if (!tabID) return;
  [_shaarMediaRequests removeObjectForKey:requestID];
  [self submitTabID:tabID operation:SHAAR_OP_MEDIA_PERMISSION_DECISION
            payload:ARCWebsitePermissionDecisionPayload(requestID, decision, audioDeviceID,
                                                        videoDeviceID,
                                                        self.websiteMediaDeviceChoiceSupported,
                                                        self.websitePermissionDecisionSupported)];
}

- (BOOL)questionsAreBoundToDocuments {
  return _symbols.abi_minor && _symbols.abi_minor() >= kShaarDocumentQuestionsABIMinor;
}

- (BOOL)websiteMediaDeviceChoiceSupported {
  return _shaarMediaConsentAvailable && _symbols.abi_minor() >= kShaarMediaDeviceChoiceABIMinor;
}

- (BOOL)websitePermissionDecisionSupported {
  return _shaarMediaConsentAvailable && _symbols.abi_minor() >= kShaarPermissionDecisionABIMinor;
}

- (BOOL)desktopCaptureField:(id)value maxLength:(NSUInteger)maxLength {
  if (![value isKindOfClass:NSString.class]) return NO;
  NSUInteger length = [(NSString *)value length];
  return length > 0 && length <= maxLength;
}

- (void)receiveDesktopCaptureDismissal:(NSDictionary *)payload tabID:(NSString *)tabID {
  if (!_shaarDesktopCaptureAvailable) return;
  NSString *requestID = [payload[@"id"] isKindOfClass:NSString.class]
      ? payload[@"id"] : payload[@"promptID"];
  if (![payload[@"schemaVersion"] isEqual:@1] ||
      ![requestID isKindOfClass:NSString.class] ||
      ![_shaarCaptureRequests[requestID] isEqualToString:tabID]) return;
  [_shaarCaptureRequests removeObjectForKey:requestID];
  if (self.onDesktopCaptureDismissed) self.onDesktopCaptureDismissed(requestID);
}

- (void)receiveDesktopCaptureRequest:(const shaar_event *)event
                             payload:(NSDictionary *)payload
                               tabID:(NSString *)tabID
                           profileID:(NSString *)profileID {
  if (!_shaarDesktopCaptureAvailable || event->session_id.size) return;
  NSString *windowID = String(event->window_id);
  NSString *requestID = [payload[@"id"] isKindOfClass:NSString.class]
      ? payload[@"id"] : payload[@"promptID"];
  BOOL ownsTab = _shaarTabs[tabID] &&
      [profileID isEqualToString:_shaarTabProfiles[tabID]] &&
      [windowID isEqualToString:_shaarTabWindows[tabID]];
  BOOL validPromptID = [requestID isKindOfClass:NSString.class] &&
      requestID.length <= 64 && [[NSUUID alloc] initWithUUIDString:requestID];
  if (!validPromptID) return;
  if (_shaarCaptureRequests[requestID]) return;
  if (!ownsTab) {
    // The event identity is untrusted here, but the registered tab mapping is
    // authoritative. Cancel a valid pending prompt through that mapping so a
    // malformed ownership tuple does not leave Chromium waiting for its timeout.
    if (_shaarTabs[tabID] && _shaarTabProfiles[tabID] && _shaarTabWindows[tabID]) {
      _shaarCaptureRequests[requestID] = tabID;
      [self resolveDesktopCaptureRequestID:requestID sourceID:nil];
    } else {
      [self cancelUnroutedCaptureRequestID:requestID profileID:profileID];
    }
    return;
  }
  if (![payload[@"schemaVersion"] isEqual:@1] ||
      ![self desktopCaptureField:payload[@"origin"] maxLength:2048] ||
      ![self desktopCaptureField:payload[@"pageURL"] maxLength:4096] ||
      ![self desktopCaptureField:payload[@"frameID"] maxLength:256] ||
      (payload[@"sourceTypes"] &&
       ![payload[@"sourceTypes"] isKindOfClass:NSArray.class])) {
    _shaarCaptureRequests[requestID] = tabID;
    [self resolveDesktopCaptureRequestID:requestID sourceID:nil];
    return;
  }
  _shaarCaptureRequests[requestID] = tabID;
  NSMutableDictionary *request = [payload mutableCopy];
  request[@"id"] = requestID;
  request[@"profileID"] = profileID;
  request[@"tabID"] = tabID;
  request[@"windowID"] = windowID;
  request[@"boundToDocument"] = @(self.questionsAreBoundToDocuments);
  if (self.onDesktopCaptureRequest) {
    self.onDesktopCaptureRequest(request);
  } else {
    [self resolveDesktopCaptureRequestID:requestID sourceID:nil];
  }
}

/// A request for a tab the bridge does not know has no tab handle to reply through. From ABI
/// minor 22 the engine cancels it by prompt ID in the requesting profile (#3849); older engines
/// end it at their two-minute expiry.
- (void)cancelUnroutedCaptureRequestID:(NSString *)requestID profileID:(NSString *)profileID {
  if (_symbols.abi_minor() < kShaarUnroutedCaptureCancelABIMinor || !profileID.length ||
      !_shaarProfiles[profileID]) {
    os_log_info(ShaarRequestLog(), "Screen-sharing request for an unknown tab left to expire");
    return;
  }
  // Without a completion, an engine refusal is logged and reported to onRequestFailure.
  [self submitProfileID:profileID operation:SHAAR_OP_MEDIA_CAPTURE_CANCEL
                payload:@{@"schemaVersion": @1, @"promptID": requestID}
             completion:nil];
}

- (void)resolveDeviceChooserRequestID:(NSString *)requestID optionID:(NSString *)optionID {
  if (!_shaarDeviceChooserAvailable) return;
  NSString *tabID = _shaarDeviceChooserRequests[requestID];
  if (!tabID) return;
  [_shaarDeviceChooserRequests removeObjectForKey:requestID];
  BOOL select = optionID.length > 0;
  NSMutableDictionary *payload = [@{
    @"schemaVersion": @1,
    @"id": requestID,
    @"action": select ? @"select" : @"cancel",
  } mutableCopy];
  if (select) payload[@"optionId"] = optionID;
  [self submitTabID:tabID operation:kShaarDeviceChooserDecision payload:payload];
}

- (void)receiveWebShareRequest:(const shaar_event *)event
                       payload:(NSDictionary *)payload
                         tabID:(NSString *)tabID
                     profileID:(NSString *)profileID {
  if (!_shaarWebShareAvailable || event->session_id.size) return;
  NSString *windowID = String(event->window_id);
  NSString *requestID = payload[@"id"];
  if (![requestID isKindOfClass:NSString.class] || requestID.length > 64 ||
      ![[NSUUID alloc] initWithUUIDString:requestID] ||
      _shaarShareRequests[requestID]) return;
  if (!_shaarTabs[tabID] ||
      ![profileID isEqualToString:_shaarTabProfiles[tabID]] ||
      ![windowID isEqualToString:_shaarTabWindows[tabID]]) {
    if (_shaarShareReply && requestID.UTF8String)
      _shaarShareReply(requestID.UTF8String, 0);
    return;
  }
  _shaarShareRequests[requestID] = tabID;
  id activationValue = payload[@"userActivated"];
  BOOL userActivated = [activationValue isKindOfClass:NSNumber.class] &&
      CFGetTypeID((__bridge CFTypeRef)activationValue) == CFBooleanGetTypeID() &&
      [activationValue boolValue];
  if (![payload[@"schemaVersion"] isEqual:@1] || !userActivated ||
      ![self desktopCaptureField:payload[@"origin"] maxLength:2048] ||
      ![self desktopCaptureField:payload[@"pageURL"] maxLength:4096] ||
      ![self desktopCaptureField:payload[@"frameID"] maxLength:256]) {
    [self resolveWebShareRequestID:requestID outcome:@"cancelled"];
    return;
  }
  NSMutableDictionary *request = [payload mutableCopy];
  request[@"profileID"] = profileID;
  request[@"tabID"] = tabID;
  request[@"windowID"] = windowID;
  if (self.onWebShareRequest) {
    self.onWebShareRequest(request);
  } else {
    [self resolveWebShareRequestID:requestID outcome:@"cancelled"];
  }
}

- (void)resolveWebShareRequestID:(NSString *)requestID outcome:(NSString *)outcome {
  if (!_shaarWebShareAvailable) return;
  NSString *tabID = _shaarShareRequests[requestID];
  if (!tabID) return;
  [_shaarShareRequests removeObjectForKey:requestID];
  if (!_shaarShareReply || !requestID.UTF8String) return;
  _shaarShareReply(requestID.UTF8String, [outcome isEqualToString:@"shared"] ? 1 : 0);
}

- (void)receivePrintRequest:(const shaar_event *)event
                    payload:(NSDictionary *)payload
                      tabID:(NSString *)tabID
                  profileID:(NSString *)profileID {
  if (!_shaarPrintAvailable) return;
  NSString *requestID = payload[@"id"];
  if (![requestID isKindOfClass:NSString.class] || requestID.length > 64 ||
      ![[NSUUID alloc] initWithUUIDString:requestID] || _shaarPrintRequests[requestID]) return;
  _shaarPrintRequests[requestID] = tabID ?: @"";
  NSString *windowID = String(event->window_id);
  if (event->session_id.size || ![payload[@"schemaVersion"] isEqual:@1] ||
      !_shaarTabs[tabID] ||
      ![profileID isEqualToString:_shaarTabProfiles[tabID]] ||
      ![windowID isEqualToString:_shaarTabWindows[tabID]] ||
      !ShaarUTF8Field(payload[@"pageURL"], 4096, YES) ||
      !ShaarUTF8Field(payload[@"origin"], 2048, YES) ||
      !ShaarUTF8Field(payload[@"frameID"], 256, YES) ||
      !ShaarUTF8Field(payload[@"title"], 2048, NO)) {
    [self resolvePrintRequestID:requestID accepted:NO];
    return;
  }
  NSMutableDictionary *request = [payload mutableCopy];
  request[@"profileID"] = profileID;
  request[@"tabID"] = tabID;
  request[@"windowID"] = windowID;
  if (self.onPrintRequest) {
    self.onPrintRequest(request);
  } else {
    [self resolvePrintRequestID:requestID accepted:NO];
  }
}

- (void)receivePrivatePrintRequest:(NSDictionary *)payload
                         contextID:(NSString *)contextID
                         profileID:(NSString *)profileID
                          windowID:(NSString *)windowID
                            tabID:(NSString *)tabID {
  if (!_shaarPrintAvailable) return;
  NSString *requestID = payload[@"id"];
  if (![requestID isKindOfClass:NSString.class] || requestID.length > 64 ||
      ![[NSUUID alloc] initWithUUIDString:requestID] || _shaarPrintRequests[requestID]) return;
  _shaarPrintRequests[requestID] = tabID ?: @"";
  if (![payload[@"schemaVersion"] isEqual:@1] || !profileID.length ||
      !ShaarUTF8Field(payload[@"pageURL"], 4096, YES) ||
      !ShaarUTF8Field(payload[@"origin"], 2048, YES) ||
      !ShaarUTF8Field(payload[@"frameID"], 256, YES) ||
      !ShaarUTF8Field(payload[@"title"], 2048, NO)) {
    [self resolvePrintRequestID:requestID accepted:NO];
    return;
  }
  NSMutableDictionary *request = [payload mutableCopy];
  request[@"profileID"] = profileID;
  request[@"tabID"] = tabID;
  request[@"windowID"] = windowID;
  request[@"contextID"] = contextID;
  if (self.onPrivatePrintRequest) {
    self.onPrivatePrintRequest(contextID, windowID, tabID, request);
  } else {
    [self resolvePrintRequestID:requestID accepted:NO];
  }
}

- (void)receivePrivateLeaveQuestion:(NSDictionary *)payload contextID:(NSString *)contextID
                          profileID:(NSString *)profileID windowID:(NSString *)windowID
                              tabID:(NSString *)tabID {
  NSString *requestID = payload[@"id"];
  if (!_shaarJavaScriptDialogsAvailable || ![payload[@"schemaVersion"] isEqual:@1] ||
      ![requestID isKindOfClass:NSString.class] || !requestID.length || requestID.length > 64) return;
  NSString *askingTab = _shaarJavaScriptDialogRequests[requestID];
  if ([payload[@"kind"] isEqual:@"javascriptDialogDismissed"]) {
    if (![askingTab isEqualToString:tabID]) return;
    [_shaarJavaScriptDialogRequests removeObjectForKey:requestID];
    [_shaarBeforeUnloadRequests removeObject:requestID];
    [self restartQuitFailSafe];
    if (self.onPrivateLeaveQuestionDismissed)
      self.onPrivateLeaveQuestionDismissed(contextID, windowID, requestID);
    return;
  }
  if (askingTab || ![payload[@"kind"] isEqual:@"javascriptDialogRequested"] ||
      ![payload[@"dialogType"] isEqual:@"beforeUnload"]) return;
  _shaarJavaScriptDialogRequests[requestID] = tabID;
  [self pageAsksToLeave:requestID];
  NSMutableDictionary *request = [payload mutableCopy];
  request[@"profileID"] = profileID;
  request[@"tabID"] = tabID;
  request[@"windowID"] = windowID;
  if (self.onPrivateLeaveQuestion) self.onPrivateLeaveQuestion(contextID, windowID, tabID, request);
  else [self resolveJavaScriptDialogRequestID:requestID accepted:NO input:nil];
}

- (void)forgetLeaveQuestionsOfTabID:(NSString *)tabID {
  for (NSString *requestID in [_shaarJavaScriptDialogRequests allKeysForObject:tabID]) {
    [_shaarJavaScriptDialogRequests removeObjectForKey:requestID];
    [_shaarBeforeUnloadRequests removeObject:requestID];
  }
  [self restartQuitFailSafe];
}

- (void)resolvePrintRequestID:(NSString *)requestID accepted:(BOOL)accepted {
  if (!_shaarPrintAvailable) return;
  if (!_shaarPrintRequests[requestID]) return;
  [_shaarPrintRequests removeObjectForKey:requestID];
  if (!_shaarPrintReply || !requestID.UTF8String) return;
  _shaarPrintReply(requestID.UTF8String, accepted ? 1 : 0);
}

/// The tab ended with its questions, which cancels no quit.
- (void)endJavaScriptDialogsOfTabID:(NSString *)tabID {
  for (NSString *requestID in [_shaarJavaScriptDialogRequests allKeysForObject:tabID]) {
    [_shaarBeforeUnloadRequests removeObject:requestID];
    [self resolveJavaScriptDialogRequestID:requestID accepted:NO input:nil];
  }
  [self restartQuitFailSafe];
}

/// Leave lets a quit go on. Stay cancels it, which the engine reports only a moment later.
- (void)leaveQuestionAnswered:(BOOL)leaves {
  if (leaves) [self restartQuitFailSafe];
  else [self stopQuitFailSafe];
}

- (void)resolveJavaScriptDialogRequestID:(NSString *)requestID accepted:(BOOL)accepted
                                  input:(NSString *)input {
  NSString *tabID = _shaarJavaScriptDialogRequests[requestID];
  if (!tabID) return;
  [_shaarJavaScriptDialogRequests removeObjectForKey:requestID];
  const BOOL beforeUnload = [_shaarBeforeUnloadRequests containsObject:requestID];
  [_shaarBeforeUnloadRequests removeObject:requestID];
  if (beforeUnload) [self leaveQuestionAnswered:accepted];
  NSDictionary *payload = @{@"schemaVersion": @1, @"id": requestID,
    @"accepted": @(accepted), @"input": input ?: @""};
  if ([self answerPrivateLeaveQuestion:payload tabID:tabID]) return;
  NSString *profileID = [self shaarProfileIDForTabID:tabID];
  if (!profileID) return;
  [self shaarSubmit:SHAAR_OP_JAVASCRIPT_DIALOG_REPLY profileID:profileID
              tabID:tabID payload:payload completion:nil];
}

- (void)resolveDesktopCaptureRequestID:(NSString *)requestID sourceID:(NSString *)sourceID {
  [self resolveDesktopCaptureRequestID:requestID sourceID:sourceID sharesSound:NO];
}

- (void)resolveDesktopCaptureRequestID:(NSString *)requestID sourceID:(NSString *)sourceID
                           sharesSound:(BOOL)sharesSound {
  if (!_shaarDesktopCaptureAvailable) return;
  NSString *tabID = _shaarCaptureRequests[requestID];
  if (!tabID) return;
  [_shaarCaptureRequests removeObjectForKey:requestID];
  NSString *token = sourceID ?: @"";
  NSString *decision = token.length ? @"approve" : @"cancel";
  NSMutableDictionary *payload = [@{
    @"schemaVersion": @1, @"promptID": requestID, @"decision": decision, @"sourceToken": token,
  } mutableCopy];
  if (self.questionsAreBoundToDocuments) payload[@"sound"] = @(sharesSound);
  [self submitTabID:tabID operation:SHAAR_OP_MEDIA_CAPTURE_REPLY payload:payload];
}

- (BOOL)ignoredSaveOffersSupported {
  return _shaarSavePromptsAvailable && _symbols.abi_minor() >= kShaarIgnoredSaveOfferABIMinor;
}

- (void)resolveSavePromptRequestID:(NSString *)requestID decision:(NSString *)decision {
  NSString *tabID = _shaarSavePrompts[requestID];
  if (!tabID || !_shaarSavePromptsAvailable) return;
  decision = ShaarSavePromptDecision(decision, _symbols.abi_minor());
  [_shaarSavePrompts removeObjectForKey:requestID];
  [self submitTabID:tabID operation:SHAAR_OP_SAVE_PROMPT_DECIDE
            payload:@{@"schemaVersion": @1, @"id": requestID, @"decision": decision}];
}

- (void)dealloc {
  for (id observer in _hostCloseObservers.allValues)
    [NSNotificationCenter.defaultCenter removeObserver:observer];
  for (void (^waiter)(NSError *) in _shaarProfileDeleteWaiters.allValues)
    waiter(ShaarError(@"Shaar engine is shutting down."));
  ARCShaarRepliesInternal::ShaarReplies().Drain();
  ARCClearPrivateShaarState(self);
  if (_shaarLibrary) dlclose(_shaarLibrary);
}

@end

BOOL ARCShaarShouldDropRedispatchedKeyEvent(NSWindow *receiver, NSEvent *event) {
  if (!event) return NO;
  const NSEventType type = event.type;
  if (type != NSEventTypeKeyDown && type != NSEventTypeKeyUp &&
      type != NSEventTypeFlagsChanged) {
    return NO;
  }
  NSWindow *eventWindow = event.window;
  if (!eventWindow || eventWindow == receiver) return NO;
  SEL dispatcherSel = @selector(commandDispatcher);
  if (![eventWindow respondsToSelector:dispatcherSel]) return NO;
  id dispatcher = ((id (*)(id, SEL))objc_msgSend)(eventWindow, dispatcherSel);
  if (!dispatcher) return NO;
  SEL isRedispatchedSel = @selector(isEventBeingRedispatched:);
  SEL preSendSel = @selector(preSendEvent:);
  if (![dispatcher respondsToSelector:isRedispatchedSel] ||
      ![dispatcher respondsToSelector:preSendSel]) {
    return NO;
  }
  BOOL isRedispatched = ((BOOL (*)(id, SEL, NSEvent *))objc_msgSend)(
      dispatcher, isRedispatchedSel, event);
  if (!isRedispatched) return NO;
  return ((BOOL (*)(id, SEL, NSEvent *))objc_msgSend)(
      dispatcher, preSendSel, event);
}

BOOL ARCShaarShouldSuppressHiddenBrowserOrder(NSWindowOrderingMode place) {
  return place != NSWindowOut;
}

BOOL ARCShaarShouldSuppressStatusSurfaceFocus(NSWindow *window) {
  if (!window || window.parentWindow != nil) return NO;
  return window.styleMask == NSWindowStyleMaskBorderless &&
         window.level == NSStatusWindowLevel;
}

extern "C" ARCActivationGuard *ARCShaarActivationGuard(void) {
  return gShaarActivationGuard;
}
