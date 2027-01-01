// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "ChromiumLocalState.h"
#import "ChromiumHttpsOnly.h"

#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

// Chromium's local-state preference that lets extensions with the "background" permission keep
// the browser running after its windows close. Chromium 155 has no switch for it.
static NSString *const ARCBackgroundModeKey = @"background_mode";
static NSString *const ARCBackgroundModeEnabledKey = @"enabled";

static NSMutableDictionary *ARCReadLocalState(NSURL *url) {
  if (!url.isFileURL) return nil;
  struct stat info;
  if (lstat(url.fileSystemRepresentation, &info) != 0)
    return errno == ENOENT ? [NSMutableDictionary dictionary] : nil;
  if (!S_ISREG(info.st_mode)) return nil;
  NSData *data = [NSData dataWithContentsOfURL:url];
  if (!data) return nil;
  id state = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers
                                              error:nil];
  return [state isKindOfClass:NSMutableDictionary.class] ? state : nil;
}

static BOOL ARCBackgroundModeIsOff(NSDictionary *state) {
  id mode = state[ARCBackgroundModeKey];
  return [mode isKindOfClass:NSDictionary.class] &&
    [mode[ARCBackgroundModeEnabledKey] isEqual:@NO];
}

static void ARCSetBackgroundModeOff(NSMutableDictionary *state) {
  NSMutableDictionary *mode = [NSMutableDictionary dictionary];
  if ([state[ARCBackgroundModeKey] isKindOfClass:NSDictionary.class]) {
    [mode addEntriesFromDictionary:state[ARCBackgroundModeKey]];
  }
  mode[ARCBackgroundModeEnabledKey] = @NO;
  state[ARCBackgroundModeKey] = mode;
}

// Chromium 157 shows a tab-modal dialog instead of the HTTPS-only interstitial when this
// labs flag is enabled. Shaar has no dialog host, so force the disabled choice.
static NSString *const ARCHttpsFirstDialogFlag = @"https-first-dialog-ui@2";
static NSString *const ARCHttpsFirstDialogPrefix = @"https-first-dialog-ui@";

static BOOL ARCHttpsFirstDialogIsDisabled(NSArray *experiments) {
  BOOL disabled = NO;
  for (id entry in experiments) {
    if (![entry isKindOfClass:NSString.class]) continue;
    if (![entry hasPrefix:ARCHttpsFirstDialogPrefix]) continue;
    if (![entry isEqualToString:ARCHttpsFirstDialogFlag]) return NO;
    disabled = YES;
  }
  return disabled;
}

static BOOL ARCSetHttpsFirstDialogOff(NSMutableDictionary *state, BOOL *changed) {
  // ARCReadLocalState requests mutable containers recursively.
  NSMutableDictionary *browser = state[@"browser"] ?: [NSMutableDictionary dictionary];
  if (![browser isKindOfClass:NSMutableDictionary.class]) return NO;
  NSArray *experiments = browser[@"enabled_labs_experiments"] ?: @[];
  if (![experiments isKindOfClass:NSArray.class]) return NO;
  if (ARCHttpsFirstDialogIsDisabled(experiments)) return YES;
  *changed = YES;
  NSMutableArray *kept = [NSMutableArray array];
  for (id entry in experiments) {
    if ([entry isKindOfClass:NSString.class] && [entry hasPrefix:ARCHttpsFirstDialogPrefix]) continue;
    [kept addObject:entry];
  }
  [kept addObject:ARCHttpsFirstDialogFlag];
  browser[@"enabled_labs_experiments"] = kept;
  state[@"browser"] = browser;
  return YES;
}

static BOOL ARCSeedSystemDns(NSMutableDictionary *state) {
  // Chromium policy takes precedence. Avoid persisting a fallback under managed settings.
  NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
  if (state[@"dns_over_https"] || [defaults objectForKey:@"BuiltInDnsClientEnabled"] ||
      [defaults objectForKey:@"DnsOverHttpsMode"] || [defaults objectForKey:@"DnsOverHttpsTemplates"])
    return NO;
  NSMutableDictionary *dns = state[@"async_dns"] ?: [NSMutableDictionary dictionary];
  if (![dns isKindOfClass:NSMutableDictionary.class] || dns[@"enabled"]) return NO;
  dns[@"enabled"] = @NO;
  state[@"async_dns"] = dns;
  return YES;
}

static BOOL ARCUpdateLocalState(NSURL *userDataDirectory, BOOL background, BOOL dialog) {
  NSURL *url = [userDataDirectory URLByAppendingPathComponent:@"Local State"];
  NSMutableDictionary *state = ARCReadLocalState(url);
  // Chromium recovers an unreadable file itself; never replace it with a partial one.
  if (!state) return NO;
  BOOL changed = background && !ARCBackgroundModeIsOff(state);
  if (changed) ARCSetBackgroundModeOff(state);
  // A malformed experiments entry must not prevent the independent background-mode fix.
  BOOL valid = !dialog || ARCSetHttpsFirstDialogOff(state, &changed);
  if (background && dialog && ARCSeedSystemDns(state)) changed = YES;
  if (!changed) return valid;
  NSData *json = [NSJSONSerialization dataWithJSONObject:state options:0 error:nil];
  NSFileManager *files = NSFileManager.defaultManager;
  NSDictionary *owner = @{NSFilePosixPermissions: @0700};
  if (!json || ![files createDirectoryAtURL:userDataDirectory withIntermediateDirectories:YES
                                 attributes:owner error:nil] ||
      ![json writeToURL:url options:NSDataWritingAtomic error:nil]) return NO;
  return [files setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:url.path error:nil] && valid;
}

BOOL ARCPrepareLaunchLocalState(NSURL *userDataDirectory) {
  return ARCUpdateLocalState(userDataDirectory, YES, YES);
}

BOOL ARCDisableBackgroundMode(NSURL *userDataDirectory) {
  return ARCUpdateLocalState(userDataDirectory, YES, NO);
}

BOOL ARCDisableHttpsFirstDialog(NSURL *userDataDirectory) {
  return ARCUpdateLocalState(userDataDirectory, NO, YES);
}

// The .56 engine has no detached-window FedCM dialog host. This default only
// suppresses passive requests. Active requests still need an engine-side fix.
// Chromium's website_settings_info.cc replaces hyphens in "webid-api".
static NSString *const ARCFedCmContentSettingKey = @"webid_api";
// The .58 engine (ABI 1.19) disables FedCm at startup and guards detached widgets.
// Leave existing values alone, including blocks that may be user choices.
static const uint32_t kShaarEngineFedCmGuardABIMinor = 19;
enum class FedCmPreferenceMode { ValidateOnly, SeedMissing, SeedOrUpdate };

static BOOL ARCWriteFedCmPreferences(int directory, NSData *data, BOOL creating) {
  // Publish complete owner-only files. A profile created after engine startup
  // must never replace a Preferences file Chromium has already started writing.
  NSString *name = NSUUID.UUID.UUIDString;
  const char *temporary = name.fileSystemRepresentation;
  int fd = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
  if (fd < 0) return NO;
  NSFileHandle *file = [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
  BOOL written = [file writeData:data error:nil];
  if ([file closeAndReturnError:nil] && written &&
      renameatx_np(directory, temporary, directory, "Preferences", creating ? RENAME_EXCL : 0) == 0)
    return YES;
  unlinkat(directory, temporary, 0);
  return NO;
}

static BOOL ARCPrepareFedCmPreferences(int directory, FedCmPreferenceMode mode) {
  int fd = openat(directory, "Preferences", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
  BOOL creating = fd < 0;
  NSMutableDictionary *prefs = nil;
  if (creating) {
    if (errno != ENOENT) return NO;
    if (mode == FedCmPreferenceMode::ValidateOnly) return YES;
    prefs = [NSMutableDictionary dictionary];
  } else {
    NSFileHandle *file = [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    struct stat info;
    if (fstat(fd, &info) || !S_ISREG(info.st_mode)) return NO;
    if (mode != FedCmPreferenceMode::SeedOrUpdate) return YES;
    NSData *data = [file readDataToEndOfFileAndReturnError:nil];
    if (!data) return NO;
    prefs = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers
                                              error:nil];
    if (![prefs isKindOfClass:NSMutableDictionary.class]) return NO;
  }

  NSMutableDictionary *profile = prefs[@"profile"] ?: [NSMutableDictionary dictionary];
  if (![profile isKindOfClass:NSMutableDictionary.class]) return NO;
  NSMutableDictionary *defaults =
      profile[@"default_content_setting_values"] ?: [NSMutableDictionary dictionary];
  if (![defaults isKindOfClass:NSMutableDictionary.class]) return NO;
  if ([defaults[ARCFedCmContentSettingKey] isEqual:@2]) return YES;
  defaults[ARCFedCmContentSettingKey] = @2;  // CONTENT_SETTING_BLOCK
  profile[@"default_content_setting_values"] = defaults;
  prefs[@"profile"] = profile;
  NSData *json = [NSJSONSerialization dataWithJSONObject:prefs options:0 error:nil];
  return json && ARCWriteFedCmPreferences(directory, json, creating);
}

static BOOL ARCPrepareFedCmDirectory(NSURL *url, FedCmPreferenceMode mode) {
  int directory = open(url.fileSystemRepresentation, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  if (directory < 0) return NO;
  BOOL result = ARCPrepareFedCmPreferences(directory, mode);
  close(directory);
  return result;
}

BOOL ARCPrepareFedCmForProfile(NSURL *userDataDirectory, NSString *profileID,
                              uint32_t engineABIMinor) {
  NSString *canonical = ARCCanonicalProfileID(profileID);
  if (!canonical || !userDataDirectory.isFileURL) return NO;
  NSURL *directory = [userDataDirectory URLByAppendingPathComponent:
      [@"Profile " stringByAppendingString:canonical] isDirectory:YES];
  if (mkdir(directory.fileSystemRepresentation, 0700) && errno != EEXIST) return NO;
  return ARCPrepareFedCmDirectory(directory, engineABIMinor >= kShaarEngineFedCmGuardABIMinor
      ? FedCmPreferenceMode::ValidateOnly : FedCmPreferenceMode::SeedMissing);
}

BOOL ARCDisableFedCm(NSURL *userDataDirectory, uint32_t engineABIMinor) {
  if (!userDataDirectory.isFileURL) return NO;
  if (engineABIMinor >= kShaarEngineFedCmGuardABIMinor) return YES;
  NSArray<NSURL *> *children = [NSFileManager.defaultManager
      contentsOfDirectoryAtURL:userDataDirectory includingPropertiesForKeys:nil
                       options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
  if (!children) return NO;
  BOOL allSucceeded = YES;
  for (NSURL *child in children) {
    NSString *name = child.lastPathComponent;
    if (![name isEqualToString:@"Default"]) {
      NSString *prefix = @"Profile ";
      if (![name hasPrefix:prefix] ||
          !ARCCanonicalProfileID([name substringFromIndex:prefix.length])) continue;
    }
    @autoreleasepool {
      if (!ARCPrepareFedCmDirectory(child, FedCmPreferenceMode::SeedOrUpdate)) allSucceeded = NO;
    }
  }
  return allSucceeded;
}
