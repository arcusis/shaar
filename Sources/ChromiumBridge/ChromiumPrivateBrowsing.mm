// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "ChromiumRuntimeInternal.h"
#import "ChromiumShaarPrivateSupport.h"
#import "ChromiumShaarRuntimeInternal.h"

#include <CoreFoundation/CoreFoundation.h>
#include <cmath>
#include <dlfcn.h>
#include <unordered_map>
#include <string>

namespace {
template <typename Function>
Function PrivateSymbol(const char *name) {
  static const std::unordered_map<std::string, void *> symbols = [] {
    std::unordered_map<std::string, void *> result;
    for (const char *symbol : {
        "shaar_private_session_open", "shaar_private_session_close", "shaar_tab_open",
        "shaar_window_open", "shaar_window_close", "shaar_tab_view_attach",
        "shaar_tab_view_focus", "shaar_tab_close", "shaar_window_native_window",
        "shaar_window_host_view", "shaar_window_host_resize", "shaar_tab_host_view",
        "shaar_tab_find"})
      result.emplace(symbol, dlsym(RTLD_DEFAULT, symbol));
    return result;
  }();
  auto found = symbols.find(name);
  return found == symbols.end() ? nullptr : reinterpret_cast<Function>(found->second);
}

NSString *PrivateString(shaar_bytes bytes) {
  if (!bytes.data || !bytes.size) return @"";
  return [[NSString alloc] initWithBytes:bytes.data length:bytes.size
                               encoding:NSUTF8StringEncoding] ?: @"";
}

shaar_scope PrivateScope(NSDictionary *context) {
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.private_session = (shaar_private_session *)((NSValue *)context[@"session"]).pointerValue;
  return scope;
}

shaar_window *PrivateWindow(NSDictionary *entry) {
  return (shaar_window *)((NSValue *)entry[@"handle"]).pointerValue;
}

shaar_tab *PrivateTab(NSDictionary *entry) {
  return (shaar_tab *)((NSValue *)entry[@"handle"]).pointerValue;
}

BOOL PrivateIsJSONBoolean(id value) {
  return [value isKindOfClass:NSNumber.class] &&
      CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

const shaar_operation kShaarOpPrivateTabDiscard = SHAAR_OP_TAB_DISCARD;
const shaar_operation kShaarOpPrivateTabWake = SHAAR_OP_TAB_WAKE;
const shaar_operation kShaarOpPrivateTabLifecycleGet = SHAAR_OP_TAB_LIFECYCLE_GET;

void PrivateLifecycleFinish(void (^completion)(BOOL), BOOL accepted) {
  if (!completion) return;
  if (NSThread.isMainThread) completion(accepted);
  else dispatch_async(dispatch_get_main_queue(), ^{ completion(accepted); });
}
}  // namespace

@implementation ARCShaarRuntime (PrivateBrowsing)

- (BOOL)privateURLIsAllowed:(NSString *)url {
  if (!url.length ||
      [url rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)
    return NO;
  NSURLComponents *components = [NSURLComponents componentsWithString:url];
  BOOL validPort = !components.port ||
    (components.port.integerValue > 0 && components.port.integerValue <= 65535);
  BOOL webURL = components.URL && validPort &&
    [@[@"http", @"https"] containsObject:components.scheme.lowercaseString] &&
    components.host.length && !components.user.length && !components.password.length;
  return webURL || [url isEqualToString:@"about:blank"];
}

/// A page can also open a document that a web page created, at `blob:https://…`, and its menu the
/// source of a website, at `view-source:https://…`.
- (BOOL)privateOpenedURLIsAllowed:(NSString *)url {
  for (NSString *prefix in @[ @"blob:", @"view-source:" ]) {
    if (![url hasPrefix:prefix]) continue;
    NSString *website = [url substringFromIndex:prefix.length];
    return [website hasPrefix:@"http"] && [self privateURLIsAllowed:website];
  }
  return [self privateURLIsAllowed:url];
}

- (BOOL)privateContextEnabled {
  return [self privateEngineHandle] != nullptr && !self.isQuitting;
}

- (BOOL)privateIdentityOccupied:(NSString *)identity {
  NSDictionary *state = ARCPrivateShaarState(self);
  return state[@"contexts"][identity] || state[@"windows"][identity] ||
         state[@"tabs"][identity] || [state[@"retired"] containsObject:identity] ||
         [self privateProfileHandleForID:identity] || [self windowForID:identity] ||
         [self windowIDForTabID:identity];
}

- (BOOL)isPrivateIdentity:(NSString *)identity {
  NSDictionary *state = ARCPrivateShaarState(self);
  return state[@"contexts"][identity] || state[@"windows"][identity] ||
         state[@"tabs"][identity];
}

- (void)createPrivateContextID:(NSString *)contextID sourceProfileID:(NSString *)sourceProfileID
                    completion:(void (^)(BOOL, NSError *))completion {
  [self createPrivateContextID:contextID sourceProfileID:sourceProfileID attemptsLeft:50
                    completion:completion];
}

/// From ABI minor 33 the engine is not ready for a new session until Chromium has deleted the
/// windows of the last one, which it does a moment after they closed.
- (void)createPrivateContextID:(NSString *)contextID sourceProfileID:(NSString *)sourceProfileID
                  attemptsLeft:(NSUInteger)attemptsLeft
                    completion:(void (^)(BOOL, NSError *))completion {
  NSAssert(NSThread.isMainThread, @"Private sessions require the UI thread");
  auto profile = [self privateProfileHandleForID:sourceProfileID];
  auto open = PrivateSymbol<decltype(&shaar_private_session_open)>(
      "shaar_private_session_open");
  if (![self privateContextEnabled] || !ARCIsCanonicalID(contextID) ||
      !ARCIsCanonicalID(sourceProfileID) || !profile ||
      [self privateIdentityOccupied:contextID] || !open ||
      !self.privatePrivacyAvailable) {
    completion(NO, ARCBridgeError(@"Invalid private probe context or source profile."));
    return;
  }
  shaar_private_session *session = nullptr;
  shaar_error error = ARCPrivateShaarEmptyError();
  const shaar_error_code opened =
      open(profile, ARCPrivateShaarBytes(contextID), &session, &error);
  if (opened == SHAAR_NOT_READY && attemptsLeft) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
      [self createPrivateContextID:contextID sourceProfileID:sourceProfileID
                      attemptsLeft:attemptsLeft - 1 completion:completion];
    });
    return;
  }
  if (opened != SHAAR_OK || !session) {
    completion(NO, ARCBridgeError(opened == SHAAR_NOT_READY
        ? @"Could not open a private window. Try again."
        : @"The private source lease is unavailable."));
    return;
  }
  if (!ARCPrivateShaarInstallTrackerRules(session)) {
    auto close = PrivateSymbol<decltype(&shaar_private_session_close)>(
        "shaar_private_session_close");
    if (close) close(session, &error);
    completion(NO, ARCBridgeError(@"Private site protections could not be applied."));
    return;
  }
  BOOL keepsSiteData = self.keepsPrivateSiteData && ARCPrivateShaarKeepSiteData(session);
  NSMutableDictionary *state = ARCPrivateShaarState(self);
  state[@"contexts"][contextID] = [@{@"sourceProfileID": sourceProfileID,
    @"session": [NSValue valueWithPointer:session],
    @"keepsSiteData": @(keepsSiteData),
    @"windows": [NSMutableSet set]} mutableCopy];
  __block NSDictionary *readback = nil;
  [self privatePrivacyStatusForContextID:contextID completion:^(NSDictionary *value) {
    readback = value;
  }];
  if (!ARCPrivateProtectionsAreActive(readback, keepsSiteData)) {
    [state[@"contexts"] removeObjectForKey:contextID];
    auto close = PrivateSymbol<decltype(&shaar_private_session_close)>(
        "shaar_private_session_close");
    if (close) {
      error = ARCPrivateShaarEmptyError();
      close(session, &error);
    }
    completion(NO, ARCBridgeError(@"Private privacy defaults could not be verified."));
    return;
  }
  completion(YES, nil);
}

- (BOOL)privateWindowContextOwned:(NSString *)contextID windowID:(NSString *)windowID {
  return !self.isQuitting && [self privateWindowPresent:windowID contextID:contextID];
}

/// A quit can be cancelled, so its windows and pages are there until they ended.
- (BOOL)privateWindowPresent:(NSString *)windowID contextID:(NSString *)contextID {
  NSDictionary *state = ARCPrivateShaarState(self);
  NSDictionary *context = state[@"contexts"][contextID];
  NSDictionary *window = state[@"windows"][windowID];
  return [self privateEngineHandle] && context && window &&
         [window[@"contextID"] isEqualToString:contextID] &&
         ![window[@"closing"] boolValue] &&
         [context[@"windows"] containsObject:windowID] &&
         [self privateProfileHandleForID:context[@"sourceProfileID"]];
}

- (BOOL)privateTabOwned:(NSString *)tabID windowID:(NSString *)windowID
             contextID:(NSString *)contextID {
  return !self.isQuitting &&
         [self privateTabPresent:tabID windowID:windowID contextID:contextID] &&
         ![ARCPrivateShaarState(self)[@"tabs"][tabID][@"closing"] boolValue];
}

/// A tab that was told to close, or whose app quits, is in its window until it ended. Its page can
/// ask whether to leave, and stays in view meanwhile.
- (BOOL)privateTabPresent:(NSString *)tabID windowID:(NSString *)windowID
                contextID:(NSString *)contextID {
  NSDictionary *state = ARCPrivateShaarState(self);
  NSDictionary *tab = state[@"tabs"][tabID];
  NSDictionary *window = state[@"windows"][windowID];
  return [self privateWindowPresent:windowID contextID:contextID] && tab &&
         [tab[@"contextID"] isEqualToString:contextID] &&
         [tab[@"windowID"] isEqualToString:windowID] &&
         [window[@"tabs"] containsObject:tabID];
}

- (BOOL)setPrivateMediaDuckingMultiplier:(double)multiplier tabID:(NSString *)tabID
                               windowID:(NSString *)windowID contextID:(NSString *)contextID {
  if (!std::isfinite(multiplier) || multiplier < 0 || multiplier > 1) return NO;
  if (![self privateTabPresent:tabID windowID:windowID contextID:contextID]) return NO;
  NSDictionary *state = ARCPrivateShaarState(self);
  shaar_scope scope = PrivateScope(state[@"contexts"][contextID]);
  shaar_window *window = PrivateWindow(state[@"windows"][windowID]);
  shaar_tab *tab = PrivateTab(state[@"tabs"][tabID]);
  if (!scope.private_session || !window || !tab) return NO;

  if (multiplier < 1 && (![self privateTabOwned:tabID windowID:windowID contextID:contextID] ||
      ![state[@"tabs"][tabID][@"playingUnmuted"] boolValue])) return NO;
  // A reset must still work after playback stops or the user mutes the page.
  return ARCPrivateShaarSubmit(
      self, scope, window, tab, SHAAR_OP_MEDIA_CONTROL,
      @{@"schemaVersion": @1, @"command": @(SHAAR_MEDIA_SET_DUCKING), @"value": @(multiplier)},
      ^(NSDictionary *) {});
}

- (BOOL)openPrivateTabHandleID:(NSString *)tabID windowID:(NSString *)windowID
                      contextID:(NSString *)contextID url:(NSString *)url
                          error:(NSError **)error {
  NSMutableDictionary *state = ARCPrivateShaarState(self);
  NSDictionary *context = state[@"contexts"][contextID];
  NSMutableDictionary *window = state[@"windows"][windowID];
  auto open = PrivateSymbol<decltype(&shaar_tab_open)>("shaar_tab_open");
  if (!open || !context || !window) return NO;
  shaar_tab *tab = nullptr;
  shaar_error nativeError = ARCPrivateShaarEmptyError();
  shaar_error_code status = open(PrivateScope(context), PrivateWindow(window),
      ARCPrivateShaarBytes(tabID), ARCPrivateShaarBytes(@"about:blank"), 0,
      &tab, &nativeError);
  if (status != SHAAR_OK || !tab) {
    if (error) *error = ARCBridgeError(@"Chromium could not create the private tab.");
    return NO;
  }
  state[@"tabs"][tabID] = [@{@"contextID": contextID, @"windowID": windowID,
    @"handle": [NSValue valueWithPointer:tab], @"url": @"about:blank", @"loading": @NO,
    @"requestedURL": url} mutableCopy];
  [window[@"tabs"] addObject:tabID];
  if (self.onPrivateTabChanged)
    self.onPrivateTabChanged(contextID, windowID, tabID, @"about:blank", @"", NO, NO, NO);
  if (![url isEqualToString:@"about:blank"])
    [self preparePrivateTabID:tabID windowID:windowID contextID:contextID url:url];
  return YES;
}

- (BOOL)createPrivateWindowID:(NSString *)windowID contextID:(NSString *)contextID
                         tabID:(NSString *)tabID url:(NSString *)url error:(NSError **)error {
  NSAssert(NSThread.isMainThread, @"Private windows require the UI thread");
  NSMutableDictionary *state = ARCPrivateShaarState(self);
  NSMutableDictionary *context = state[@"contexts"][contextID];
  auto open = PrivateSymbol<decltype(&shaar_window_open)>("shaar_window_open");
  if (!context || !open || !ARCIsCanonicalID(windowID) ||
      !ARCIsCanonicalID(tabID) || [self privateIdentityOccupied:windowID] ||
      [self privateIdentityOccupied:tabID] || ![self privateURLIsAllowed:url] ||
      ![self privateContextEnabled]) {
    if (error) *error = ARCBridgeError(@"Invalid, unknown, closed, or unsupported private navigation.");
    return NO;
  }
  shaar_window *window = nullptr;
  shaar_error nativeError = ARCPrivateShaarEmptyError();
  shaar_error_code status = open([self privateEngineHandle], SHAAR_WINDOW_PRIVATE,
      PrivateScope(context).private_session, ARCPrivateShaarBytes(windowID),
      &window, &nativeError);
  if (status != SHAAR_OK || !window) {
    if (error) *error = ARCBridgeError(@"Chromium could not create the private window.");
    return NO;
  }
  state[@"windows"][windowID] = [@{@"contextID": contextID,
    @"handle": [NSValue valueWithPointer:window], @"tabs": [NSMutableSet set],
    @"endedTabs": [NSMutableSet set],
    @"closing": @NO} mutableCopy];
  [context[@"windows"] addObject:windowID];
  if (![self openPrivateTabHandleID:tabID windowID:windowID contextID:contextID
                             url:url error:error]) {
    auto close = PrivateSymbol<decltype(&shaar_window_close)>("shaar_window_close");
    if (close) close(window, &nativeError);
    [context[@"windows"] removeObject:windowID];
    [state[@"windows"] removeObjectForKey:windowID];
    return NO;
  }
  if ([self selectPrivateTabID:tabID windowID:windowID contextID:contextID]) {
    NSWindow *nativeWindow = [self nativeWindowOfPrivateWindow:window];
    if (nativeWindow) {
      [self observePrivateHostWindowClose:nativeWindow windowID:windowID contextID:contextID];
    }
    return YES;
  }
  auto close = PrivateSymbol<decltype(&shaar_window_close)>("shaar_window_close");
  if (close) close(window, &nativeError);
  [state[@"tabs"] removeObjectForKey:tabID];
  [context[@"windows"] removeObject:windowID];
  [state[@"windows"] removeObjectForKey:windowID];
  if (error) *error = ARCBridgeError(@"Chromium could not create the private tab.");
  return NO;
}

/// A window that stays opens the tabs again that ended while it was closing. Nothing else may use
/// the identity of a tab that ended.
- (BOOL)openPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
               contextID:(NSString *)contextID url:(NSString *)url error:(NSError **)error {
  NSMutableSet *endedTabs = ARCPrivateShaarState(self)[@"windows"][windowID][@"endedTabs"];
  BOOL opensAgain = [endedTabs containsObject:tabID];
  if (!ARCIsCanonicalID(tabID) || (!opensAgain && [self privateIdentityOccupied:tabID]) ||
      ![self privateWindowContextOwned:contextID windowID:windowID] ||
      ![self privateURLIsAllowed:url]) {
    if (error) *error = ARCBridgeError(@"Invalid private tab owner or unsupported navigation.");
    return NO;
  }
  if (![self openPrivateTabHandleID:tabID windowID:windowID
                          contextID:contextID url:url error:error]) return NO;
  [endedTabs removeObject:tabID];
  return YES;
}

- (BOOL)attachPrivateTab:(shaar_tab *)tab window:(shaar_window *)window {
  auto attach = PrivateSymbol<decltype(&shaar_tab_view_attach)>("shaar_tab_view_attach");
  shaar_error error = ARCPrivateShaarEmptyError();
  return attach && attach([self privateEngineHandle], window, tab, &error) == SHAAR_OK;
}

- (NSView *)hostViewOfPrivateTab:(shaar_tab *)tab {
  auto host = PrivateSymbol<decltype(&shaar_tab_host_view)>("shaar_tab_host_view");
  return host ? (__bridge NSView *)host(tab) : nil;
}

- (BOOL)selectPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                 contextID:(NSString *)contextID {
  if (![self privateTabPresent:tabID windowID:windowID contextID:contextID]) return NO;
  NSDictionary *state = ARCPrivateShaarState(self);
  NSMutableDictionary *window = state[@"windows"][windowID];
  NSDictionary *tab = state[@"tabs"][tabID];
  if (![self attachPrivateTab:PrivateTab(tab) window:PrivateWindow(window)]) return NO;
  window[@"selectedTabID"] = tabID;
  NSDictionary *context = state[@"contexts"][contextID];
  dispatch_async(dispatch_get_main_queue(), ^{
    if (![self privateTabPresent:tabID windowID:windowID contextID:contextID]) return;
    ARCPrivateShaarSubmit(self, PrivateScope(context), PrivateWindow(window),
        PrivateTab(tab), SHAAR_OP_WINDOW_ACTIVATE_TAB,
        @{@"schemaVersion": @1, @"tabID": tabID},
        nil, nullptr);
  });
  if (self.onPrivateTabSelected) self.onPrivateTabSelected(contextID, windowID, tabID);
  return YES;
}

- (BOOL)focusPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                contextID:(NSString *)contextID {
  if (![self privateTabOwned:tabID windowID:windowID contextID:contextID]) return NO;
  NSDictionary *state = ARCPrivateShaarState(self);
  auto focus = PrivateSymbol<decltype(&shaar_tab_view_focus)>("shaar_tab_view_focus");
  if (!focus) return NO;
  shaar_error error = ARCPrivateShaarEmptyError();
  if (focus([self privateEngineHandle], PrivateWindow(state[@"windows"][windowID]),
            PrivateTab(state[@"tabs"][tabID]), &error) == SHAAR_OK) return YES;
  // Hidden probe windows stay offscreen. The selected owned view is the focus target.
  NSString *selected = state[@"windows"][windowID][@"selectedTabID"];
  NSView *view = [self viewForPrivateTabID:tabID windowID:windowID contextID:contextID];
  NSWindow *window = view.window;
  return [selected isEqualToString:tabID] && view && window &&
      !window.isVisible && !window.isKeyWindow;
}

- (BOOL)navigatePrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                   contextID:(NSString *)contextID url:(NSString *)url {
  if (![self privateTabOwned:tabID windowID:windowID contextID:contextID] ||
      ![self privateURLIsAllowed:url]) return NO;
  [self preparePrivateTabID:tabID windowID:windowID contextID:contextID url:url];
  return YES;
}

- (BOOL)privateTabOperation:(shaar_operation)operation tabID:(NSString *)tabID
                  windowID:(NSString *)windowID contextID:(NSString *)contextID
                   payload:(NSDictionary *)payload {
  if (![self privateTabOwned:tabID windowID:windowID contextID:contextID]) return NO;
  NSDictionary *state = ARCPrivateShaarState(self);
  return ARCPrivateShaarSubmit(self, PrivateScope(state[@"contexts"][contextID]),
      PrivateWindow(state[@"windows"][windowID]), PrivateTab(state[@"tabs"][tabID]),
      operation, payload, nil, nullptr);
}

- (BOOL)exitFullscreenForPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                           contextID:(NSString *)contextID {
  if (!NSThread.isMainThread ||
      ![self privateTabOwned:tabID windowID:windowID contextID:contextID]) return NO;
  NSString *selected = ARCPrivateShaarState(self)[@"windows"][windowID][@"selectedTabID"];
  if (![selected isEqualToString:tabID]) return NO;
  if ([self nativeFullscreenExitSupported])
    return [self privateTabOperation:kShaarOpTabExitFullscreen tabID:tabID
                          windowID:windowID contextID:contextID payload:@{@"schemaVersion": @1}];
  [self evaluateInPrivateTabID:tabID windowID:windowID contextID:contextID
                        script:kShaarLegacyFullscreenExit completion:^(NSString *) {}];
  return YES;
}

- (shaar_tab *)selectedPrivateTabHandleForID:(NSString *)tabID windowID:(NSString *)windowID
                                   contextID:(NSString *)contextID {
  if (!NSThread.isMainThread ||
      ![self privateTabOwned:tabID windowID:windowID contextID:contextID]) return nullptr;
  NSDictionary *state = ARCPrivateShaarState(self);
  if (![state[@"windows"][windowID][@"selectedTabID"] isEqualToString:tabID]) return nullptr;
  return PrivateTab(state[@"tabs"][tabID]);
}

- (BOOL)performPrivatePageZoomAction:(NSString *)action tabID:(NSString *)tabID
                            windowID:(NSString *)windowID contextID:(NSString *)contextID {
  if (![@[@"in", @"out", @"reset"] containsObject:action]) return NO;
  return [self privateTabOperation:SHAAR_OP_TAB_ZOOM tabID:tabID windowID:windowID
                         contextID:contextID
                           payload:@{@"schemaVersion": @1, @"action": action}];
}

- (void)probePrivateTabLifecycleForTabID:(NSString *)tabID windowID:(NSString *)windowID
                              contextID:(NSString *)contextID
                             completion:(void (^)(BOOL))completion {
  if (![self tabLifecycleSupported]) {
    PrivateLifecycleFinish(completion, NO);
    return;
  }
  [self submitPrivateLifecycle:kShaarOpPrivateTabLifecycleGet tabID:tabID
                    windowID:windowID contextID:contextID
                     payload:@{@"schemaVersion": @1}
                  completion:^(BOOL accepted, NSString *state) {
    BOOL capable = accepted && ([state isEqualToString:@"active"] ||
        [state isEqualToString:@"frozen"] || [state isEqualToString:@"discarded"]);
    PrivateLifecycleFinish(completion, capable);
  }];
}

- (void)submitPrivateLifecycle:(shaar_operation)operation tabID:(NSString *)tabID
                      windowID:(NSString *)windowID contextID:(NSString *)contextID
                       payload:(NSDictionary *)payload
                    completion:(void (^)(BOOL accepted, NSString *state))completion {
  if (!completion) return;
  if (![self privateTabOwned:tabID windowID:windowID contextID:contextID]) {
    completion(NO, nil);
    return;
  }
  NSDictionary *state = ARCPrivateShaarState(self);
  BOOL submitted = ARCPrivateShaarSubmit(
      self, PrivateScope(state[@"contexts"][contextID]),
      PrivateWindow(state[@"windows"][windowID]), PrivateTab(state[@"tabs"][tabID]),
      operation, payload, ^(NSDictionary *reply) {
        if (reply[@"error"]) {
          completion(NO, nil);
          return;
        }
        NSString *value = [reply[@"state"] isKindOfClass:NSString.class] ? reply[@"state"] : @"";
        completion(YES, value);
      }, nullptr);
  if (!submitted) completion(NO, nil);
}

- (void)sleepPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
               contextID:(NSString *)contextID reason:(NSString *)reason
              completion:(void (^)(BOOL))completion {
  if (![self tabLifecycleSupported]) {
    PrivateLifecycleFinish(completion, NO);
    return;
  }
  NSString *discardReason = reason.length ? reason : @"proactive";
  [self submitPrivateLifecycle:kShaarOpPrivateTabDiscard tabID:tabID windowID:windowID
                    contextID:contextID
                      payload:@{@"schemaVersion": @1, @"reason": discardReason}
                   completion:^(BOOL accepted, NSString *state) {
    PrivateLifecycleFinish(completion, accepted && [state isEqualToString:@"discarded"]);
  }];
}

- (void)wakePrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
              contextID:(NSString *)contextID completion:(void (^)(BOOL))completion {
  if (![self tabLifecycleSupported]) {
    PrivateLifecycleFinish(completion, NO);
    return;
  }
  [self submitPrivateLifecycle:kShaarOpPrivateTabWake tabID:tabID windowID:windowID
                    contextID:contextID payload:@{@"schemaVersion": @1}
                   completion:^(BOOL accepted, NSString *state) {
    PrivateLifecycleFinish(completion, accepted && [state isEqualToString:@"active"]);
  }];
}

- (BOOL)reloadPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                 contextID:(NSString *)contextID {
  return [self reloadPrivateTabID:tabID windowID:windowID contextID:contextID
                            mode:ARCPageReloadModeNormal];
}
- (BOOL)reloadPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                 contextID:(NSString *)contextID mode:(ARCPageReloadMode)mode {
  if (mode == ARCPageReloadModeNewRenderer) return NO;
  NSString *nativeMode = @"normal";
  if (mode == ARCPageReloadModeBypassingCache) nativeMode = @"bypass_cache";
  return [self privateTabOperation:SHAAR_OP_TAB_RELOAD tabID:tabID windowID:windowID
                        contextID:contextID payload:@{@"schemaVersion": @1,
                                                      @"mode": nativeMode}];
}
- (BOOL)stopPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
               contextID:(NSString *)contextID {
  return [self privateTabOperation:SHAAR_OP_TAB_STOP tabID:tabID windowID:windowID
                        contextID:contextID payload:@{@"schemaVersion": @1}];
}
- (BOOL)goBackPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                 contextID:(NSString *)contextID {
  NSDictionary *tab = ARCPrivateShaarState(self)[@"tabs"][tabID];
  if (![tab[@"canGoBack"] boolValue]) return NO;
  return [self privateTabOperation:SHAAR_OP_TAB_GO tabID:tabID windowID:windowID
                        contextID:contextID payload:@{@"schemaVersion": @1,
                                                      @"direction": @"back"}];
}
- (BOOL)goForwardPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                    contextID:(NSString *)contextID {
  NSDictionary *tab = ARCPrivateShaarState(self)[@"tabs"][tabID];
  if (![tab[@"canGoForward"] boolValue]) return NO;
  return [self privateTabOperation:SHAAR_OP_TAB_GO tabID:tabID windowID:windowID
                        contextID:contextID payload:@{@"schemaVersion": @1,
                                                      @"direction": @"forward"}];
}

- (BOOL)findInPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                contextID:(NSString *)contextID requestID:(NSString *)requestID
                     text:(NSString *)text forward:(BOOL)forward {
  NSMutableDictionary *state = ARCPrivateShaarState(self);
  if (!text.length || text.length > 4096 ||
      ![[NSUUID alloc] initWithUUIDString:requestID] ||
      ![self privateTabOwned:tabID windowID:windowID contextID:contextID] ||
      ![state[@"windows"][windowID][@"selectedTabID"] isEqualToString:tabID])
    return NO;

  NSMutableDictionary *requests = state[@"findRequests"];
  NSMutableDictionary *tokens = state[@"findTokens"];
  NSString *previous = requests[tabID];
  if (previous) [tokens removeObjectForKey:previous];

  __block NSString *nativeID = nil;
  uint64_t engineRequestID = 0;

  NSDictionary *context = state[@"contexts"][contextID];
  NSDictionary *window = state[@"windows"][windowID];
  NSDictionary *tab = state[@"tabs"][tabID];
  BOOL accepted = ARCPrivateShaarSubmit(
      self, PrivateScope(context), PrivateWindow(window), PrivateTab(tab),
      SHAAR_OP_TAB_FIND,
      @{ @"schemaVersion": @1, @"query": text, @"forward": @(forward) },
      ^(NSDictionary *reply) {
        if (reply[@"error"] && [requests[tabID] isEqualToString:nativeID]) {
          [requests removeObjectForKey:tabID];
          [tokens removeObjectForKey:nativeID];
        }
      }, &engineRequestID);
  nativeID = [NSString stringWithFormat:@"%llu", engineRequestID];
  if (accepted) {
    NSDictionary *record = @{ @"token": requestID, @"contextID": contextID,
                               @"windowID": windowID, @"tabID": tabID };
    tokens[nativeID] = record;
    requests[tabID] = nativeID;
  } else {
    [requests removeObjectForKey:tabID];
    [tokens removeObjectForKey:nativeID];
  }
  return accepted;
}

- (void)stopFindingInPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                       contextID:(NSString *)contextID {
  if (![self privateTabOwned:tabID windowID:windowID contextID:contextID]) return;
  NSMutableDictionary *state = ARCPrivateShaarState(self);
  NSMutableDictionary *requests = state[@"findRequests"];
  NSMutableDictionary *tokens = state[@"findTokens"];
  NSString *nativeID = requests[tabID];
  if (!nativeID) return;
  [requests removeObjectForKey:tabID];
  [tokens removeObjectForKey:nativeID];
  [self privateTabOperation:SHAAR_OP_TAB_STOP_FIND tabID:tabID
                   windowID:windowID contextID:contextID
                    payload:@{@"schemaVersion": @1, @"selection": @"keep"}];
}

- (void)closePrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                contextID:(NSString *)contextID completion:(void (^)(BOOL))completion {
  NSMutableDictionary *state = ARCPrivateShaarState(self);
  NSMutableDictionary *entry = state[@"tabs"][tabID];
  auto close = PrivateSymbol<decltype(&shaar_tab_close)>("shaar_tab_close");
  if (![self privateTabOwned:tabID windowID:windowID contextID:contextID] ||
      entry[@"completion"] || !close) { completion(NO); return; }
  entry[@"closing"] = @YES;
  entry[@"completion"] = [completion copy];
  shaar_error error = ARCPrivateShaarEmptyError();
  if (close(PrivateTab(entry), &error) == SHAAR_OK) {
    __weak ARCShaarRuntime *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
      ARCShaarRuntime *owner = weakSelf;
      if (!owner) return;
      if (ARCPrivateShaarState(owner)[@"tabs"][tabID] != entry) return;
      void (^pending)(BOOL) = entry[@"completion"];
      entry[@"completion"] = nil;
      entry[@"closing"] = @NO;
      if (pending) pending(NO);
    });
    return;
  }
  entry[@"closing"] = @NO;
  entry[@"completion"] = nil;
  completion(NO);
}

- (NSWindow *)windowForPrivateWindowID:(NSString *)windowID contextID:(NSString *)contextID {
  if (![self privateWindowPresent:windowID contextID:contextID]) return nil;
  return [self nativeWindowOfPrivateWindow:
      PrivateWindow(ARCPrivateShaarState(self)[@"windows"][windowID])];
}

- (NSWindow *)nativeWindowOfPrivateWindow:(shaar_window *)window {
  auto native = PrivateSymbol<decltype(&shaar_window_native_window)>("shaar_window_native_window");
  return native ? (__bridge NSWindow *)native(window) : nil;
}

- (NSView *)hostViewForPrivateWindowID:(NSString *)windowID contextID:(NSString *)contextID {
  if (![self privateWindowContextOwned:contextID windowID:windowID]) return nil;
  auto host = PrivateSymbol<decltype(&shaar_window_host_view)>("shaar_window_host_view");
  if (!host) return nil;
  NSMutableDictionary *window = ARCPrivateShaarState(self)[@"windows"][windowID];
  NSView *view = (__bridge NSView *)host(PrivateWindow(window));
  if (!view || window[@"resizeObserver"]) return view;
  static const auto resize = PrivateSymbol<decltype(&shaar_window_host_resize)>(
      "shaar_window_host_resize");
  if (!resize) return view;
  view.postsFrameChangedNotifications = YES;
  __weak ARCShaarRuntime *weakSelf = self;
  window[@"resizeObserver"] = [NSNotificationCenter.defaultCenter
      addObserverForName:NSViewFrameDidChangeNotification object:view
                   queue:nil usingBlock:^(NSNotification *notification) {
    ARCShaarRuntime *owner = weakSelf;
    if (!owner) return;
    NSMutableDictionary *current = ARCPrivateShaarState(owner)[@"windows"][windowID];
    shaar_engine *engine = [owner privateEngineHandle];
    if (!current || !engine) return;
    NSSize size = [(NSView *)notification.object bounds].size;
    NSValue *last = current[@"hostSize"];
    if (last && NSEqualSizes(last.sizeValue, size)) return;
    current[@"hostSize"] = [NSValue valueWithSize:size];
    shaar_error error = ARCPrivateShaarEmptyError();
    resize(engine, PrivateWindow(current), size.width, size.height, &error);
  }];
  return view;
}

- (NSView *)viewForPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                     contextID:(NSString *)contextID {
  if (![self privateTabPresent:tabID windowID:windowID contextID:contextID]) return nil;
  return [self hostViewOfPrivateTab:PrivateTab(ARCPrivateShaarState(self)[@"tabs"][tabID])];
}

- (void)observePrivateHostWindowClose:(NSWindow *)nativeWindow
                             windowID:(NSString *)windowID
                            contextID:(NSString *)contextID {
  if (!nativeWindow || !windowID.length || !contextID.length) return;
  NSMutableDictionary *state = ARCPrivateShaarState(self);
  NSMutableDictionary *window = state[@"windows"][windowID];
  if (!window || ![window[@"contextID"] isEqualToString:contextID]) return;
  NSString *key = [windowID copy];
  NSString *contextKey = [contextID copy];
  id existing = window[@"closeObserver"];
  if (existing) {
    [NSNotificationCenter.defaultCenter removeObserver:existing];
    [window removeObjectForKey:@"closeObserver"];
  }
  __weak ARCShaarRuntime *weakSelf = self;
  window[@"closeObserver"] = [NSNotificationCenter.defaultCenter
      addObserverForName:NSWindowWillCloseNotification object:nativeWindow
                   queue:nil usingBlock:^(NSNotification *notification) {
    (void)notification;
    ARCShaarRuntime *owner = weakSelf;
    if (!owner) return;
    NSMutableDictionary *currentState = ARCPrivateShaarState(owner);
    NSMutableDictionary *entry = currentState[@"windows"][key];
    if (!entry || ![entry[@"contextID"] isEqualToString:contextKey]) return;
    id closeObserver = entry[@"closeObserver"];
    if (closeObserver) {
      [NSNotificationCenter.defaultCenter removeObserver:closeObserver];
      [entry removeObjectForKey:@"closeObserver"];
    }
    BOOL alreadyClosing = [entry[@"closing"] boolValue];
    if (!alreadyClosing && !owner.isQuitting) {
      entry[@"closing"] = @YES;
      auto close = PrivateSymbol<decltype(&shaar_window_close)>("shaar_window_close");
      shaar_window *handle = PrivateWindow(entry);
      if (close && handle) {
        shaar_error error = ARCPrivateShaarEmptyError();
        close(handle, &error);
      }
    }
    [owner finishPrivateWindowID:key];
  }];
}

- (void)closePrivateWindowID:(NSString *)windowID contextID:(NSString *)contextID
                  completion:(void (^)(BOOL))completion {
  NSMutableDictionary *state = ARCPrivateShaarState(self);
  NSMutableDictionary *window = state[@"windows"][windowID];
  auto close = PrivateSymbol<decltype(&shaar_window_close)>("shaar_window_close");
  if (![self privateWindowContextOwned:contextID windowID:windowID] ||
      window[@"completion"] || !close) { completion(NO); return; }
  window[@"closing"] = @YES;
  window[@"completion"] = [completion copy];
  shaar_error error = ARCPrivateShaarEmptyError();
  if (close(PrivateWindow(window), &error) == SHAAR_OK) {
    __weak ARCShaarRuntime *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
      ARCShaarRuntime *owner = weakSelf;
      if (!owner) return;
      if (ARCPrivateShaarState(owner)[@"windows"][windowID] != window) return;
      void (^pending)(BOOL) = window[@"completion"];
      window[@"completion"] = nil;
      window[@"closing"] = @NO;
      if (pending) pending(NO);
    });
    return;
  }
  window[@"closing"] = @NO;
  window[@"completion"] = nil;
  completion(NO);
}

- (void)countDownloadsForPrivateContextID:(NSString *)contextID
                               completion:(void (^)(NSInteger))completion {
  NSDictionary *context = ARCPrivateShaarState(self)[@"contexts"][contextID];
  const BOOL asked = context && ARCPrivateShaarSubmit(
      self, PrivateScope(context), nullptr, nullptr, SHAAR_OP_DOWNLOAD_LIST,
      @{@"schemaVersion": @1}, ^(NSDictionary *reply) {
        NSNumber *running = reply[@"running"];
        completion([running isKindOfClass:NSNumber.class] ? running.integerValue : 0);
      }, nullptr);
  if (!asked) completion(0);
}

- (void)cancelDownloadsForPrivateContextID:(NSString *)contextID {
  NSDictionary *context = ARCPrivateShaarState(self)[@"contexts"][contextID];
  if (!context) return;
  // An older engine refuses this. That needs no line in the log.
  ARCPrivateShaarSubmit(self, PrivateScope(context), nullptr, nullptr, SHAAR_OP_DOWNLOAD_CONTROL,
                        @{@"schemaVersion": @1, @"action": @"cancelAll"},
                        ^(NSDictionary *reply) { (void)reply; }, nullptr);
}

- (BOOL)releasePrivateContextID:(NSString *)contextID {
  NSMutableDictionary *state = ARCPrivateShaarState(self);
  NSDictionary *context = state[@"contexts"][contextID];
  auto close = PrivateSymbol<decltype(&shaar_private_session_close)>(
      "shaar_private_session_close");
  if (!context || [context[@"windows"] count] || !close) return NO;
  shaar_error error = ARCPrivateShaarEmptyError();
  if (close(PrivateScope(context).private_session, &error) != SHAAR_OK) return NO;
  [state[@"contexts"] removeObjectForKey:contextID];
  [state[@"retired"] addObject:contextID];
  return YES;
}

- (void)finishPrivateTabID:(NSString *)tabID {
  NSMutableDictionary *state = ARCPrivateShaarState(self);
  NSDictionary *entry = state[@"tabs"][tabID];
  if (!entry) return;
  NSString *findRequestID = state[@"findRequests"][tabID];
  [state[@"findRequests"] removeObjectForKey:tabID];
  if (findRequestID) [state[@"findTokens"] removeObjectForKey:findRequestID];
  NSString *contextID = entry[@"contextID"];
  NSString *windowID = entry[@"windowID"];
  [self forgetLeaveQuestionsOfTabID:tabID];
  [self forgetDevToolsDecodeQueueForTabID:tabID];
  [state[@"windows"][windowID][@"tabs"] removeObject:tabID];
  [state[@"windows"][windowID][@"endedTabs"] addObject:tabID];
  [state[@"tabs"] removeObjectForKey:tabID];
  [state[@"retired"] addObject:tabID];
  if (self.onPrivateTabClosed) self.onPrivateTabClosed(contextID, windowID, tabID);
  void (^completion)(BOOL) = entry[@"completion"];
  if (completion) completion(YES);
}

- (BOOL)answerPrivateLeaveQuestion:(NSDictionary *)payload tabID:(NSString *)tabID {
  NSDictionary *state = ARCPrivateShaarState(self);
  NSMutableDictionary *tab = state[@"tabs"][tabID];
  if (!tab) return NO;
  ARCPrivateShaarSubmit(self, PrivateScope(state[@"contexts"][tab[@"contextID"]]),
                        PrivateWindow(state[@"windows"][tab[@"windowID"]]), PrivateTab(tab),
                        SHAAR_OP_JAVASCRIPT_DIALOG_REPLY, payload, nil, nullptr);
  void (^completion)(BOOL) = tab[@"completion"];
  if ([payload[@"accepted"] boolValue] || !completion) return YES;
  // The page stays, so its tab can close again at once.
  tab[@"closing"] = @NO;
  tab[@"completion"] = nil;
  completion(NO);
  return YES;
}

- (void)finishPrivateWindowID:(NSString *)windowID {
  NSMutableDictionary *state = ARCPrivateShaarState(self);
  NSDictionary *entry = state[@"windows"][windowID];
  if (!entry) return;
  NSString *contextID = entry[@"contextID"];
  [self revokePrivateCookiesForWindowID:windowID];
  for (NSString *tabID in [entry[@"tabs"] allObjects]) [self finishPrivateTabID:tabID];
  id observer = entry[@"resizeObserver"];
  if (observer) [NSNotificationCenter.defaultCenter removeObserver:observer];
  id closeObserver = entry[@"closeObserver"];
  if (closeObserver) [NSNotificationCenter.defaultCenter removeObserver:closeObserver];
  [state[@"contexts"][contextID][@"windows"] removeObject:windowID];
  [state[@"windows"] removeObjectForKey:windowID];
  [state[@"retired"] addObject:windowID];
  if (self.onPrivateWindowClosed) self.onPrivateWindowClosed(contextID, windowID);
  void (^completion)(BOOL) = entry[@"completion"];
  if (completion) completion(YES);
}

- (shaar_tab *)claimOpenedPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID {
  auto find = PrivateSymbol<decltype(&shaar_tab_find)>("shaar_tab_find");
  if (!find) return nullptr;
  shaar_tab *tab = nullptr;
  shaar_error error = ARCPrivateShaarEmptyError();
  return find([self privateEngineHandle], ARCPrivateShaarBytes(windowID),
              ARCPrivateShaarBytes(tabID), &tab, &error) == SHAAR_OK ? tab : nullptr;
}

/// The engine closes an opened tab that nobody claims while this event is delivered. A tab that
/// fails these checks is therefore left unclaimed.
- (void)receiveOpenedPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                       contextID:(NSString *)contextID payload:(NSDictionary *)payload {
  NSString *url = [payload[@"url"] isKindOfClass:NSString.class] ? payload[@"url"] : nil;
  if (url && !url.length) url = @"about:blank";
  if (![payload[@"schemaVersion"] isEqual:@1] || !self.onPrivateTabOpened ||
      !ARCIsCanonicalID(tabID) || [self privateIdentityOccupied:tabID] ||
      ![self privateWindowContextOwned:contextID windowID:windowID] ||
      ![self privateOpenedURLIsAllowed:url]) return;
  shaar_tab *tab = [self claimOpenedPrivateTabID:tabID windowID:windowID];
  if (!tab) return;
  NSMutableDictionary *state = ARCPrivateShaarState(self);
  state[@"tabs"][tabID] = [@{@"contextID": contextID, @"windowID": windowID,
    @"handle": [NSValue valueWithPointer:tab], @"url": url, @"loading": @NO,
    @"requestedURL": url} mutableCopy];
  [state[@"windows"][windowID][@"tabs"] addObject:tabID];
  NSString *opener = payload[@"openerTabID"];
  if (![opener isKindOfClass:NSString.class] ||
      ![self privateTabOwned:opener windowID:windowID contextID:contextID]) opener = nil;
  if (self.onPrivateTabOpened(contextID, windowID, tabID, url, opener,
                              [payload[@"foreground"] isEqual:@YES])) return;
  // Chromium may still be inserting the tab, so close it on the next turn.
  dispatch_async(dispatch_get_main_queue(), ^{
    [self closePrivateTabID:tabID windowID:windowID contextID:contextID completion:^(BOOL) {}];
  });
}

/// What a page reports about itself counts until it ended. A page that asks whether to leave may
/// stay, and nobody repeats the reports.
- (void)receivePrivateEvent:(const shaar_event *)event payload:(NSDictionary *)payload {
  NSString *contextID = PrivateString(event->session_id);
  NSString *profileID = PrivateString(event->profile_id);
  NSString *windowID = PrivateString(event->window_id);
  NSString *tabID = PrivateString(event->tab_id);
  NSMutableDictionary *state = ARCPrivateShaarState(self);
  NSDictionary *context = state[@"contexts"][contextID];
  if (!context ||
      [context[@"sourceProfileID"] caseInsensitiveCompare:profileID] != NSOrderedSame)
    return;
  if (event->kind == SHAAR_EVENT_PERMISSION &&
      [payload[@"kind"] isEqual:@"printRequested"]) {
    if ([self privateTabOwned:tabID windowID:windowID contextID:contextID]) {
      [self receivePrivatePrintRequest:payload contextID:contextID
                             profileID:context[@"sourceProfileID"]
                              windowID:windowID tabID:tabID];
    }
    return;
  }
  if (event->kind == SHAAR_EVENT_JAVASCRIPT_DIALOG) {
    // A closing tab asks as well, and every tab does during a quit.
    NSDictionary *tab = state[@"tabs"][tabID];
    if ([tab[@"contextID"] isEqual:contextID] && [tab[@"windowID"] isEqual:windowID]) {
      [self receivePrivateLeaveQuestion:payload contextID:contextID
                              profileID:context[@"sourceProfileID"]
                               windowID:windowID tabID:tabID];
    }
    return;
  }
  if (event->kind == SHAAR_EVENT_PERMISSION &&
      [payload[@"kind"] isEqual:@"desktopCaptureRequested"]) {
    NSString *promptID = [payload[@"id"] isKindOfClass:NSString.class]
        ? payload[@"id"] : payload[@"promptID"];
    NSDictionary *window = state[@"windows"][windowID];
    NSDictionary *tab = state[@"tabs"][tabID];
    if ([promptID isKindOfClass:NSString.class] && promptID.length <= 64 &&
        [[NSUUID alloc] initWithUUIDString:promptID] &&
        [window[@"contextID"] isEqual:contextID] &&
        [tab[@"contextID"] isEqual:contextID] &&
        [tab[@"windowID"] isEqual:windowID]) {
      ARCPrivateShaarSubmit(
          self, PrivateScope(context), PrivateWindow(window), PrivateTab(tab),
          SHAAR_OP_MEDIA_CAPTURE_REPLY,
          @{@"schemaVersion": @1, @"promptID": promptID,
            @"decision": @"cancel", @"sourceToken": @""}, nil, nullptr);
    }
    return;
  }
  if (event->kind == SHAAR_EVENT_FIND) {
    if (![self privateTabOwned:tabID windowID:windowID contextID:contextID] ||
        ![payload[@"schemaVersion"] isEqual:@1])
      return;
    NSString *nativeID = [payload[@"requestID"] isKindOfClass:NSString.class]
        ? payload[@"requestID"] : nil;
    NSDictionary *request = state[@"findTokens"][nativeID];
    if (!request || ![request[@"contextID"] isEqualToString:contextID] ||
        ![request[@"windowID"] isEqualToString:windowID] ||
        ![request[@"tabID"] isEqualToString:tabID] ||
        ![payload[@"matchCount"] isKindOfClass:NSNumber.class] ||
        ![payload[@"activeMatch"] isKindOfClass:NSNumber.class] ||
        ![payload[@"final"] isKindOfClass:NSNumber.class])
      return;
    NSString *token = request[@"token"];
    if (self.onPrivateFindResult) {
      self.onPrivateFindResult(contextID, windowID, tabID, token,
          [payload[@"matchCount"] intValue], [payload[@"activeMatch"] intValue],
          [payload[@"final"] boolValue]);
    }
    if ([payload[@"final"] boolValue]) {
      [state[@"findTokens"] removeObjectForKey:nativeID];
      if ([state[@"findRequests"][tabID] isEqualToString:nativeID])
        [state[@"findRequests"] removeObjectForKey:tabID];
    }
    return;
  }
  if (event->kind == SHAAR_EVENT_TAB && [payload[@"kind"] isEqual:@"opened"]) {
    [self receiveOpenedPrivateTabID:tabID windowID:windowID contextID:contextID payload:payload];
    return;
  }
  if (event->kind == SHAAR_EVENT_TAB && [payload[@"kind"] isEqual:@"activationRequested"]) {
    if ([self privateTabOwned:tabID windowID:windowID contextID:contextID] &&
        [payload[@"schemaVersion"] isEqual:@1] && self.onPrivateTabActivationRequest)
      self.onPrivateTabActivationRequest(contextID, windowID, tabID);
    return;
  }
  if (event->kind == SHAAR_EVENT_TAB && [payload[@"kind"] isEqual:@"fullscreen"]) {
    if ([self privateTabPresent:tabID windowID:windowID contextID:contextID] &&
        [payload[@"schemaVersion"] isEqual:@1] && PrivateIsJSONBoolean(payload[@"active"]) &&
        self.onPrivateTabFullscreenChanged) {
      self.onPrivateTabFullscreenChanged(contextID, windowID, tabID, [payload[@"active"] boolValue]);
    }
    return;
  }
  if (event->kind == SHAAR_EVENT_TAB && [payload[@"kind"] isEqual:@"lifecycle"]) {
    if ([self privateTabPresent:tabID windowID:windowID contextID:contextID] &&
        self.onPrivateTabLifecycle) {
      NSString *state = [payload[@"state"] isKindOfClass:NSString.class] ? payload[@"state"] : @"";
      self.onPrivateTabLifecycle(contextID, windowID, tabID, state,
                                 [payload[@"audible"] boolValue], [payload[@"capturing"] boolValue]);
    }
    return;
  }
  if (event->kind == SHAAR_EVENT_TAB && [payload[@"kind"] isEqual:@"closed"]) {
    if ([state[@"tabs"][tabID][@"contextID"] isEqual:contextID])
      [self finishPrivateTabID:tabID];
    return;
  }
  if (event->kind == SHAAR_EVENT_WINDOW && [payload[@"kind"] isEqual:@"closed"]) {
    if ([state[@"windows"][windowID][@"contextID"] isEqual:contextID])
      [self finishPrivateWindowID:windowID];
    return;
  }
  if (event->kind == SHAAR_EVENT_MEDIA && [payload[@"kind"] isEqual:@"pip_changed"]) {
    // Private windows have no controls of Shaar, which do this for other windows. Chromium sends
    // this only for a video, and shows the window first.
    if (![self privateTabOwned:tabID windowID:windowID contextID:contextID] ||
        ![payload[@"schemaVersion"] isEqual:@1]) return;
    BOOL active = [payload[@"state"] isEqual:@"inPictureInPicture"];
    if (!active && ![payload[@"state"] isEqual:@"none"]) return;
    NSWindow *video = active ? [self visiblePictureInPictureVideoWindow] : nil;
    if (self.onPrivateVideoChanged)
      self.onPrivateVideoChanged(contextID, windowID, tabID, video);
    else if (video)
      ARCShowVideoWindowOverFullscreenApps(video);
    return;
  }
  if (event->kind == SHAAR_EVENT_MEDIA && [payload[@"kind"] isEqual:@"state_changed"]) {
    if (![self privateTabPresent:tabID windowID:windowID contextID:contextID]) return;
    // Keep one bit with the private tab. Never publish its metadata to regular media controls.
    NSDictionary *media = [payload[@"state"] isKindOfClass:NSDictionary.class] ? payload[@"state"] : nil;
    BOOL playing = [payload[@"schemaVersion"] isEqual:@1] &&
        [media[@"playbackState"] isEqual:@"playing"] && [media[@"tabMuted"] isEqual:@NO] &&
        ![media[@"silent"] isEqual:@YES] && ![media[@"pageVolume"] isEqual:@0];
    state[@"tabs"][tabID][@"playingUnmuted"] = @(playing);
    return;
  }
  if (event->kind == SHAAR_EVENT_MEDIA) {
    if ([self privateTabPresent:tabID windowID:windowID contextID:contextID] &&
        [payload[@"schemaVersion"] isEqual:@1] &&
        [payload[@"kind"] isEqualToString:@"capture_changed"] &&
        self.onPrivateMediaAccess) {
      NSNumber *camera = payload[@"camera"];
      NSNumber *microphone = payload[@"microphone"];
      NSNumber *screen = payload[@"screen"];
      if (PrivateIsJSONBoolean(camera) && PrivateIsJSONBoolean(microphone) &&
          PrivateIsJSONBoolean(screen)) {
        self.onPrivateMediaAccess(contextID, windowID, tabID, @{
          @"camera": camera, @"microphone": microphone, @"screen": screen});
      }
    }
    return;
  }
  if (event->kind != SHAAR_EVENT_NAVIGATION ||
      ![self privateTabPresent:tabID windowID:windowID contextID:contextID]) return;
  NSDictionary *failure = [payload[@"failure"] isKindOfClass:NSDictionary.class]
      ? payload[@"failure"] : nil;
  if ([failure[@"descriptionCode"] isEqual:@"renderer_gone"] && self.onPrivateTabFullscreenChanged)
    self.onPrivateTabFullscreenChanged(contextID, windowID, tabID, NO);
  if ([payload[@"phase"] isEqual:@"stopped"] &&
      [failure[@"descriptionCode"] isEqual:@"cancelled"]) return;
  NSMutableDictionary *tab = state[@"tabs"][tabID];
  NSString *url = [payload[@"url"] isKindOfClass:NSString.class] ? payload[@"url"] : tab[@"url"];
  tab[@"url"] = url ?: @"about:blank";
  tab[@"loading"] = payload[@"loading"] ?: @NO;
  tab[@"navigationPhase"] = payload[@"phase"] ?: @"unknown";
  if (payload[@"failure"]) tab[@"navigationFailure"] = payload[@"failure"];
  tab[@"canGoBack"] = payload[@"canGoBack"] ?: @NO;
  tab[@"canGoForward"] = payload[@"canGoForward"] ?: @NO;
  if (self.onPrivateTabChanged)
    self.onPrivateTabChanged(contextID, windowID, tabID, tab[@"url"],
      [payload[@"title"] isKindOfClass:NSString.class] ? payload[@"title"] : @"",
      [payload[@"loading"] boolValue], [payload[@"canGoBack"] boolValue],
      [payload[@"canGoForward"] boolValue]);
  if ([payload[@"phase"] isEqual:@"committed"] && self.onPrivateDocumentCommitted)
    self.onPrivateDocumentCommitted(contextID, windowID, tabID,
                                    payload[@"sameDocument"] == (__bridge id)kCFBooleanTrue);
  if (payload[@"failure"] && self.onPrivateNavigationFailed)
    self.onPrivateNavigationFailed(contextID, windowID, tabID,
      @"Private navigation failed.");
}

@end
