// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

FOUNDATION_EXPORT BOOL ARCDisableBackgroundMode(NSURL *userDataDirectory);

/// Keeps the full-page HTTPS-only interstitial. Merges the labs flag; leaves an unreadable file in place.
FOUNDATION_EXPORT BOOL ARCDisableHttpsFirstDialog(NSURL *userDataDirectory);

/// Seeds the passive FedCM block in existing profiles only on older engines.
/// Call only before Chromium starts, while holding the workspace lock.
FOUNDATION_EXPORT BOOL ARCDisableFedCm(NSURL *userDataDirectory, uint32_t engineABIMinor);

/// Reject linked paths on all engines. Seed missing Preferences only on older engines.
FOUNDATION_EXPORT BOOL ARCPrepareFedCmForProfile(NSURL *userDataDirectory, NSString *profileID,
                                                uint32_t engineABIMinor);

#ifdef __cplusplus
}
#endif
