// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_GLOBAL_EXTENSION_STORAGE_H_
#define CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_GLOBAL_EXTENSION_STORAGE_H_

#include <memory>
#include <set>
#include <string>
#include <vector>

#include "base/files/file_path.h"
#include "base/functional/callback.h"
#include "extensions/browser/api/storage/session_storage_manager.h"
#include "extensions/browser/api/storage/storage_frontend.h"
#include "extensions/common/extension_id.h"

class Profile;

namespace shaar::extensions_host {

class SharedValueStoreCache;

// The loaded profiles that are neither off the record, guest nor system.
std::vector<Profile*> LoadedRegularProfiles();

// Browser-wide chrome.storage areas for global extensions.
//
// A global extension is not tied to a profile: its local, sync and session
// storage is one shared store that every regular profile reads and writes, and
// a write made through one profile fires storage.onChanged in the extension
// instance of every other regular profile. Private (off-the-record) callers
// and extensions that are not global keep Chromium's per-profile storage.
//
// All methods run on the UI thread.
class GlobalExtensionStorage final
    : public extensions::StorageFrontend::SharedStorageDelegate {
 public:
  // The browser state this object depends on, replaceable in tests.
  struct Environment {
    // The browser's user data directory.
    base::RepeatingCallback<base::FilePath()> user_data_dir;
    // Every loaded profile that is not off the record.
    base::RepeatingCallback<std::vector<Profile*>()> loaded_profiles;
    // How many profiles exist on disk, loaded or not.
    base::RepeatingCallback<size_t()> known_profile_count;
  };

  // The directory under the user data directory that holds shared data.
  static constexpr char kDirectoryName[] = "Shaar Global Extensions";

  explicit GlobalExtensionStorage(Environment environment);
  GlobalExtensionStorage(const GlobalExtensionStorage&) = delete;
  GlobalExtensionStorage& operator=(const GlobalExtensionStorage&) = delete;
  ~GlobalExtensionStorage() override;

  // The process-wide instance, created and installed into Chromium's storage
  // frontend on first use.
  static GlobalExtensionStorage& Get();

  // True when a loaded profile and the on-disk profile count agree, which is
  // the only time "no profile has this extension" can be trusted.
  static bool ShouldDeleteSharedData(bool another_profile_has_copy,
                                     size_t known_profiles,
                                     size_t loaded_profiles);

  bool IsGlobal(const extensions::ExtensionId& extension_id);
  std::set<extensions::ExtensionId> GlobalIds();

  // Replaces the global set and remembers it across launches so the first
  // storage call of a new launch already routes correctly.
  void SetGlobalIds(std::set<extensions::ExtensionId> ids);

  // Loaded regular profiles that have `extension_id` installed, enabled or
  // not. They are the profiles a demotion must restore the shared data into.
  std::vector<Profile*> ProfilesWithCopy(
      const extensions::ExtensionId& extension_id);

  // True when every profile on disk is loaded. Only then does "no loaded
  // profile has this extension" mean that no profile has it.
  bool AllKnownProfilesLoaded();

  base::FilePath Root();
  SharedValueStoreCache* SharedCache(
      extensions::settings_namespace::Namespace settings_namespace);

  // Deletes the shared local, sync and session data of `extension_id`.
  void DeleteSharedData(const extensions::ExtensionId& extension_id);

  // extensions::StorageFrontend::SharedStorageDelegate:
  bool UsesSharedStorage(
      const extensions::ExtensionId& extension_id,
      extensions::StorageAreaNamespace storage_area) override;
  extensions::ValueStoreCache* GetValueStoreCache(
      extensions::settings_namespace::Namespace settings_namespace) override;
  extensions::SessionStorageManager* GetSessionStorageManager() override;
  void OnSharedSettingsChanged(extensions::StorageFrontend* origin,
                               const extensions::ExtensionId& extension_id,
                               extensions::StorageAreaNamespace storage_area,
                               const base::Value& changes) override;
  void OnProfileStorageDeleted(
      content::BrowserContext* context,
      const extensions::ExtensionId& extension_id) override;

 private:
  void LoadPersistedIds();
  void PersistIds();
  bool AnotherProfileHasCopy(content::BrowserContext* excluded,
                             const extensions::ExtensionId& extension_id);

  const Environment environment_;
  bool ids_loaded_ = false;
  std::set<extensions::ExtensionId> ids_;
  std::unique_ptr<SharedValueStoreCache> local_cache_;
  std::unique_ptr<SharedValueStoreCache> sync_cache_;
  std::unique_ptr<extensions::SessionStorageManager> session_;
};

// Installs the process-wide instance so Chromium's storage frontend consults
// it. Safe to call more than once.
void InstallGlobalExtensionStorage();

// The environment backed by the real profile manager.
GlobalExtensionStorage::Environment DefaultGlobalStorageEnvironment();

}  // namespace shaar::extensions_host

#endif  // CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_GLOBAL_EXTENSION_STORAGE_H_
