// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/extensions/shaar_shared_value_store_cache.h"

#include <limits>
#include <utility>

#include "base/check.h"
#include "base/files/file_util.h"
#include "components/value_store/leveldb_value_store.h"
#include "extensions/browser/api/storage/backend_task_runner.h"
#include "extensions/browser/api/storage/settings_storage_quota_enforcer.h"
#include "extensions/browser/api/storage/weak_unlimited_settings_storage.h"
#include "extensions/common/api/storage.h"
#include "extensions/common/extension.h"
#include "extensions/common/permissions/permissions_data.h"

namespace shaar::extensions_host {

namespace {

using extensions::SettingsStorageQuotaEnforcer;
using extensions::settings_namespace::Namespace;

const char* AreaDirectoryName(Namespace settings_namespace) {
  return settings_namespace == extensions::settings_namespace::SYNC ? "sync"
                                                                    : "local";
}

// Limits copied from the per-profile caches so a global extension sees the
// same quotas it had before it became global.
SettingsStorageQuotaEnforcer::Limits QuotaLimits(Namespace settings_namespace) {
  if (settings_namespace == extensions::settings_namespace::SYNC) {
    return {static_cast<size_t>(extensions::api::storage::sync::QUOTA_BYTES),
            static_cast<size_t>(
                extensions::api::storage::sync::QUOTA_BYTES_PER_ITEM),
            static_cast<size_t>(extensions::api::storage::sync::MAX_ITEMS)};
  }
  return {static_cast<size_t>(extensions::api::storage::local::QUOTA_BYTES),
          std::numeric_limits<size_t>::max(),
          std::numeric_limits<size_t>::max()};
}

bool HasUnlimitedStorage(const extensions::Extension& extension) {
  return extension.permissions_data()->HasAPIPermission(
      extensions::mojom::APIPermissionID::kUnlimitedStorage);
}

}  // namespace

SharedValueStoreCache::SharedValueStoreCache(const base::FilePath& root,
                                             Namespace settings_namespace)
    : root_(root), settings_namespace_(settings_namespace) {}

SharedValueStoreCache::~SharedValueStoreCache() {
  DCHECK(extensions::IsOnBackendSequence());
}

// static
base::FilePath SharedValueStoreCache::StoreDirectory(
    const base::FilePath& root,
    const extensions::ExtensionId& extension_id,
    Namespace settings_namespace) {
  return root.AppendASCII(extension_id)
      .AppendASCII(AreaDirectoryName(settings_namespace));
}

void SharedValueStoreCache::RunWithValueStoreForExtension(
    StorageCallback callback,
    scoped_refptr<const extensions::Extension> extension) {
  DCHECK(extensions::IsOnBackendSequence());
  value_store::ValueStore* store = GetStore(extension->id());
  if (!HasUnlimitedStorage(*extension)) {
    std::move(callback).Run(store);
    return;
  }
  extensions::WeakUnlimitedSettingsStorage unlimited(store);
  std::move(callback).Run(&unlimited);
}

void SharedValueStoreCache::DeleteStorageSoon(
    const extensions::ExtensionId& extension_id) {
  DCHECK(extensions::IsOnBackendSequence());
  stores_.erase(extension_id);
  base::DeletePathRecursively(
      StoreDirectory(root_, extension_id, settings_namespace_));
  // Drop the extension folder once neither area keeps data. A non-empty folder
  // is left alone, so deleting one area never removes the other.
  base::DeleteFile(root_.AppendASCII(extension_id));
}

bool SharedValueStoreCache::HasStore(
    const extensions::ExtensionId& extension_id) {
  DCHECK(extensions::IsOnBackendSequence());
  return stores_.contains(extension_id) ||
         base::DirectoryExists(
             StoreDirectory(root_, extension_id, settings_namespace_));
}

value_store::ValueStore* SharedValueStoreCache::GetStore(
    const extensions::ExtensionId& extension_id) {
  auto found = stores_.find(extension_id);
  if (found != stores_.end())
    return found->second.get();

  const base::FilePath directory =
      StoreDirectory(root_, extension_id, settings_namespace_);
  base::CreateDirectory(directory.DirName());
  auto store = std::make_unique<SettingsStorageQuotaEnforcer>(
      QuotaLimits(settings_namespace_),
      std::make_unique<value_store::LeveldbValueStore>(
          "Extensions.Database.Shared", directory));
  value_store::ValueStore* raw_store = store.get();
  stores_[extension_id] = std::move(store);
  return raw_store;
}

}  // namespace shaar::extensions_host
