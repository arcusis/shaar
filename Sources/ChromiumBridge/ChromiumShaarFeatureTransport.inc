// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Included by ChromiumShaarBackend.mm so feature operations use its owned ABI
// handles and symbol table without duplicating engine state.
#import "ChromiumShaarFeatureTransport.h"
#import "ChromiumShaarReplyRegistry.h"

@implementation ARCShaarRuntime (FeatureTransport)

- (NSString *)shaarResolvedProfileKeyForID:(NSString *)profileID {
  if (!_shaarEngine || !profileID.length) return nil;
  if (_shaarProfiles[profileID]) return profileID;
  for (NSString *key in _shaarProfiles) {
    if ([key caseInsensitiveCompare:profileID] == NSOrderedSame) return key;
  }
  return nil;
}

- (BOOL)shaarHasProfileID:(NSString *)profileID {
  return [self shaarResolvedProfileKeyForID:profileID] != nil;
}

- (NSString *)shaarProfileIDForTabID:(NSString *)tabID {
  return _shaarEngine && _shaarTabs[tabID] ? _shaarTabProfiles[tabID] : nil;
}

- (NSString *)shaarProfileIDForNativeID:(NSString *)nativeID {
  return [self shaarResolvedProfileKeyForID:nativeID];
}

- (BOOL)shaarHasTabID:(NSString *)tabID profileID:(NSString *)profileID selected:(BOOL)selected {
  NSString *resolvedProfileID = [self shaarResolvedProfileKeyForID:profileID];
  NSString *windowID = _shaarTabWindows[tabID];
  if (!resolvedProfileID || !_shaarTabs[tabID] || !_shaarWindows[windowID] ||
      ![_shaarTabProfiles[tabID] isEqualToString:resolvedProfileID]) return NO;
  return !selected || [_shaarSelectedTabs[windowID] isEqualToString:tabID];
}

- (BOOL)shaarSubmit:(shaar_operation)operation profileID:(NSString *)profileID
              tabID:(NSString *)tabID payload:(NSDictionary *)payload
         completion:(void (^)(NSDictionary *, NSError *))completion {
  NSString *resolvedProfileID = [self shaarResolvedProfileKeyForID:profileID];
  shaar_profile *profile = resolvedProfileID
      ? (shaar_profile *)_shaarProfiles[resolvedProfileID].pointerValue : nullptr;
  NSString *windowID = tabID ? _shaarTabWindows[tabID] : nil;
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  shaar_tab *tab = (shaar_tab *)_shaarTabs[tabID].pointerValue;
  NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
  if (!_shaarEngine || !profile || (tabID && (!window || !tab ||
      ![_shaarTabProfiles[tabID] isEqualToString:resolvedProfileID])) || !json) {
    if (completion) completion(nil, ShaarError(@"Shaar feature scope is unavailable."));
    return NO;
  }
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = profile;
  shaar_error error = EmptyError();
  uintptr_t token = 0;
  if (completion) {
    void (^reply)(NSDictionary *, NSError *) = [completion copy];
    token = ARCShaarRepliesInternal::ShaarReplies().Insert(^(const shaar_result *result) {
        if (!result) { reply(nil, ShaarError(@"Shaar feature operation failed.")); return; }
        if (result->size < sizeof(*result) || result->error.size < sizeof(result->error)) {
          reply(nil, ShaarError(@"Shaar feature operation returned an invalid result.")); return;
        }
        if (result->error.code != SHAAR_OK) { reply(nil, ShaarError(@"Shaar feature operation failed.")); return; }
        NSData *data = [NSData dataWithBytes:result->payload_json.data ?: "" length:result->payload_json.size];
        id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        reply([value isKindOfClass:NSDictionary.class] ? value : @{}, nil);
      });
  }
  void *context = reinterpret_cast<void *>(token);
  shaar_error_code status = _symbols.submit(
      _shaarEngine, scope, window, tab, operation,
      {(const char *)json.bytes, json.length}, _nextRequestID++,
      ARCShaarRepliesInternal::ShaarReplyCallback, context, &error);
  if (status == SHAAR_OK) return YES;
  if (token) ARCShaarRepliesInternal::ShaarReplies().Take(token);
  if (_shaarTesting) {
    fprintf(stderr, "Shaar feature submit rejected: operation=%d status=%d native=%d\n",
            (int)operation, (int)status, (int)error.code);
  }
  if (completion) completion(nil, ShaarStatusError(@"Shaar rejected the feature operation.", status));
  return NO;
}

static BOOL ShaarProfileDeleteErrorHasMessage(shaar_error_code status, const shaar_error &error,
                                              NSString *expected) {
  if (status != SHAAR_CONFLICT || !error.message.data || !error.message.size) return NO;
  NSString *message = [[NSString alloc] initWithBytes:error.message.data
                                               length:error.message.size
                                             encoding:NSUTF8StringEncoding];
  return [message isEqualToString:expected];
}

static BOOL ShaarProfileDeleteErrorIsTransientConflict(shaar_error_code status,
                                                       const shaar_error &error) {
  return ShaarProfileDeleteErrorHasMessage(status, error, @"profile still has a keep-alive") ||
         ShaarProfileDeleteErrorHasMessage(status, error, @"profile still owns browser windows");
}

- (BOOL)shaarReleaseInitialProfileKeepAliveForProfile:(shaar_profile *)profile {
  if (!_shaarEngine || !profile || !_symbols.tab_open || !_symbols.tab_close) return NO;
  shaar_window *window = (shaar_window *)_shaarWindows[_shaarPrimaryWindowID].pointerValue;
  if (!window) {
    for (NSValue *value in _shaarWindows.allValues) {
      window = (shaar_window *)value.pointerValue;
      if (window) break;
    }
  }
  if (!window) return NO;
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = profile;
  NSString *transientTabID = NSUUID.UUID.UUIDString;
  shaar_tab *tab = nullptr;
  shaar_error openError = EmptyError();
  const shaar_error_code openStatus = _symbols.tab_open(
      scope, window, Bytes(transientTabID), Bytes(@"about:blank"), 0, &tab, &openError);
  if (openStatus != SHAAR_OK || !tab) return NO;
  shaar_error closeError = EmptyError();
  return _symbols.tab_close(tab, &closeError) == SHAAR_OK;
}

- (void)shaarRetryDeleteProfileID:(NSString *)resolvedProfileID
                        waiterKey:(NSString *)waiterKey
                     attemptsLeft:(NSInteger)attemptsLeft {
  if (!_shaarProfileDeleteWaiters[waiterKey]) return;
  if (!_shaarEngine || _shaarQuitting) {
    void (^waiter)(NSError *) = _shaarProfileDeleteWaiters[waiterKey];
    [_shaarProfileDeleteWaiters removeObjectForKey:waiterKey];
    if (waiter) waiter(ARCBridgeError(@"Shaar engine is shutting down."));
    return;
  }
  shaar_profile *profile = (shaar_profile *)_shaarProfiles[resolvedProfileID].pointerValue;
  auto remove = _shaarLibrary ? (decltype(&shaar_profile_delete))dlsym(_shaarLibrary, "shaar_profile_delete") : nullptr;
  if (!profile || !remove) {
    void (^waiter)(NSError *) = _shaarProfileDeleteWaiters[waiterKey];
    [_shaarProfileDeleteWaiters removeObjectForKey:waiterKey];
    if (waiter) waiter(ARCBridgeError(@"Close private windows before deleting this profile."));
    return;
  }
  for (NSString *owner in _shaarTabProfiles.allValues) {
    if ([owner caseInsensitiveCompare:resolvedProfileID] == NSOrderedSame) {
      void (^waiter)(NSError *) = _shaarProfileDeleteWaiters[waiterKey];
      [_shaarProfileDeleteWaiters removeObjectForKey:waiterKey];
      if (waiter) waiter(ARCBridgeError(@"Close private windows before deleting this profile."));
      return;
    }
  }
  shaar_error error = EmptyError();
  const shaar_error_code status = remove(profile, &error);
  if (status == SHAAR_OK) {
    [_shaarProfiles removeObjectForKey:resolvedProfileID];
    return;
  }
  if (attemptsLeft > 0 && ShaarProfileDeleteErrorIsTransientConflict(status, error)) {
    __weak ARCShaarRuntime *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(50 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
      [weakSelf shaarRetryDeleteProfileID:resolvedProfileID
                                waiterKey:waiterKey
                             attemptsLeft:attemptsLeft - 1];
    });
    return;
  }
  void (^waiter)(NSError *) = _shaarProfileDeleteWaiters[waiterKey];
  [_shaarProfileDeleteWaiters removeObjectForKey:waiterKey];
  if (waiter) waiter(ARCBridgeError(@"Close private windows before deleting this profile."));
}

- (BOOL)shaarDeleteProfileID:(NSString *)profileID {
  return [self shaarDeleteProfileID:profileID completion:nil];
}

- (BOOL)shaarDeleteProfileID:(NSString *)profileID completion:(void (^)(NSError *))completion {
  NSString *resolvedProfileID = [self shaarResolvedProfileKeyForID:profileID];
  shaar_profile *profile = resolvedProfileID
      ? (shaar_profile *)_shaarProfiles[resolvedProfileID].pointerValue : nullptr;
  if (!profile || !_shaarEngine) return NO;
  for (NSString *owner in _shaarTabProfiles.allValues)
    if ([owner caseInsensitiveCompare:resolvedProfileID] == NSOrderedSame) return NO;
  auto remove = _shaarLibrary ? (decltype(&shaar_profile_delete))dlsym(_shaarLibrary, "shaar_profile_delete") : nullptr;
  shaar_error error = EmptyError();
  NSString *waiterKey = resolvedProfileID.uppercaseString;
  if (_shaarProfileDeleteWaiters[waiterKey]) return NO;
  if (completion) _shaarProfileDeleteWaiters[waiterKey] = [completion copy];
  const shaar_error_code status = remove ? remove(profile, &error) : SHAAR_NOT_READY;
  if (status == SHAAR_OK) {
    [_shaarProfiles removeObjectForKey:resolvedProfileID];
    return YES;
  }
  if (completion && ShaarProfileDeleteErrorIsTransientConflict(status, error)) {
    if (ShaarProfileDeleteErrorHasMessage(status, error, @"profile still has a keep-alive") &&
        ![self shaarReleaseInitialProfileKeepAliveForProfile:profile]) {
      [_shaarProfileDeleteWaiters removeObjectForKey:waiterKey];
      return NO;
    }
    __weak ARCShaarRuntime *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(50 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
      [weakSelf shaarRetryDeleteProfileID:resolvedProfileID
                                waiterKey:waiterKey
                             attemptsLeft:40];
    });
    return YES;
  }
  [_shaarProfileDeleteWaiters removeObjectForKey:waiterKey];
  return NO;
}

- (NSDictionary *)shaarSecurityInfoForTabID:(NSString *)tabID profileID:(NSString *)profileID {
  NSString *resolvedProfileID = [self shaarResolvedProfileKeyForID:profileID];
  if (!resolvedProfileID || ![self shaarHasTabID:tabID profileID:resolvedProfileID selected:YES]) return nil;
  NSString *windowID = _shaarTabWindows[tabID];
  shaar_window *window = (shaar_window *)_shaarWindows[windowID].pointerValue;
  shaar_tab *tab = (shaar_tab *)_shaarTabs[tabID].pointerValue;
  shaar_profile *profile = (shaar_profile *)_shaarProfiles[resolvedProfileID].pointerValue;
  auto inspect = _shaarLibrary ? (decltype(&shaar_site_security_info))dlsym(_shaarLibrary, "shaar_site_security_info") : nullptr;
  if (!inspect || !window || !tab || !profile) return nil;
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = profile;
  shaar_bytes response = {};
  shaar_error error = EmptyError();
  if (inspect(_shaarEngine, scope, window, tab, &response, &error) != SHAAR_OK || !response.data)
    return nil;
  NSData *data = [NSData dataWithBytes:response.data length:response.size];
  id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

@end
