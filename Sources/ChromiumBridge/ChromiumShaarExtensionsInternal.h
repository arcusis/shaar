// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "include/ChromiumBridge.h"
#include "../../ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h"

NS_ASSUME_NONNULL_BEGIN

static inline BOOL ARCProfileIDsMatch(NSString * _Nullable lhs, NSString * _Nullable rhs) {
  return lhs.length > 0 && rhs.length > 0 &&
         [lhs caseInsensitiveCompare:rhs] == NSOrderedSame;
}

// Access to the Shaar runtime's owned handles stays inside ChromiumShaarBackend.mm.
@interface ARCShaarRuntime (ExtensionHandles)
- (BOOL)shaarSubmitExtensionOperation:(shaar_operation)operation
                           profileID:(NSString *)profileID
                               tabID:(NSString * _Nullable)tabID
                  allowsProfileOnly:(BOOL)allowsProfileOnly
                             payload:(NSDictionary *)payload
                          completion:(void (^ _Nullable)(NSString * _Nullable json, shaar_error_code code))completion;
/// Same submit, allowing a profile-only scope. On a synchronous refusal, writes the engine
/// code and returns NO without calling the completion.
- (BOOL)shaarSubmitExtensionOperation:(shaar_operation)operation
                           profileID:(NSString *)profileID
                               tabID:(NSString * _Nullable)tabID
                  allowsProfileOnly:(BOOL)allowsProfileOnly
                             payload:(NSDictionary *)payload
                          completion:(void (^ _Nullable)(NSString * _Nullable json, shaar_error_code code))completion
                            syncCode:(shaar_error_code * _Nullable)syncCode;
/// Tab-scoped submit. On a synchronous refusal, writes the engine code and returns NO
/// without calling the completion. A NULL code keeps the older refusal path.
- (BOOL)shaarSubmitExtensionOperation:(shaar_operation)operation
                           profileID:(NSString *)profileID
                               tabID:(NSString * _Nullable)tabID
                             payload:(NSDictionary *)payload
                          completion:(void (^ _Nullable)(NSString * _Nullable json, shaar_error_code code))completion
                            syncCode:(shaar_error_code * _Nullable)syncCode;
- (BOOL)shaarOwnsSelectedTabID:(NSString *)tabID profileID:(NSString *)profileID;
- (nullable NSString *)shaarProfileIDForTabID:(NSString *)tabID;
- (nullable NSString *)shaarWindowIDForTabID:(NSString *)tabID;
- (nullable NSURL *)shaarProfileDirectoryForID:(NSString *)profileID;
- (nullable NSView *)shaarExtensionPopupViewForID:(NSString *)popupID
                                         windowID:(NSString *)windowID;
- (void)shaarReconcileExtensionPopupForWindowID:(NSString *)windowID
                                  selectedTabID:(nullable NSString *)tabID
                                      profileID:(nullable NSString *)profileID;
- (nullable NSString *)shaarSelectedTabIDForWindowID:(NSString *)windowID
                                           profileID:(NSString *)profileID
                                      excludingTabID:(NSString *)excludedTabID;
- (BOOL)shaarHasRemainingTabInWindowID:(NSString *)windowID
                             profileID:(NSString *)profileID
                        excludingTabID:(NSString *)excludedTabID;
- (void)shaarExtensionEvent:(const shaar_event *)event payload:(NSDictionary *)payload;
/// `installCompleted` or `installFailed` for a global extension the engine installed on its own.
- (void)shaarSharedExtensionInstallEvent:(nullable NSString *)kind
                                 payload:(NSDictionary *)payload
                               profileID:(NSString *)profileID;
- (void)shaarForgetExtensionListForProfileID:(NSString *)profileID;
/// True when the loaded engine implements the global extension storage op (ABI minor 20).
- (BOOL)nativeGlobalExtensionsSupported;
@end

NS_ASSUME_NONNULL_END
