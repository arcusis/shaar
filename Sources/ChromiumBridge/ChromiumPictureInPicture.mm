// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "ChromiumRuntimeInternal.h"
#import "ChromiumShaarFeatureTransport.h"
#import <objc/runtime.h>
#include <cmath>
#include <atomic>

static const void *kARCPiPMovingToActiveSpaceKey = &kARCPiPMovingToActiveSpaceKey;

// Chromium's picture-in-picture windows are frameless views widgets that float on every Space.
// Shaar's own windows and Chromium's bubbles do not combine these traits.
BOOL ARCIsPictureInPictureWindow(NSWindow *window) {
  if (![NSStringFromClass(window.class) hasPrefix:@"NativeWidgetMac"] ||
      window.level != NSFloatingWindowLevel)
    return NO;
  if ((window.collectionBehavior & NSWindowCollectionBehaviorCanJoinAllSpaces) != 0) return YES;
  return objc_getAssociatedObject(window, kARCPiPMovingToActiveSpaceKey) != nil;
}

// Chromium's window classes have this method. It makes a window non-activating, as a panel can be.
@interface NSWindow (ARCActivationIndependence)
- (void)setActivationIndependence:(BOOL)independence;
@end

// macOS admits a window of a regular app to another app's fullscreen Space only when the window is
// non-activating and auxiliary. It checks this when the collection behavior changes, so that has to
// come second.
void ARCShowVideoWindowOverFullscreenApps(NSWindow *window) {
  if (![window respondsToSelector:@selector(setActivationIndependence:)]) return;
  [window setActivationIndependence:YES];
  // Chromium also keeps such a window on screen while the app is hidden. Shaar does not want that.
  window.canHide = YES;
  const NSWindowCollectionBehavior incompatible =
      NSWindowCollectionBehaviorPrimary | NSWindowCollectionBehaviorFullScreenPrimary |
      NSWindowCollectionBehaviorMoveToActiveSpace;
  const NSWindowCollectionBehavior steadyMembership =
      NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorCanJoinAllSpaces;
  const NSWindowCollectionBehavior behavior =
      (window.collectionBehavior & ~incompatible) | steadyMembership;
  if (window.isVisible && !window.isOnActiveSpace) {
    // Chromium's ShowInactive() orders a reused PiP window relative to NSApp.mainWindow, which can
    // pin it to Space 1 while another app's fullscreen Space is active. Mirror Chromium's
    // MoveToActiveFullscreenSpace(): temporarily replace CanJoinAllSpaces with MoveToActiveSpace,
    // order front, and restore CanJoinAllSpaces asynchronously so WindowServer commits the move.
    NSNumber *generation = @([objc_getAssociatedObject(window, kARCPiPMovingToActiveSpaceKey)
                                unsignedLongLongValue] + 1);
    objc_setAssociatedObject(window, kARCPiPMovingToActiveSpaceKey, generation,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    const NSWindowCollectionBehavior moveBehavior =
        (behavior & ~NSWindowCollectionBehaviorCanJoinAllSpaces) |
        NSWindowCollectionBehaviorMoveToActiveSpace;
    window.collectionBehavior = moveBehavior;
    for (NSWindow *child in window.childWindows) {
      child.collectionBehavior =
          (child.collectionBehavior & ~(incompatible | NSWindowCollectionBehaviorCanJoinAllSpaces)) |
          NSWindowCollectionBehaviorFullScreenAuxiliary |
          NSWindowCollectionBehaviorMoveToActiveSpace;
    }
    [window orderFrontRegardless];
    __weak NSWindow *weakWindow = window;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow *strongWindow = weakWindow;
      if (!strongWindow) return;
      NSNumber *current = objc_getAssociatedObject(strongWindow, kARCPiPMovingToActiveSpaceKey);
      if (![current isEqual:generation]) return;
      objc_setAssociatedObject(strongWindow, kARCPiPMovingToActiveSpaceKey, nil,
                               OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      strongWindow.collectionBehavior = behavior;
      for (NSWindow *child in strongWindow.childWindows) {
        child.collectionBehavior = (child.collectionBehavior & ~incompatible) | steadyMembership;
      }
    });
    return;
  }
  if (objc_getAssociatedObject(window, kARCPiPMovingToActiveSpaceKey) != nil) {
    objc_setAssociatedObject(window, kARCPiPMovingToActiveSpaceKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  if (window.collectionBehavior != behavior) window.collectionBehavior = behavior;
}

static BOOL ARCIsPictureInPictureVideoWindow(NSWindow *window) {
  return window.isVisible && ARCIsPictureInPictureWindow(window);
}

static std::atomic<ARCPictureInPictureWindowObserver> gPiPWindowObserver{nullptr};

void ARCSetPictureInPictureWindowObserver(ARCPictureInPictureWindowObserver observer) {
  gPiPWindowObserver.store(observer, std::memory_order_release);
}

static NSWindow *ARCObservePictureInPictureWindow(NSWindow *window) {
  if (window) {
    if (auto observer = gPiPWindowObserver.load(std::memory_order_acquire)) observer(window);
  }
  return window;
}

@implementation ARCShaarRuntime (PictureInPicture)

- (void)enterPictureInPictureInTabID:(NSString *)tabID completion:(void (^)(BOOL))completion {
  NSString *profileID = [self shaarProfileIDForTabID:tabID];
  if (!profileID) { completion(NO); return; }
  [self shaarSubmit:SHAAR_OP_MEDIA_ENTER_PIP profileID:profileID tabID:tabID
           payload:@{@"schemaVersion": @1}
        completion:^(NSDictionary *result, NSError *error) { completion(error == nil); }];
}

- (void)exitPictureInPictureInTabID:(NSString *)tabID {
  NSString *profileID = [self shaarProfileIDForTabID:tabID];
  if (!profileID) return;
  [self shaarSubmit:SHAAR_OP_MEDIA_EXIT_PIP profileID:profileID tabID:tabID
           payload:@{@"schemaVersion": @1} completion:nil];
}

- (BOOL)engineHandlesAutoPictureInPictureForTabID:(NSString *)tabID {
  return NO;
}

- (void)setAutoPictureInPictureAllowed:(BOOL)allowed tabID:(NSString *)tabID {
  NSString *profileID = [self shaarProfileIDForTabID:tabID];
  if (!profileID) return;
  [self shaarSubmit:SHAAR_OP_MEDIA_SET_AUTO_PIP profileID:profileID tabID:tabID
           payload:@{@"schemaVersion": @1, @"allowed": @(allowed)} completion:nil];
}

- (NSWindow *)visiblePictureInPictureVideoWindow {
  for (NSWindow *window in NSApp.windows)
    if (ARCIsPictureInPictureVideoWindow(window)) return window;
  return nil;
}

- (NSWindow *)pictureInPictureVideoWindowForTabID:(NSString *)tabID {
  NSDictionary *state = [self mediaSessionStateForTabID:tabID];
  if (!state[@"pictureInPicture"]) return nil;
  return ARCObservePictureInPictureWindow([self visiblePictureInPictureVideoWindow]);
}

- (BOOL)sendPictureInPictureCommand:(ARCPictureInPictureCommand)command seconds:(double)seconds
                              tabID:(NSString *)tabID {
  NSString *profileID = [self shaarProfileIDForTabID:tabID];
  if (!profileID || ![self pictureInPictureVideoWindowForTabID:tabID]) return NO;
  shaar_media_command native = SHAAR_MEDIA_PIP_PLAY;
  NSString *required = nil;
  switch (command) {
#if SHAAR_ENGINE_ABI_MINOR < 37
    case ARCPictureInPictureCommandSeek:
    case ARCPictureInPictureCommandMicrophone:
    case ARCPictureInPictureCommandCamera:
    case ARCPictureInPictureCommandHangUp:
      return NO;
#else
    case ARCPictureInPictureCommandSeek: native = SHAAR_MEDIA_PIP_SEEK_TO; break;
    case ARCPictureInPictureCommandMicrophone:
      native = SHAAR_MEDIA_TOGGLE_MICROPHONE;
      required = @"togglemicrophone";
      break;
    case ARCPictureInPictureCommandCamera:
      native = SHAAR_MEDIA_TOGGLE_CAMERA;
      required = @"togglecamera";
      break;
    case ARCPictureInPictureCommandHangUp:
      native = SHAAR_MEDIA_HANG_UP;
      required = @"hangup";
      break;
#endif
    case ARCPictureInPictureCommandPlay: native = SHAAR_MEDIA_PIP_PLAY; break;
    case ARCPictureInPictureCommandPause: native = SHAAR_MEDIA_PIP_PAUSE; break;
    case ARCPictureInPictureCommandSkip: native = SHAAR_MEDIA_PIP_SKIP; break;
  }
  NSMutableDictionary *payload = [@{@"schemaVersion": @1, @"command": @(native)} mutableCopy];
  if (required || command == ARCPictureInPictureCommandSeek) {
    NSDictionary *video = [self mediaSessionStateForTabID:tabID][@"pictureInPicture"];
    if (!video) return NO;
    if (required && ![video[@"actions"] containsObject:required]) return NO;
    if (command == ARCPictureInPictureCommandSeek) {
      NSDictionary *clock = video[@"position"];
      if ([video[@"live"] boolValue] || ![clock isKindOfClass:NSDictionary.class] ||
          ![clock[@"duration"] isKindOfClass:NSNumber.class] || !std::isfinite(seconds) ||
          seconds < 0 || seconds > [clock[@"duration"] doubleValue]) return NO;
      payload[@"value"] = @(seconds);
    }
  }
  if (command == ARCPictureInPictureCommandSkip) {
    if (!std::isfinite(seconds) || seconds == 0 || std::abs(seconds) > 86400) return NO;
    payload[@"value"] = @(seconds);
  }
  return [self shaarSubmit:SHAAR_OP_MEDIA_CONTROL profileID:profileID tabID:tabID
                  payload:payload completion:nil];
}

@end
