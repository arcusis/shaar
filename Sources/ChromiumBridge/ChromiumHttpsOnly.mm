// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "ChromiumHttpsOnly.h"
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *const ARCHttpsOnlyPreferenceKey = @"https_only_mode_enabled";

NSString *ARCCanonicalProfileID(NSString *profileID) {
  if (profileID.length != 36) return nil;
  NSString *lowercase = profileID.lowercaseString;
  for (NSUInteger index = 0; index < 36; index++) {
    unichar character = [lowercase characterAtIndex:index];
    BOOL hyphenSlot = index == 8 || index == 13 || index == 18 || index == 23;
    if (hyphenSlot) {
      if (character != '-') return nil;
      continue;
    }
    BOOL hex = (character >= '0' && character <= '9') || (character >= 'a' && character <= 'f');
    if (!hex) return nil;
  }
  return lowercase;
}

static NSMutableDictionary *ARCReadJSONObject(NSURL *url, BOOL *readable) {
  *readable = NO;
  int fd = open(url.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
  if (fd < 0) {
    if (errno == ENOENT) {
      *readable = YES;
      return [NSMutableDictionary dictionary];
    }
    return nil;
  }
  struct stat st = {};
  if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
    close(fd);
    return nil;
  }
  NSMutableData *data = [NSMutableData data];
  uint8_t buffer[16384];
  for (;;) {
    ssize_t count = read(fd, buffer, sizeof(buffer));
    if (count > 0) {
      [data appendBytes:buffer length:(NSUInteger)count];
    } else if (count == 0) {
      break;
    } else if (errno != EINTR) {
      close(fd);
      return nil;
    }
  }
  close(fd);
  if (data.length == 0) {
    *readable = YES;
    return [NSMutableDictionary dictionary];
  }
  id object = [NSJSONSerialization JSONObjectWithData:data
                                             options:NSJSONReadingMutableContainers error:nil];
  if ([object isKindOfClass:NSMutableDictionary.class]) {
    *readable = YES;
    return object;
  }
  return nil;
}

static BOOL ARCWriteJSONObject(NSDictionary *object, NSURL *directory, NSURL *file) {
  NSData *json = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
  NSFileManager *files = NSFileManager.defaultManager;
  NSDictionary *owner = @{NSFilePosixPermissions: @0700};
  if (!json || ![files createDirectoryAtURL:directory withIntermediateDirectories:YES
                                 attributes:owner error:nil]) return NO;
  NSString *tempName = [@".Preferences.shaar." stringByAppendingString:NSUUID.UUID.UUIDString];
  NSURL *tempURL = [directory URLByAppendingPathComponent:tempName];
  int fd = open(tempURL.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
  if (fd < 0) return NO;
  const uint8_t *bytes = (const uint8_t *)json.bytes;
  NSUInteger remaining = json.length;
  NSUInteger offset = 0;
  BOOL wroteAll = YES;
  while (remaining > 0) {
    ssize_t written = write(fd, bytes + offset, remaining);
    if (written > 0) {
      offset += (NSUInteger)written;
      remaining -= (NSUInteger)written;
    } else if (errno != EINTR) {
      wroteAll = NO;
      break;
    }
  }
  BOOL closedOK = close(fd) == 0;
  if (!wroteAll || !closedOK ||
      rename(tempURL.fileSystemRepresentation, file.fileSystemRepresentation) != 0) {
    unlink(tempURL.fileSystemRepresentation);
    return NO;
  }
  return YES;
}

BOOL ARCWriteHttpsOnlyPreference(NSURL *userDataDirectory, NSString *profileID, BOOL enabled) {
  NSString *canonical = ARCCanonicalProfileID(profileID);
  if (!canonical || !userDataDirectory.isFileURL) return NO;
  NSURL *directory = [userDataDirectory URLByAppendingPathComponent:
                      [@"Profile " stringByAppendingString:canonical] isDirectory:YES];
  NSURL *file = [directory URLByAppendingPathComponent:@"Preferences"];
  BOOL readable = NO;
  NSMutableDictionary *state = ARCReadJSONObject(file, &readable);
  if (!readable) return NO;
  NSNumber *value = @(enabled);
  if ([state[ARCHttpsOnlyPreferenceKey] isEqual:value]) return YES;
  state[ARCHttpsOnlyPreferenceKey] = value;
  return ARCWriteJSONObject(state, directory, file);
}

NSNumber *ARCReadHttpsOnlyPreference(NSURL *userDataDirectory, NSString *profileID) {
  NSString *canonical = ARCCanonicalProfileID(profileID);
  if (!canonical || !userDataDirectory.isFileURL) return nil;
  NSURL *directory = [userDataDirectory URLByAppendingPathComponent:
                      [@"Profile " stringByAppendingString:canonical] isDirectory:YES];
  NSURL *file = [directory URLByAppendingPathComponent:@"Preferences"];
  BOOL readable = NO;
  NSDictionary *state = ARCReadJSONObject(file, &readable);
  if (!readable) return nil;
  id value = state[ARCHttpsOnlyPreferenceKey];
  return [value isKindOfClass:NSNumber.class] ? value : nil;
}

NSNumber *ARCSeedHttpsOnlyPreference(
    NSURL *userDataDirectory, NSString *profileID, NSNumber *chosen) {
  NSString *canonical = ARCCanonicalProfileID(profileID);
  if (!canonical || !userDataDirectory.isFileURL) return nil;
  if (chosen) {
    if (!ARCWriteHttpsOnlyPreference(userDataDirectory, canonical, chosen.boolValue)) return nil;
    return @(chosen.boolValue);
  }
  NSNumber *existing = ARCReadHttpsOnlyPreference(userDataDirectory, canonical);
  if (existing) return existing;
  if (!ARCWriteHttpsOnlyPreference(userDataDirectory, canonical, YES)) return nil;
  return @YES;
}

BOOL ARCCommitHttpsOnlyModeChange(
    NSMutableDictionary<NSString *, NSNumber *> *cache,
    NSMutableSet<NSString *> *dirtyProfiles,
    NSString *profileID,
    BOOL enabled,
    BOOL hasLoadedProfile,
    BOOL (^writePreference)(BOOL),
    BOOL (^applyLive)(BOOL)) {
  NSNumber *previous = cache[profileID];
  BOOL changed = !previous || previous.boolValue != enabled;
  BOOL needsWrite = changed || [dirtyProfiles containsObject:profileID];
  if (needsWrite && !writePreference(enabled)) return NO;
  if (hasLoadedProfile && changed && !applyLive(enabled)) {
    [dirtyProfiles addObject:profileID];
    return NO;
  }
  [dirtyProfiles removeObject:profileID];
  cache[profileID] = @(enabled);
  return YES;
}
