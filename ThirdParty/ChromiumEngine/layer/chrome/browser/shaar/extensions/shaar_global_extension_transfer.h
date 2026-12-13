// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_GLOBAL_EXTENSION_TRANSFER_H_
#define CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_GLOBAL_EXTENSION_TRANSFER_H_

#include "base/functional/callback.h"
#include "base/memory/scoped_refptr.h"
#include "base/memory/weak_ptr.h"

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

// Demotion: replaces the acting profile's own storage with the shared store,
// then deletes the shared store. The extension must already be out of the
// global set, so ordinary storage calls reach the profile's own areas.
// Nothing is deleted when a copy fails.
void RestoreProfileStorage(
    base::WeakPtr<Profile> profile,
    scoped_refptr<const extensions::Extension> extension,
    TransferDone done);

}  // namespace shaar::extensions_host

#endif  // CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_GLOBAL_EXTENSION_TRANSFER_H_
