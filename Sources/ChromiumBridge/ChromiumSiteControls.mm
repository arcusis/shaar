// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "ChromiumRuntimeInternal.h"
#import "ChromiumShaarFeatureTransport.h"
#import <objc/runtime.h>

// An engine that does not answer clears the data all the same. Wait briefly, then finish
// through DevTools. An engine that answers gets time for a large cache.
static const NSTimeInterval ARCSilentClearingLimit = 3;
static const NSTimeInterval ARCDataClearingLimit = 60;

NSErrorDomain const ARCDataClearingErrorDomain = @"com.arcusis.browser.chromium.clearing";

static NSError *ARCClearingNotConfirmed(void) {
  NSString *message = ARCBridgeError(
      @"Shaar could not confirm that the data was cleared. It may still be clearing.").localizedDescription;
  return [NSError errorWithDomain:ARCDataClearingErrorDomain code:ARCDataClearingErrorNotConfirmed
                        userInfo:@{NSLocalizedDescriptionKey: message}];
}

typedef void (^ARCSiteCompletion)(NSError *error);

@interface ARCShaarRuntime (SiteControls)
/// Seconds to wait for the engine's answer to a clearing.
- (NSTimeInterval)shaarDataClearingLimit;
- (void)shaarClearBrowsingDataTypes:(NSArray<NSString *> *)types
                         profileID:(NSString *)profileID
                       failureText:(NSString *)failureText
                          fallback:(void (^)(ARCSiteCompletion done))fallback
                        completion:(ARCSiteCompletion)completion;
- (void)shaarSetCacheDisabled:(BOOL)disabled forTabIDs:(NSArray<NSString *> *)tabIDs
                       index:(NSUInteger)index applied:(NSUInteger)applied
                  completion:(ARCSiteCompletion)completion;
- (void)shaarFallbackClearProfileSiteDataForProfileID:(NSString *)profileID
                                          completion:(ARCSiteCompletion)completion;
- (void)shaarExpirePageStorageForTabIDs:(NSArray<NSString *> *)tabIDs
                                 index:(NSUInteger)index
                            completion:(ARCSiteCompletion)completion;
- (void)shaarDeleteJarCookies:(NSArray *)cookies atIndex:(NSUInteger)index
                       tabID:(NSString *)tabID profileID:(NSString *)profileID
                    windowID:(NSString *)windowID completion:(ARCSiteCompletion)completion;
@end

static BOOL ARCIsSiteOrigin(NSString *origin) {
  if (![origin isKindOfClass:NSString.class] || origin.length > 2048) return NO;
  NSURLComponents *components = [NSURLComponents componentsWithString:origin];
  NSString *scheme = components.scheme.lowercaseString;
  return ([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"]) && components.host.length &&
    !components.user && !components.password && !components.query && !components.fragment &&
    (components.path.length == 0 || [components.path isEqualToString:@"/"]);
}

static NSError *ARCServiceFailure(NSDictionary *result, NSString *message) {
  return result[@"error"] || ![result[@"ok"] isEqual:@YES] ? ARCBridgeError(message) : nil;
}

static const void *ShaarCookiePolicyCacheKey = &ShaarCookiePolicyCacheKey;

static NSMutableDictionary<NSString *, NSNumber *> *ShaarCookiePolicyCache(ARCShaarRuntime *runtime) {
  NSMutableDictionary *cache = objc_getAssociatedObject(runtime, ShaarCookiePolicyCacheKey);
  if (!cache) {
    cache = [NSMutableDictionary dictionary];
    objc_setAssociatedObject(runtime, ShaarCookiePolicyCacheKey, cache, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return cache;
}

static const void *ShaarManagedCookiePolicyCacheKey = &ShaarManagedCookiePolicyCacheKey;

static NSMutableDictionary<NSString *, NSNumber *> *ShaarManagedCookiePolicyCache(ARCShaarRuntime *runtime) {
  NSMutableDictionary *cache = objc_getAssociatedObject(runtime, ShaarManagedCookiePolicyCacheKey);
  if (!cache) {
    cache = [NSMutableDictionary dictionary];
    objc_setAssociatedObject(runtime, ShaarManagedCookiePolicyCacheKey, cache, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return cache;
}

@implementation ARCShaarRuntime (SiteControls)

- (void)shaarPrimeSiteControlsForProfileID:(NSString *)profileID completion:(void (^)(void))completion {
  [self refreshThirdPartyCookiePolicyForProfileID:profileID completion:completion];
}

- (void)refreshThirdPartyCookiePolicyForProfileID:(NSString *)profileID completion:(void (^)(void))completion {
  [self shaarSubmit:SHAAR_OP_THIRD_PARTY_COOKIES_GET profileID:profileID tabID:nil
           payload:@{@"schemaVersion": @1} completion:^(NSDictionary *result, NSError *error) {
    NSNumber *blocked = result[@"blocked"];
    NSNumber *managed = result[@"managed"];
    if (!error && [blocked isKindOfClass:NSNumber.class] && [managed isKindOfClass:NSNumber.class]) {
      ShaarCookiePolicyCache(self)[profileID] = blocked;
      ShaarManagedCookiePolicyCache(self)[profileID] = managed;
    } else {
      [ShaarCookiePolicyCache(self) removeObjectForKey:profileID];
      [ShaarManagedCookiePolicyCache(self) removeObjectForKey:profileID];
    }
    completion();
  }];
}

- (void)clearProfileSiteDataForProfileID:(NSString *)profileID completion:(void (^)(NSError *))completion {
  [self shaarClearBrowsingDataTypes:@[@"siteData"] profileID:profileID
                       failureText:@"Site data was not fully cleared."
                          fallback:^(ARCSiteCompletion done) {
    [self shaarFallbackClearProfileSiteDataForProfileID:profileID completion:done];
  } completion:completion];
}

- (void)sitePermissionOriginsForProfileID:(NSString *)profileID
                              completion:(void (^)(NSArray<NSString *> *, NSError *))completion {
  [self shaarSubmit:SHAAR_OP_SITE_SETTINGS_ORIGINS profileID:profileID tabID:nil
           payload:@{@"schemaVersion": @1} completion:^(NSDictionary *result, NSError *error) {
    NSArray *origins = result[@"origins"];
    if (error || ![origins isKindOfClass:NSArray.class]) {
      completion(nil, error ?: ARCBridgeError(@"Site permissions could not be read for this profile."));
      return;
    }
    for (id origin in origins) if (!ARCIsSiteOrigin(origin)) {
      completion(nil, ARCBridgeError(@"Site permissions could not be read for this profile."));
      return;
    }
    completion(origins, nil);
  }];
}

- (void)resetSitePermissionsForOrigin:(NSString *)origin profileID:(NSString *)profileID
                           completion:(void (^)(NSError *))completion {
  if (!ARCIsSiteOrigin(origin)) { completion(ARCBridgeError(@"Invalid site setting.")); return; }
  [self shaarSubmit:SHAAR_OP_SITE_SETTINGS_RESET profileID:profileID tabID:nil
           payload:@{@"schemaVersion": @1, @"origin": origin}
        completion:^(NSDictionary *result, NSError *error) { completion(error); }];
}

- (NSNumber *)thirdPartyCookiesBlockedForProfileID:(NSString *)profileID {
  return [self shaarHasProfileID:profileID] ? ShaarCookiePolicyCache(self)[profileID] : nil;
}

- (NSNumber *)thirdPartyCookiesManagedForProfileID:(NSString *)profileID {
  return [self shaarHasProfileID:profileID] ? ShaarManagedCookiePolicyCache(self)[profileID] : nil;
}

- (void)setThirdPartyCookiesBlocked:(BOOL)blocked profileID:(NSString *)profileID
                         completion:(void (^)(NSError *))completion {
  [self shaarSubmit:SHAAR_OP_THIRD_PARTY_COOKIES_SET profileID:profileID tabID:nil
           payload:@{@"schemaVersion": @1, @"blocked": @(blocked)}
        completion:^(NSDictionary *result, NSError *error) {
    NSNumber *effective = result[@"blocked"];
    NSNumber *managed = result[@"managed"];
    if (!error && [effective isKindOfClass:NSNumber.class] &&
        [managed isKindOfClass:NSNumber.class] && effective.boolValue == blocked) {
      ShaarCookiePolicyCache(self)[profileID] = effective;
      ShaarManagedCookiePolicyCache(self)[profileID] = managed;
    }
    completion(error ?: (effective && managed && effective.boolValue == blocked
        ? nil : ARCBridgeError(@"The cookie policy was not saved.")));
  }];
}

- (void)deleteEngineProfileID:(NSString *)profileID completion:(void (^)(NSError *))completion {
  NSString *validated = ARCValidatedProfileID(profileID);
  if (!validated) {
    completion(ARCBridgeError(@"Close private windows before deleting this profile."));
    return;
  }
  if (![self shaarDeleteProfileID:validated completion:completion]) {
    completion(ARCBridgeError(@"Close private windows before deleting this profile."));
    return;
  }
  [ShaarCookiePolicyCache(self) removeObjectForKey:validated];
  [ShaarManagedCookiePolicyCache(self) removeObjectForKey:validated];
  if (![validated isEqualToString:profileID]) {
    [ShaarCookiePolicyCache(self) removeObjectForKey:profileID];
    [ShaarManagedCookiePolicyCache(self) removeObjectForKey:profileID];
  }
}

- (NSDictionary<NSString *, id> *)securityInfoForTabID:(NSString *)tabID profileID:(NSString *)profileID {
  return [self shaarSecurityInfoForTabID:tabID profileID:profileID];
}

- (void)siteSettingsForOrigin:(NSString *)origin profileID:(NSString *)profileID
                   completion:(void (^)(NSDictionary<NSString *, NSDictionary *> *, NSError *))completion {
  if (!ARCIsSiteOrigin(origin)) { completion(nil, ARCBridgeError(@"Site settings need a web address.")); return; }
  [self shaarSubmit:SHAAR_OP_SITE_SETTINGS_GET profileID:profileID tabID:nil
           payload:@{@"schemaVersion": @1, @"origin": origin}
        completion:^(NSDictionary *result, NSError *error) {
    NSDictionary *settings = result[@"settings"];
    completion([settings isKindOfClass:NSDictionary.class] ? settings : nil,
               error ?: ([settings isKindOfClass:NSDictionary.class] ? nil : ARCBridgeError(@"Site settings could not be read for this profile.")));
  }];
}

- (void)setSiteSetting:(NSString *)type value:(NSString *)value origin:(NSString *)origin
             profileID:(NSString *)profileID completion:(void (^)(NSError *))completion {
  if (!ARCIsSiteOrigin(origin) || ![type isKindOfClass:NSString.class] || type.length > 64 ||
      ![@[@"allow", @"block", @"ask", @"default"] containsObject:value]) {
    completion(ARCBridgeError(@"Invalid site setting.")); return;
  }
  [self shaarSubmit:SHAAR_OP_SITE_SETTINGS_SET profileID:profileID tabID:nil
           payload:@{@"schemaVersion": @1, @"origin": origin, @"type": type, @"value": value}
        completion:^(NSDictionary *result, NSError *error) { completion(error); }];
}

- (void)clearSiteDataForOrigin:(NSString *)origin profileID:(NSString *)profileID
                    completion:(void (^)(NSError *))completion {
  if (!ARCIsSiteOrigin(origin)) { completion(ARCBridgeError(@"Site data needs a web address.")); return; }
  [self shaarSubmit:SHAAR_OP_SITE_DATA_CLEAR profileID:profileID tabID:nil
           payload:@{@"schemaVersion": @1, @"origin": origin}
        completion:^(NSDictionary *result, NSError *error) {
    completion(error ?: ([result[@"complete"] isEqual:@YES] ? nil : ARCBridgeError(@"Site data was not fully cleared.")));
  }];
}

- (void)clearCacheForProfileID:(NSString *)profileID completion:(void (^)(NSError *))completion {
  [self shaarClearBrowsingDataTypes:@[@"cache"] profileID:profileID
                       failureText:@"The cache was not cleared."
                          fallback:^(ARCSiteCompletion done) {
    NSArray<NSString *> *tabIDs = [self shaarTabIDsForProfileID:profileID];
    __weak ARCShaarRuntime *weakSelf = self;
    [self shaarSetCacheDisabled:YES forTabIDs:tabIDs index:0 applied:0 completion:^(NSError *err) {
      if (!err) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC),
                       dispatch_get_main_queue(), ^{
          [weakSelf shaarSetCacheDisabled:NO forTabIDs:tabIDs index:0 applied:0
                               completion:^(NSError *ignored) { (void)ignored; }];
        });
      }
      done(err);
    }];
  } completion:completion];
}

- (void)clearCookiesForTabID:(NSString *)tabID profileID:(NSString *)profileID
                  completion:(void (^)(NSError *))completion {
  NSDictionary *security = [self shaarSecurityInfoForTabID:tabID profileID:profileID];
  NSString *origin = security[@"origin"];
  NSString *windowID = [self windowIDForTabID:tabID];
  if (!ARCIsSiteOrigin(origin) || !windowID.length) {
    completion(ARCBridgeError(@"Cookies can only be cleared for a web page."));
    return;
  }
  // Engines before ABI minor 30 do not answer SHAAR_OP_SITE_COOKIES_CLEAR.
  // Network.getCookies / deleteCookies uses the DevTools path that does reply.
  [self shaarDevToolsCall:@"Network.getCookies" params:@{@"urls": @[origin]}
              capability:SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER tabID:tabID
               profileID:profileID windowID:windowID
              completion:^(NSDictionary *result, NSError *error) {
    NSArray *cookies = [result[@"cookies"] isKindOfClass:NSArray.class] ? result[@"cookies"] : @[];
    if (error) {
      completion(error);
      return;
    }
    [self shaarDeleteDevToolsCookies:cookies atIndex:0 origin:origin tabID:tabID
                          profileID:profileID windowID:windowID completion:completion];
  }];
}

- (void)shaarDeleteDevToolsCookies:(NSArray *)cookies atIndex:(NSUInteger)index
                           origin:(NSString *)origin tabID:(NSString *)tabID
                        profileID:(NSString *)profileID windowID:(NSString *)windowID
                       completion:(void (^)(NSError *))completion {
  if (index >= cookies.count) {
    completion(nil);
    return;
  }
  NSDictionary *cookie = [cookies[index] isKindOfClass:NSDictionary.class] ? cookies[index] : nil;
  NSString *name = [cookie[@"name"] isKindOfClass:NSString.class] ? cookie[@"name"] : nil;
  if (!name.length) {
    completion(ARCBridgeError(@"Some cookies were not cleared."));
    return;
  }
  NSMutableDictionary *params = [@{@"name": name, @"url": origin} mutableCopy];
  if ([cookie[@"domain"] isKindOfClass:NSString.class]) params[@"domain"] = cookie[@"domain"];
  if ([cookie[@"path"] isKindOfClass:NSString.class]) params[@"path"] = cookie[@"path"];
  [self shaarDevToolsCall:@"Network.deleteCookies" params:params
              capability:SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER tabID:tabID
               profileID:profileID windowID:windowID
              completion:^(NSDictionary *result, NSError *error) {
    (void)result;
    if (error) {
      completion(error);
      return;
    }
    [self shaarDeleteDevToolsCookies:cookies atIndex:index + 1 origin:origin tabID:tabID
                          profileID:profileID windowID:windowID completion:completion];
  }];
}

- (NSTimeInterval)shaarDataClearingLimit {
  return self.answersDataClearing ? ARCDataClearingLimit : ARCSilentClearingLimit;
}

/// `fallback` runs only for an engine that does not answer. An answer after the limit is
/// ignored, so the completion runs once.
- (void)shaarClearBrowsingDataTypes:(NSArray<NSString *> *)types
                         profileID:(NSString *)profileID
                       failureText:(NSString *)failureText
                          fallback:(void (^)(ARCSiteCompletion))fallback
                        completion:(ARCSiteCompletion)completion {
  const BOOL answers = self.answersDataClearing;
  __block BOOL settled = NO;
  BOOL accepted = [self shaarSubmit:SHAAR_OP_BROWSING_DATA_CLEAR profileID:profileID tabID:nil
           payload:@{@"schemaVersion": @1, @"types": types}
        completion:^(NSDictionary *result, NSError *error) {
    void (^apply)(void) = ^{
      if (settled) return;
      settled = YES;
      completion(error ?: ([result[@"complete"] isEqual:@YES] ? nil : ARCBridgeError(failureText)));
    };
    if (NSThread.isMainThread) apply();
    else dispatch_async(dispatch_get_main_queue(), apply);
  }];
  if (!accepted || settled) return;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self.shaarDataClearingLimit * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
    if (settled) return;
    settled = YES;
    if (answers) completion(ARCClearingNotConfirmed());
    else fallback(completion);
  });
}

- (void)shaarSetCacheDisabled:(BOOL)disabled forTabIDs:(NSArray<NSString *> *)tabIDs
                       index:(NSUInteger)index applied:(NSUInteger)applied
                  completion:(ARCSiteCompletion)completion {
  if (index >= tabIDs.count) {
    completion(applied ? nil : ARCBridgeError(@"The cache was not cleared."));
    return;
  }
  NSString *tabID = tabIDs[index];
  NSString *profileID = [self profileIDForTabID:tabID];
  NSString *windowID = [self windowIDForTabID:tabID];
  if (!profileID.length || !windowID.length) {
    [self shaarSetCacheDisabled:disabled forTabIDs:tabIDs index:index + 1 applied:applied
                    completion:completion];
    return;
  }
  [self shaarDevToolsCall:@"Network.setCacheDisabled"
                  params:@{@"cacheDisabled": @(disabled)}
              capability:SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER tabID:tabID
               profileID:profileID windowID:windowID
              completion:^(NSDictionary *result, NSError *error) {
    (void)result;
    BOOL gone = error && [error.localizedDescription containsString:@"no longer available"];
    if (error && !gone) {
      completion(error);
      return;
    }
    [self shaarSetCacheDisabled:disabled forTabIDs:tabIDs index:index + 1
                        applied:applied + (error ? 0 : 1) completion:completion];
  }];
}

- (void)shaarFallbackClearProfileSiteDataForProfileID:(NSString *)profileID
                                          completion:(ARCSiteCompletion)completion {
  NSArray<NSString *> *tabIDs = [self shaarTabIDsForProfileID:profileID];
  if (!tabIDs.count) {
    completion(ARCBridgeError(@"Site data was not fully cleared."));
    return;
  }
  [self shaarExpirePageStorageForTabIDs:tabIDs index:0 completion:^(NSError *error) {
    if (error) {
      completion(error);
      return;
    }
    NSString *tabID = tabIDs.firstObject;
    NSString *storedProfile = [self profileIDForTabID:tabID];
    NSString *windowID = [self windowIDForTabID:tabID];
    [self shaarDevToolsCall:@"Network.getCookies" params:@{}
                capability:SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER tabID:tabID
                 profileID:storedProfile windowID:windowID
                completion:^(NSDictionary *result, NSError *cookieError) {
      NSArray *cookies = [result[@"cookies"] isKindOfClass:NSArray.class] ? result[@"cookies"] : @[];
      if (cookieError) {
        completion(cookieError);
        return;
      }
      [self shaarDeleteJarCookies:cookies atIndex:0 tabID:tabID profileID:storedProfile
                         windowID:windowID completion:completion];
    }];
  }];
}

- (void)shaarExpirePageStorageForTabIDs:(NSArray<NSString *> *)tabIDs
                                 index:(NSUInteger)index
                            completion:(ARCSiteCompletion)completion {
  if (index >= tabIDs.count) {
    completion(nil);
    return;
  }
  NSString *script =
    @"(()=>{try{document.cookie.split(';').forEach(function(part){"
     "var name=part.split('=')[0].replace(/^\\s+|\\s+$/g,'');"
     "if(!name)return;"
     "document.cookie=name+'=; Path=/; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT';"
     "document.cookie=name+'=; Path=/; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT; SameSite=Lax';"
     "});localStorage.clear();sessionStorage.clear();}catch(e){return false;}return true;})()";
  [self evaluateInTabID:tabIDs[index] script:script completion:^(NSString *json) {
    if (!json) {
      completion(ARCBridgeError(@"Site data was not fully cleared."));
      return;
    }
    [self shaarExpirePageStorageForTabIDs:tabIDs index:index + 1 completion:completion];
  }];
}

- (void)shaarDeleteJarCookies:(NSArray *)cookies atIndex:(NSUInteger)index
                       tabID:(NSString *)tabID profileID:(NSString *)profileID
                    windowID:(NSString *)windowID completion:(ARCSiteCompletion)completion {
  if (index >= cookies.count) {
    completion(nil);
    return;
  }
  NSDictionary *cookie = [cookies[index] isKindOfClass:NSDictionary.class] ? cookies[index] : nil;
  NSString *name = [cookie[@"name"] isKindOfClass:NSString.class] ? cookie[@"name"] : nil;
  NSString *domain = [cookie[@"domain"] isKindOfClass:NSString.class] ? cookie[@"domain"] : nil;
  NSString *path = [cookie[@"path"] isKindOfClass:NSString.class] ? cookie[@"path"] : nil;
  if (!name.length || !domain.length) {
    completion(ARCBridgeError(@"Some cookies were not cleared."));
    return;
  }
  NSMutableDictionary *params = [@{@"name": name, @"domain": domain} mutableCopy];
  if (path.length) params[@"path"] = path;
  [self shaarDevToolsCall:@"Network.deleteCookies" params:params
              capability:SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER tabID:tabID
               profileID:profileID windowID:windowID
              completion:^(NSDictionary *result, NSError *error) {
    (void)result;
    if (error) {
      completion(error);
      return;
    }
    [self shaarDeleteJarCookies:cookies atIndex:index + 1 tabID:tabID profileID:profileID
                       windowID:windowID completion:completion];
  }];
}

@end
