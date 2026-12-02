// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "include/ChromiumBridge.h"
#include "../../ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h"

@interface ARCShaarRuntime (RuntimeInternal)
- (shaar_engine *)shaarEngineHandle;
- (uint64_t)nextRequestID;
- (shaar_profile *)shaarProfileHandleForID:(NSString *)profileID;
- (shaar_window *)shaarWindowHandleForID:(NSString *)windowID;
- (shaar_tab *)shaarTabHandleForID:(NSString *)tabID;
- (NSString *)shaarProfileIDForTabID:(NSString *)tabID;
- (NSString *)shaarWindowIDForTabID:(NSString *)tabID;
@end
