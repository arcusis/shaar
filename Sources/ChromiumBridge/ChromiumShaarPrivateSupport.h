// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "include/ChromiumBridge.h"

#include "../../ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h"

@interface ARCShaarRuntime (PrivateHandles)
- (shaar_engine *)privateEngineHandle;
- (uint64_t)nextPrivateDevToolsRequestID;
- (shaar_profile *)privateProfileHandleForID:(NSString *)profileID;
- (BOOL)privateIdentityOccupied:(NSString *)identity;
- (BOOL)isPrivateIdentity:(NSString *)identity;
- (BOOL)privateTabOwned:(NSString *)tabID windowID:(NSString *)windowID
             contextID:(NSString *)contextID;
- (BOOL)attachPrivateTab:(shaar_tab *)tab window:(shaar_window *)window;
- (NSView *)hostViewOfPrivateTab:(shaar_tab *)tab;
- (NSWindow *)nativeWindowOfPrivateWindow:(shaar_window *)window;
/// The live tab handle when `tabID` is the selected tab of its private window.
- (shaar_tab *)selectedPrivateTabHandleForID:(NSString *)tabID windowID:(NSString *)windowID
                                   contextID:(NSString *)contextID;
/// Takes ownership of a tab the engine reported as opened; null when it is gone.
- (shaar_tab *)claimOpenedPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID;
- (void)receivePrivateEvent:(const shaar_event *)event payload:(NSDictionary *)payload;
- (void)preparePrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                 contextID:(NSString *)contextID url:(NSString *)url;
- (void)revokePrivateCookiesForWindowID:(NSString *)windowID;
/// Sends the answer to the page. NO when the tab is not in a private window.
- (BOOL)answerPrivateLeaveQuestion:(NSDictionary *)payload tabID:(NSString *)tabID;
- (void)receivePrivateLeaveQuestion:(NSDictionary *)payload contextID:(NSString *)contextID
                          profileID:(NSString *)profileID windowID:(NSString *)windowID
                              tabID:(NSString *)tabID;
/// A quit waits for open questions, so none may outlive its page.
- (void)forgetLeaveQuestionsOfTabID:(NSString *)tabID;
@end

@interface ARCShaarRuntime (PictureInPictureWindow)
/// Chromium has one picture-in-picture window at a time. The caller knows that it shows a video.
- (NSWindow *)visiblePictureInPictureVideoWindow;
@end

NSMutableDictionary *ARCPrivateShaarState(ARCShaarRuntime *runtime);
/// Call it once, right after the session opened. A session that refuses stays without site data.
BOOL ARCPrivateShaarKeepSiteData(shaar_private_session *session);
void ARCClearPrivateShaarState(ARCShaarRuntime *runtime);
shaar_bytes ARCPrivateShaarBytes(NSString *value);
shaar_error ARCPrivateShaarEmptyError(void);
BOOL ARCPrivateShaarSubmit(ARCShaarRuntime *runtime, shaar_scope scope,
                           shaar_window *window, shaar_tab *tab,
                           shaar_operation operation, NSDictionary *payload,
                           void (^completion)(NSDictionary *reply),
                           uint64_t *requestIDOut = nullptr);
BOOL ARCPrivateShaarInstallTrackerRules(shaar_private_session *session);
