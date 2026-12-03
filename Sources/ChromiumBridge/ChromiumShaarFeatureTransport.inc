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

- (BOOL)shaarDeleteProfileID:(NSString *)profileID {
  return [self shaarDeleteProfileID:profileID completion:nil];
}

- (BOOL)shaarDeleteProfileID:(NSString *)profileID completion:(void (^)(NSError *))completion {
  NSString *resolvedProfileID = [self shaarResolvedProfileKeyForID:profileID];
  shaar_profile *profile = resolvedProfileID
      ? (shaar_profile *)_shaarProfiles[resolvedProfileID].pointerValue : nullptr;
  if (!profile || !_shaarEngine) return NO;
  for (NSString *owner in _shaarTabProfiles.allValues)
    if ([owner isEqualToString:resolvedProfileID]) return NO;
  auto remove = _shaarLibrary ? (decltype(&shaar_profile_delete))dlsym(_shaarLibrary, "shaar_profile_delete") : nullptr;
  shaar_error error = EmptyError();
  if (completion) _shaarProfileDeleteWaiters[resolvedProfileID] = [completion copy];
  const shaar_error_code status = remove ? remove(profile, &error) : SHAAR_NOT_READY;
  if (status != SHAAR_OK) {
    [_shaarProfileDeleteWaiters removeObjectForKey:resolvedProfileID];
    return NO;
  }
  [_shaarProfiles removeObjectForKey:resolvedProfileID];
  return YES;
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
