// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/extensions/shaar_global_extension_storage.h"

#include <algorithm>
#include <utility>

#include "base/files/file_util.h"
#include "base/files/important_file_writer.h"
#include "base/functional/bind.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/no_destructor.h"
#include "base/values.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_attributes_storage.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/browser/shaar/extensions/shaar_shared_value_store_cache.h"
#include "extensions/browser/api/storage/backend_task_runner.h"
#include "extensions/common/api/storage.h"
#include "extensions/browser/extension_registry.h"

namespace shaar::extensions_host {

namespace {

using extensions::StorageAreaNamespace;

constexpr char kPersistedFileName[] = "global-extensions.json";

bool ValidExtensionId(const std::string& id) {
  return id.size() == 32 &&
         std::all_of(id.begin(), id.end(),
                     [](char c) { return c >= 'a' && c <= 'p'; });
}

bool IsSharedArea(StorageAreaNamespace area) {
  return area == StorageAreaNamespace::kLocal ||
         area == StorageAreaNamespace::kSync ||
         area == StorageAreaNamespace::kSession;
}

std::vector<Profile*> LoadedRegularProfiles() {
  std::vector<Profile*> regular;
  if (!g_browser_process || !g_browser_process->profile_manager())
    return regular;
  for (Profile* profile :
       g_browser_process->profile_manager()->GetLoadedProfiles()) {
    // Guest and system profiles are loaded but never counted among the
    // profiles on disk, so letting them in would make "every profile is
    // loaded" true while a real profile is still unloaded.
    if (profile && !profile->IsOffTheRecord() && !profile->IsGuestSession() &&
        !profile->IsSystemProfile())
      regular.push_back(profile);
  }
  return regular;
}

size_t KnownProfileCount() {
  if (!g_browser_process || !g_browser_process->profile_manager())
    return 0;
  return g_browser_process->profile_manager()
      ->GetProfileAttributesStorage()
      .GetNumberOfProfiles();
}

base::FilePath UserDataDirectory() {
  if (!g_browser_process || !g_browser_process->profile_manager())
    return base::FilePath();
  return g_browser_process->profile_manager()->user_data_dir();
}

// Serialized as {"schemaVersion":1,"extensionIds":[...]}.
std::string EncodeIds(const std::set<extensions::ExtensionId>& ids) {
  base::ListValue list;
  for (const auto& id : ids)
    list.Append(id);
  base::DictValue dict;
  dict.Set("schemaVersion", 1);
  dict.Set("extensionIds", std::move(list));
  return base::WriteJson(dict).value_or(std::string());
}

std::set<extensions::ExtensionId> DecodeIds(const std::string& json) {
  std::set<extensions::ExtensionId> ids;
  auto parsed = base::JSONReader::ReadDict(json, base::JSON_PARSE_RFC);
  if (!parsed || parsed->FindInt("schemaVersion") != 1)
    return ids;
  const base::ListValue* list = parsed->FindList("extensionIds");
  if (!list)
    return ids;
  for (const auto& entry : *list) {
    if (entry.is_string() && ValidExtensionId(entry.GetString()))
      ids.insert(entry.GetString());
  }
  return ids;
}

void WritePersistedIds(base::FilePath root, std::string json) {
  if (root.empty() || json.empty())
    return;
  base::CreateDirectory(root);
  base::ImportantFileWriter::WriteFileAtomically(
      root.AppendASCII(kPersistedFileName), json);
}

GlobalExtensionStorage*& InstalledInstance() {
  static GlobalExtensionStorage* instance = nullptr;
  return instance;
}

}  // namespace

GlobalExtensionStorage::GlobalExtensionStorage(Environment environment)
    : environment_(std::move(environment)) {
  extensions::StorageFrontend::SetSharedStorageDelegate(this);
}

GlobalExtensionStorage::~GlobalExtensionStorage() {
  extensions::StorageFrontend::SetSharedStorageDelegate(nullptr);
  if (InstalledInstance() == this)
    InstalledInstance() = nullptr;
  // Caches live on the backend sequence and must be destroyed there.
  if (local_cache_)
    extensions::GetBackendTaskRunner()->DeleteSoon(FROM_HERE,
                                                   std::move(local_cache_));
  if (sync_cache_)
    extensions::GetBackendTaskRunner()->DeleteSoon(FROM_HERE,
                                                   std::move(sync_cache_));
}

// static
GlobalExtensionStorage& GlobalExtensionStorage::Get() {
  if (!InstalledInstance()) {
    static base::NoDestructor<std::unique_ptr<GlobalExtensionStorage>> owner;
    *owner = std::make_unique<GlobalExtensionStorage>(
        DefaultGlobalStorageEnvironment());
    InstalledInstance() = owner->get();
  }
  return *InstalledInstance();
}

// static
bool GlobalExtensionStorage::ShouldDeleteSharedData(
    bool another_profile_has_copy,
    size_t known_profiles,
    size_t loaded_profiles) {
  // A profile that is not loaded may still hold a copy. Keep the data until
  // every profile on disk has been looked at.
  return !another_profile_has_copy && loaded_profiles >= known_profiles;
}

bool GlobalExtensionStorage::IsGlobal(
    const extensions::ExtensionId& extension_id) {
  LoadPersistedIds();
  return ids_.contains(extension_id);
}

std::set<extensions::ExtensionId> GlobalExtensionStorage::GlobalIds() {
  LoadPersistedIds();
  return ids_;
}

void GlobalExtensionStorage::SetGlobalIds(
    std::set<extensions::ExtensionId> ids) {
  LoadPersistedIds();
  if (ids == ids_)
    return;
  ids_ = std::move(ids);
  PersistIds();
}

std::vector<Profile*> GlobalExtensionStorage::ProfilesWithCopy(
    const extensions::ExtensionId& extension_id) {
  std::vector<Profile*> holders;
  for (Profile* profile : environment_.loaded_profiles.Run()) {
    auto* registry = extensions::ExtensionRegistry::Get(profile);
    if (registry && registry->GetInstalledExtension(extension_id))
      holders.push_back(profile);
  }
  return holders;
}

bool GlobalExtensionStorage::AllKnownProfilesLoaded() {
  return ShouldDeleteSharedData(false, environment_.known_profile_count.Run(),
                                environment_.loaded_profiles.Run().size());
}

base::FilePath GlobalExtensionStorage::Root() {
  const base::FilePath user_data = environment_.user_data_dir.Run();
  return user_data.empty() ? base::FilePath()
                           : user_data.AppendASCII(kDirectoryName);
}

SharedValueStoreCache* GlobalExtensionStorage::SharedCache(
    extensions::settings_namespace::Namespace settings_namespace) {
  auto& slot = settings_namespace == extensions::settings_namespace::SYNC
                   ? sync_cache_
                   : local_cache_;
  if (!slot)
    slot = std::make_unique<SharedValueStoreCache>(Root(), settings_namespace);
  return slot.get();
}

void GlobalExtensionStorage::DeleteSharedData(
    const extensions::ExtensionId& extension_id) {
  using extensions::settings_namespace::LOCAL;
  using extensions::settings_namespace::SYNC;
  for (auto area : {LOCAL, SYNC}) {
    SharedValueStoreCache* cache = SharedCache(area);
    extensions::GetBackendTaskRunner()->PostTask(
        FROM_HERE,
        base::BindOnce(&SharedValueStoreCache::DeleteStorageSoon,
                       base::Unretained(cache), extension_id));
  }
  if (session_)
    session_->Clear(extension_id);
}

bool GlobalExtensionStorage::UsesSharedStorage(
    const extensions::ExtensionId& extension_id,
    StorageAreaNamespace storage_area) {
  return IsSharedArea(storage_area) && IsGlobal(extension_id);
}

extensions::ValueStoreCache* GlobalExtensionStorage::GetValueStoreCache(
    extensions::settings_namespace::Namespace settings_namespace) {
  if (settings_namespace != extensions::settings_namespace::LOCAL &&
      settings_namespace != extensions::settings_namespace::SYNC)
    return nullptr;
  return SharedCache(settings_namespace);
}

extensions::SessionStorageManager*
GlobalExtensionStorage::GetSessionStorageManager() {
  if (!session_) {
    session_ = std::make_unique<extensions::SessionStorageManager>(
        extensions::api::storage::session::QUOTA_BYTES, nullptr);
  }
  return session_.get();
}

void GlobalExtensionStorage::OnSharedSettingsChanged(
    extensions::StorageFrontend* origin,
    const extensions::ExtensionId& extension_id,
    StorageAreaNamespace storage_area,
    const base::Value& changes) {
  for (Profile* profile : environment_.loaded_profiles.Run()) {
    auto* registry = extensions::ExtensionRegistry::Get(profile);
    auto* frontend = extensions::StorageFrontend::Get(profile);
    if (!frontend || frontend == origin || !registry ||
        !registry->enabled_extensions().Contains(extension_id))
      continue;
    frontend->ApplySharedSettingsChange(extension_id, storage_area,
                                        changes.Clone());
  }
}

void GlobalExtensionStorage::OnProfileStorageDeleted(
    content::BrowserContext* context,
    const extensions::ExtensionId& extension_id) {
  // Chromium runs its data deleter for each profile that uninstalls. The
  // shared data outlives all but the last copy.
  if (!IsGlobal(extension_id))
    return;
  const size_t loaded = environment_.loaded_profiles.Run().size();
  if (ShouldDeleteSharedData(AnotherProfileHasCopy(context, extension_id),
                             environment_.known_profile_count.Run(), loaded))
    DeleteSharedData(extension_id);
}

bool GlobalExtensionStorage::AnotherProfileHasCopy(
    content::BrowserContext* excluded,
    const extensions::ExtensionId& extension_id) {
  for (Profile* profile : ProfilesWithCopy(extension_id)) {
    if (profile != excluded)
      return true;
  }
  return false;
}

void GlobalExtensionStorage::LoadPersistedIds() {
  if (ids_loaded_)
    return;
  ids_loaded_ = true;
  const base::FilePath root = Root();
  if (root.empty())
    return;
  // One small file read the first time a storage call needs the set, like the
  // profile module's existence checks on the UI thread.
  std::string json;
  if (base::ReadFileToString(root.AppendASCII(kPersistedFileName), &json))
    ids_ = DecodeIds(json);
}

void GlobalExtensionStorage::PersistIds() {
  extensions::GetBackendTaskRunner()->PostTask(
      FROM_HERE,
      base::BindOnce(&WritePersistedIds, Root(), EncodeIds(ids_)));
}

void InstallGlobalExtensionStorage() {
  GlobalExtensionStorage::Get();
}

GlobalExtensionStorage::Environment DefaultGlobalStorageEnvironment() {
  return {base::BindRepeating(&UserDataDirectory),
          base::BindRepeating(&LoadedRegularProfiles),
          base::BindRepeating(&KnownProfileCount)};
}

}  // namespace shaar::extensions_host
