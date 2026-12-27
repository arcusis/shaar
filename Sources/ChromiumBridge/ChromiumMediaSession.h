// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Main-world page script. It runs before page code in every frame, records the page's
/// Media Session action handlers and reports playback state, metadata and supported actions.
FOUNDATION_EXPORT NSString *ARCMediaSessionPageScript(void);

/// Reduces one versioned native Shaar media state to the app's media model payload.
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable ARCShaarMediaPublicState(
  NSDictionary<NSString *, id> *native);

@class ARCShaarRuntime;
@interface ARCShaarRuntime (MediaEvents)
- (void)receiveShaarMediaEventForTabID:(NSString *)tabID payload:(NSDictionary *)payload;
- (void)forgetShaarMediaForTabID:(NSString *)tabID;
@end

NS_ASSUME_NONNULL_END
