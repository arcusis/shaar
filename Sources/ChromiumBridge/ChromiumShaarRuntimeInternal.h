// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "include/ChromiumBridge.h"
#include "../../ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h"

// Build with the pinned 1.18 header while a newer loaded engine can provide 1.19.
#if SHAAR_ENGINE_ABI_MINOR >= 19
static constexpr shaar_operation kShaarOpTabExitFullscreen = SHAAR_OP_TAB_EXIT_FULLSCREEN;
#else
static constexpr shaar_operation kShaarOpTabExitFullscreen = static_cast<shaar_operation>(305);
#endif
static NSString *const kShaarLegacyFullscreenExit =
    @"if (document.fullscreenElement) void document.exitFullscreen()";

@interface ARCShaarRuntime (RuntimeInternal)
- (BOOL)nativeFullscreenExitSupported;
- (shaar_engine *)shaarEngineHandle;
- (uint64_t)nextRequestID;
- (shaar_profile *)shaarProfileHandleForID:(NSString *)profileID;
- (shaar_window *)shaarWindowHandleForID:(NSString *)windowID;
- (shaar_tab *)shaarTabHandleForID:(NSString *)tabID;
- (NSString *)shaarProfileIDForTabID:(NSString *)tabID;
- (NSString *)shaarWindowIDForTabID:(NSString *)tabID;
@end
