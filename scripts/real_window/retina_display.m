// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Gives a hosted Mac a main display with two pixels per point, until this program ends.
// The arguments are its width and height in points. Prints one line of JSON when it is ready.

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

// macOS has no public interface for this. Chromium's own tests use the same classes.
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)width
                       height:(NSUInteger)height
                  refreshRate:(CGFloat)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property(nonatomic) unsigned int hiDPI;
@property(strong, nonatomic) NSArray<CGVirtualDisplayMode*>* modes;
@end

@interface CGVirtualDisplayDescriptor : NSObject
@property(strong, nonatomic) dispatch_queue_t queue;
@property(strong, nonatomic) NSString* name;
@property(nonatomic) unsigned int maxPixelsWide, maxPixelsHigh;
@property(nonatomic) unsigned int vendorID, productID, serialNum;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@end

@interface CGVirtualDisplay : NSObject
@property(readonly, nonatomic) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor*)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings*)settings;
@end

// macOS removes the display when this object is gone.
static CGVirtualDisplay* display;

static void fail(NSString* reason) {
  fprintf(stderr, "%s\n", reason.UTF8String);
  exit(1);
}

static CGVirtualDisplay* makeDisplay(NSUInteger width, NSUInteger height) {
  CGVirtualDisplayDescriptor* descriptor = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
  descriptor.queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
  descriptor.name = @"Pictures";
  descriptor.maxPixelsWide = (unsigned int)width * 2;
  descriptor.maxPixelsHigh = (unsigned int)height * 2;
  descriptor.sizeInMillimeters = CGSizeMake(width * 0.22, height * 0.22);
  descriptor.vendorID = 505;
  descriptor.productID = 1;
  descriptor.serialNum = 1;
  // sRGB, so that the pictures have the colors that the pages name.
  descriptor.redPrimary = CGPointMake(0.64, 0.33);
  descriptor.greenPrimary = CGPointMake(0.30, 0.60);
  descriptor.bluePrimary = CGPointMake(0.15, 0.06);
  descriptor.whitePoint = CGPointMake(0.3127, 0.3290);

  CGVirtualDisplay* made =
      [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:descriptor];
  Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
  CGVirtualDisplaySettings* settings = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
  settings.hiDPI = 1;
  settings.modes = @[
    [[modeClass alloc] initWithWidth:width * 2 height:height * 2 refreshRate:60],
    [[modeClass alloc] initWithWidth:width height:height refreshRate:60],
  ];
  if (!made || ![made applySettings:settings]) fail(@"macOS made no virtual display");
  return made;
}

static CGDisplayModeRef retinaMode(CGDirectDisplayID number, size_t width, size_t height) {
  NSDictionary* options = @{(__bridge NSString*)kCGDisplayShowDuplicateLowResolutionModes : @YES};
  NSArray* modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(number, (__bridge CFDictionaryRef)options));
  for (id item in modes) {
    CGDisplayModeRef mode = (__bridge CGDisplayModeRef)item;
    if (CGDisplayModeGetWidth(mode) == width && CGDisplayModeGetHeight(mode) == height &&
        CGDisplayModeGetPixelWidth(mode) == width * 2)
      return CGDisplayModeRetain(mode);
  }
  return NULL;
}

static CGDisplayModeRef waitForMode(CGDirectDisplayID number, size_t width, size_t height) {
  for (int attempt = 0; attempt < 50; attempt++) {
    CGDisplayModeRef mode = retinaMode(number, width, height);
    if (mode) return mode;
    usleep(200000);
  }
  fail(@"The virtual display has no mode with two pixels per point");
  return NULL;
}

static void makeMain(CGDirectDisplayID number, CGDisplayModeRef mode) {
  CGDirectDisplayID former = CGMainDisplayID();
  CGDisplayConfigRef change;
  CGBeginDisplayConfiguration(&change);
  CGConfigureDisplayWithDisplayMode(change, number, mode, NULL);
  CGConfigureDisplayOrigin(change, number, 0, 0);
  if (former != number)
    CGConfigureDisplayOrigin(change, former, (int32_t)CGDisplayModeGetWidth(mode), 0);
  CGError error = CGCompleteDisplayConfiguration(change, kCGConfigureForSession);
  if (error != kCGErrorSuccess)
    fail([NSString stringWithFormat:@"macOS refused the display: error %d", error]);
}

int main(int count, const char* arguments[]) {
  @autoreleasepool {
    if (count != 3) fail(@"Expected a width and a height");
    NSUInteger width = strtoul(arguments[1], NULL, 10), height = strtoul(arguments[2], NULL, 10);
    display = makeDisplay(width, height);
    CGDisplayModeRef mode = waitForMode(display.displayID, width, height);
    makeMain(display.displayID, mode);
    CGDisplayModeRelease(mode);
    sleep(2);
    CGDisplayModeRef current = CGDisplayCopyDisplayMode(CGMainDisplayID());
    printf("{\"main\": %s, \"width\": %zu, \"height\": %zu, \"pixels\": %zu}\n",
           CGMainDisplayID() == display.displayID ? "true" : "false", CGDisplayModeGetWidth(current),
           CGDisplayModeGetHeight(current), CGDisplayModeGetPixelWidth(current));
    fflush(stdout);
  }
  dispatch_main();
}
