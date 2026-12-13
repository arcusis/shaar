// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/extensions/shaar_global_extension_transfer.h"

#include <algorithm>
#include <map>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include "base/barrier_callback.h"
#include "base/functional/bind.h"
#include "base/task/bind_post_task.h"
#include "base/values.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/shaar/extensions/shaar_global_extension_storage.h"
#include "components/value_store/value_store.h"
#include "extensions/browser/api/storage/backend_task_runner.h"
#include "content/public/browser/browser_thread.h"
#include "extensions/browser/api/storage/session_storage_manager.h"
#include "extensions/browser/api/storage/storage_area_namespace.h"
#include "extensions/browser/api/storage/storage_frontend.h"
#include "extensions/browser/api/storage/value_store_cache.h"
#include "extensions/common/extension.h"

namespace shaar::extensions_host {

namespace {

using extensions::StorageAreaNamespace;
using extensions::StorageFrontend;
using extensions::ValueStoreCache;
using extensions::settings_namespace::Namespace;
using value_store::ValueStore;

using AreaDone = base::OnceCallback<void(bool)>;
using ExtensionRef = scoped_refptr<const extensions::Extension>;

constexpr Namespace kValueAreas[] = {extensions::settings_namespace::LOCAL,
                                     extensions::settings_namespace::SYNC};

StorageAreaNamespace AreaFor(Namespace settings_namespace) {
  return settings_namespace == extensions::settings_namespace::SYNC
             ? StorageAreaNamespace::kSync
             : StorageAreaNamespace::kLocal;
}

AreaDone ToUIThread(AreaDone done) {
  return base::BindPostTask(content::GetUIThreadTaskRunner({}),
                            std::move(done));
}

// The profile's own frontend, or null when this area is not available there
// (for example a build without chrome.storage.sync).
StorageFrontend* OwnFrontend(Profile* profile, Namespace settings_namespace) {
  StorageFrontend* frontend = StorageFrontend::Get(profile);
  return frontend && frontend->IsStorageEnabled(settings_namespace) ? frontend
                                                                    : nullptr;
}

bool AllSucceeded(const std::vector<bool>& results) {
  return std::all_of(results.begin(), results.end(),
                     [](bool ok) { return ok; });
}

// One area finished; the barrier fires once every area has reported.
void ReportArea(base::RepeatingCallback<void(bool)> barrier, bool ok) {
  barrier.Run(ok);
}

void FinishAreas(TransferDone done, std::vector<bool> results) {
  std::move(done).Run(AllSucceeded(results));
}

// ---- Seeding ---------------------------------------------------------------

// Backend sequence: fills the shared store from `own` unless it has data.
void FillSharedStore(base::DictValue values, bool* ok, ValueStore* shared) {
  if (!shared) {
    *ok = false;
    return;
  }
  ValueStore::ReadResult existing = shared->GetKeys();
  if (!existing.status().ok()) {
    *ok = false;
    return;
  }
  if (!existing.settings().empty())
    return;
  *ok = shared->Set(ValueStore::DEFAULTS, values).status().ok();
}

// Backend sequence, called with the acting profile's own store.
void CopyOwnToShared(ValueStoreCache* shared_cache,
                     ExtensionRef extension,
                     AreaDone done,
                     ValueStore* own) {
  if (!own) {
    std::move(done).Run(false);
    return;
  }
  ValueStore::ReadResult read = own->Get();
  if (!read.status().ok()) {
    std::move(done).Run(false);
    return;
  }
  base::DictValue values = read.PassSettings();
  if (values.empty()) {
    std::move(done).Run(true);
    return;
  }
  bool ok = true;
  shared_cache->RunWithValueStoreForExtension(
      base::BindOnce(&FillSharedStore, std::move(values), &ok), extension);
  std::move(done).Run(ok);
}

void SeedValueArea(Profile* profile,
                   ExtensionRef extension,
                   Namespace settings_namespace,
                   AreaDone done) {
  StorageFrontend* frontend = OwnFrontend(profile, settings_namespace);
  if (!frontend) {
    std::move(done).Run(true);
    return;
  }
  ValueStoreCache* shared_cache =
      GlobalExtensionStorage::Get().GetValueStoreCache(settings_namespace);
  frontend->RunWithStorage(
      extension, settings_namespace,
      base::BindOnce(&CopyOwnToShared, shared_cache, extension,
                     ToUIThread(std::move(done))));
}

void SeedSessionArea(Profile* profile,
                     const extensions::ExtensionId& extension_id,
                     AreaDone done) {
  auto* own = extensions::SessionStorageManager::GetForBrowserContext(profile);
  auto* shared = GlobalExtensionStorage::Get().GetSessionStorageManager();
  bool ok = true;
  if (shared->GetKeys(extension_id).empty()) {
    std::map<std::string, base::Value> values;
    for (const auto& [key, value] : own->GetAll(extension_id))
      values.emplace(key, value->Clone());
    std::vector<extensions::SessionStorageManager::ValueChange> changes;
    std::string error;
    if (!values.empty())
      ok = shared->Set(extension_id, std::move(values), changes, &error);
  }
  std::move(done).Run(ok);
}

// ---- Restoring -------------------------------------------------------------

struct AreaTarget {
  base::WeakPtr<Profile> profile;
  ExtensionRef extension;
  Namespace settings_namespace;
};

// The target's own storage frontend, or null when the profile is gone.
StorageFrontend* LiveFrontend(const AreaTarget& target) {
  return target.profile ? StorageFrontend::Get(target.profile.get()) : nullptr;
}

RestoreTargetState StateOf(const AreaTarget& target) {
  StorageFrontend* frontend = LiveFrontend(target);
  return ClassifyRestoreTarget(
      !!target.profile, frontend != nullptr,
      frontend && frontend->IsStorageEnabled(target.settings_namespace));
}

void FinishRestoreWrite(AreaDone done, StorageFrontend::ResultStatus status) {
  std::move(done).Run(status.success);
}

void WriteRestoredValues(AreaTarget target,
                         AreaDone done,
                         base::DictValue values,
                         StorageFrontend::ResultStatus cleared) {
  if (!cleared.success || StateOf(target) != RestoreTargetState::kReady) {
    std::move(done).Run(false);
    return;
  }
  if (values.empty()) {
    std::move(done).Run(true);
    return;
  }
  // The extension is still global while it is restored, so the write names the
  // profile's own area explicitly.
  LiveFrontend(target)->Set(
      target.extension, AreaFor(target.settings_namespace), std::move(values),
      base::BindOnce(&FinishRestoreWrite, std::move(done)),
      /*allow_shared=*/false);
}

// UI thread, with the shared store's contents.
void ReplaceOwnValues(AreaTarget target,
                      AreaDone done,
                      bool read_ok,
                      base::DictValue values) {
  // A target that vanished since the read started is a failed restore, never
  // a finished one.
  if (!read_ok || StateOf(target) != RestoreTargetState::kReady) {
    std::move(done).Run(false);
    return;
  }
  LiveFrontend(target)->Clear(
      target.extension, AreaFor(target.settings_namespace),
      base::BindOnce(&WriteRestoredValues, target, std::move(done),
                     std::move(values)),
      /*allow_shared=*/false);
}

// Backend sequence, called with the shared store.
void ReadSharedStore(base::OnceCallback<void(bool, base::DictValue)> reply,
                     ValueStore* shared) {
  if (!shared) {
    std::move(reply).Run(false, base::DictValue());
    return;
  }
  ValueStore::ReadResult read = shared->Get();
  const bool ok = read.status().ok();
  std::move(reply).Run(ok, ok ? read.PassSettings() : base::DictValue());
}

void RestoreValueArea(AreaTarget target, AreaDone done) {
  switch (StateOf(target)) {
    case RestoreTargetState::kGone:
      std::move(done).Run(false);
      return;
    case RestoreTargetState::kNothingToRestore:
      std::move(done).Run(true);
      return;
    case RestoreTargetState::kReady:
      break;
  }
  ValueStoreCache* shared_cache =
      GlobalExtensionStorage::Get().GetValueStoreCache(
          target.settings_namespace);
  auto reply = base::BindPostTask(
      content::GetUIThreadTaskRunner({}),
      base::BindOnce(&ReplaceOwnValues, target, std::move(done)));
  extensions::GetBackendTaskRunner()->PostTask(
      FROM_HERE,
      base::BindOnce(&ValueStoreCache::RunWithValueStoreForExtension,
                     base::Unretained(shared_cache),
                     base::BindOnce(&ReadSharedStore, std::move(reply)),
                     target.extension));
}

void RestoreSessionArea(Profile* profile,
                        const extensions::ExtensionId& extension_id,
                        AreaDone done) {
  auto* own = extensions::SessionStorageManager::GetForBrowserContext(profile);
  auto* shared = GlobalExtensionStorage::Get().GetSessionStorageManager();
  std::map<std::string, base::Value> values;
  for (const auto& [key, value] : shared->GetAll(extension_id))
    values.emplace(key, value->Clone());
  own->Clear(extension_id);
  bool ok = true;
  if (!values.empty()) {
    std::vector<extensions::SessionStorageManager::ValueChange> changes;
    std::string error;
    ok = own->Set(extension_id, std::move(values), changes, &error);
  }
  std::move(done).Run(ok);
}

// ---- Committing a demotion -------------------------------------------------

void CommitIfAllSucceeded(base::OnceClosure commit,
                          TransferDone done,
                          std::vector<bool> results) {
  const bool success = AllSucceeded(results);
  if (success)
    std::move(commit).Run();
  std::move(done).Run(success);
}

// Replaces the global set, then drops the shared data unless a profile that is
// not loaded could still hold a copy that needs it.
void CommitDemotion(GlobalExtensionStorage* storage,
                    extensions::ExtensionId extension_id,
                    std::set<extensions::ExtensionId> ids_after) {
  storage->SetGlobalIds(std::move(ids_after));
  if (storage->AllKnownProfilesLoaded())
    storage->DeleteSharedData(extension_id);
}

}  // namespace

void SeedSharedStorage(base::WeakPtr<Profile> profile,
                       ExtensionRef extension,
                       TransferDone done) {
  if (!profile || !extension) {
    std::move(done).Run(false);
    return;
  }
  auto barrier = base::BarrierCallback<bool>(
      std::size(kValueAreas) + 1,
      base::BindOnce(&FinishAreas, std::move(done)));
  for (Namespace area : kValueAreas) {
    SeedValueArea(profile.get(), extension, area,
                  base::BindOnce(&ReportArea, barrier));
  }
  SeedSessionArea(profile.get(), extension->id(),
                  base::BindOnce(&ReportArea, barrier));
}

void RestoreProfileStorage(base::WeakPtr<Profile> profile,
                           ExtensionRef extension,
                           TransferDone done) {
  if (!profile || !extension) {
    std::move(done).Run(false);
    return;
  }
  auto barrier = base::BarrierCallback<bool>(
      std::size(kValueAreas) + 1,
      base::BindOnce(&FinishAreas, std::move(done)));
  for (Namespace area : kValueAreas) {
    RestoreValueArea({profile, extension, area},
                     base::BindOnce(&ReportArea, barrier));
  }
  RestoreSessionArea(profile.get(), extension->id(),
                     base::BindOnce(&ReportArea, barrier));
}

void RestoreThenCommit(std::vector<RestoreStep> restores,
                       base::OnceClosure commit,
                       TransferDone done) {
  if (restores.empty()) {
    CommitIfAllSucceeded(std::move(commit), std::move(done), {});
    return;
  }
  auto barrier = base::BarrierCallback<bool>(
      restores.size(),
      base::BindOnce(&CommitIfAllSucceeded, std::move(commit),
                     std::move(done)));
  for (RestoreStep& restore : restores)
    std::move(restore).Run(base::BindOnce(&ReportArea, barrier));
}

void DemoteExtension(GlobalExtensionStorage& storage,
                     const extensions::ExtensionId& extension_id,
                     std::set<extensions::ExtensionId> ids_after,
                     std::vector<RestoreStep> restores,
                     TransferDone done) {
  if (!storage.IsGlobal(extension_id)) {
    storage.SetGlobalIds(std::move(ids_after));
    std::move(done).Run(true);
    return;
  }
  RestoreThenCommit(std::move(restores),
                    base::BindOnce(&CommitDemotion, base::Unretained(&storage),
                                   extension_id, std::move(ids_after)),
                    std::move(done));
}

RestoreTargetState ClassifyRestoreTarget(bool profile_alive,
                                         bool frontend_present,
                                         bool area_enabled) {
  if (!profile_alive || !frontend_present)
    return RestoreTargetState::kGone;
  return area_enabled ? RestoreTargetState::kReady
                      : RestoreTargetState::kNothingToRestore;
}

}  // namespace shaar::extensions_host
