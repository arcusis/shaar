// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_GLOBAL_EXTENSION_TRANSFER_H_
#define CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_GLOBAL_EXTENSION_TRANSFER_H_

#include <set>
#include <vector>

#include "base/functional/callback.h"
#include "base/memory/scoped_refptr.h"
#include "base/memory/weak_ptr.h"
#include "extensions/common/extension_id.h"

class Profile;

namespace extensions {
class Extension;
}

namespace shaar::extensions_host {

// Runs on the UI thread with whether every area was copied.
using TransferDone = base::OnceCallback<void(bool success)>;

// Promotion: copies the acting profile's own local, sync and session storage
// into the shared store, so the profile that is already signed in stays signed
// in everywhere. An area whose shared store already holds data is left alone.
// The extension must not be in the global set yet, or the profile's own
// storage would not be reachable.
void SeedSharedStorage(base::WeakPtr<Profile> profile,
                       scoped_refptr<const extensions::Extension> extension,
                       TransferDone done);

// Demotion, one profile: replaces that profile's own storage with the shared
// store. The shared store is left in place, and the extension stays global, so
// this writes to the profile's own areas explicitly. It fails when the profile
// goes away before every area was copied.
void RestoreProfileStorage(
    base::WeakPtr<Profile> profile,
    scoped_refptr<const extensions::Extension> extension,
    TransferDone done);

// One profile's restore, started with the callback that reports its result.
using RestoreStep = base::OnceCallback<void(TransferDone)>;

// Starts every restore step. When all of them succeeded `commit` runs, then
// `done(true)` is reported; if any step failed `commit` never runs and
// `done(false)` is reported. With no steps `commit` runs at once.
void RestoreThenCommit(std::vector<RestoreStep> restores,
                       base::OnceClosure commit,
                       TransferDone done);

class GlobalExtensionStorage;

// Demotes `extension_id` to per-profile storage.
//
// Every restore step copies the shared store into one profile that holds the
// extension (the steps exist only for such profiles). The extension stays
// global until all of them succeeded, so writes made during the copy still
// reach the shared store and the profiles' own areas are not reachable by
// accident. Only then is the global set replaced with `ids_after`, and the
// shared data deleted when no profile that is not loaded could still need it.
// A failed step leaves the extension global with its shared data intact.
void DemoteExtension(GlobalExtensionStorage& storage,
                     const extensions::ExtensionId& extension_id,
                     std::set<extensions::ExtensionId> ids_after,
                     std::vector<RestoreStep> restores,
                     TransferDone done);

// What a restore finds at its target profile.
enum class RestoreTargetState {
  // The area exists and can be written.
  kReady,
  // This build has no such area (for example chrome.storage.sync), so there is
  // nothing to restore and nothing is missing.
  kNothingToRestore,
  // The profile or its storage frontend is gone, for example because the
  // profile closed mid-demotion. The restore has failed.
  kGone,
};

RestoreTargetState ClassifyRestoreTarget(bool profile_alive,
                                         bool frontend_present,
                                         bool area_enabled);

}  // namespace shaar::extensions_host

#endif  // CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_GLOBAL_EXTENSION_TRANSFER_H_
