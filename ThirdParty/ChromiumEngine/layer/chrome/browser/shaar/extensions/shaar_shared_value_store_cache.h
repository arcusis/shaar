// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_SHARED_VALUE_STORE_CACHE_H_
#define CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_SHARED_VALUE_STORE_CACHE_H_

#include <map>
#include <memory>
#include <string>

#include "base/files/file_path.h"
#include "components/value_store/value_store.h"
#include "extensions/browser/api/storage/settings_namespace.h"
#include "extensions/browser/api/storage/value_store_cache.h"
#include "extensions/common/extension_id.h"

namespace shaar::extensions_host {

// The browser-wide chrome.storage.local or chrome.storage.sync area of global
// extensions. Every regular profile reads and writes the same stores, which
// live at `<root>/<extension id>/local` and `<root>/<extension id>/sync`.
//
// Created on the UI thread; every other method runs on the extensions storage
// backend sequence, like the per-profile caches this replaces.
class SharedValueStoreCache final : public extensions::ValueStoreCache {
 public:
  SharedValueStoreCache(
      const base::FilePath& root,
      extensions::settings_namespace::Namespace settings_namespace);
  SharedValueStoreCache(const SharedValueStoreCache&) = delete;
  SharedValueStoreCache& operator=(const SharedValueStoreCache&) = delete;
  ~SharedValueStoreCache() override;

  // The directory holding `extension_id`'s store for `settings_namespace`.
  static base::FilePath StoreDirectory(
      const base::FilePath& root,
      const extensions::ExtensionId& extension_id,
      extensions::settings_namespace::Namespace settings_namespace);

  // extensions::ValueStoreCache:
  void RunWithValueStoreForExtension(
      StorageCallback callback,
      scoped_refptr<const extensions::Extension> extension) override;
  void DeleteStorageSoon(const extensions::ExtensionId& extension_id) override;

  // True when a store for `extension_id` exists on disk or in memory.
  bool HasStore(const extensions::ExtensionId& extension_id);

 private:
  value_store::ValueStore* GetStore(const extensions::ExtensionId& extension_id);

  const base::FilePath root_;
  const extensions::settings_namespace::Namespace settings_namespace_;
  std::map<std::string, std::unique_ptr<value_store::ValueStore>> stores_;
};

}  // namespace shaar::extensions_host

#endif  // CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_SHARED_VALUE_STORE_CACHE_H_
