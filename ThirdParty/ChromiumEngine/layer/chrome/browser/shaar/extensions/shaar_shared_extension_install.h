// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_SHARED_EXTENSION_INSTALL_H_
#define CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_SHARED_EXTENSION_INSTALL_H_

#include <stddef.h>

#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "base/files/file_path.h"
#include "base/functional/callback.h"
#include "base/memory/scoped_refptr.h"
#include "base/values.h"
#include "base/version.h"
#include "url/gurl.h"

class Profile;
namespace network {
class SharedURLLoaderFactory;
}  // namespace network

// Installs a global extension that is missing from one regular profile by
// downloading its Chrome Web Store CRX directly and installing it silently.
//
// Why not ExtensionUpdater::CheckNow: an extension that is not installed yet
// goes through the XML ExtensionDownloader, and ungoogled-chromium's
// disable-webstore-urls.patch removes the loop in
// ExtensionDownloader::DoStartAllPending that starts its manifest fetches.
// CheckNow therefore queues the pending install and never downloads it.
// Patch 0182 re-enables only update_client, which serves extensions that are
// already installed, so an outdated copy still updates through CheckNow.
namespace shaar::extensions_host {

// The Web Store "redirect" request for one CRX: the update service answers
// with a redirect to the package. `update_url` is the Web Store update URL.
GURL SharedHomeCrxDownloadURL(const GURL& update_url,
                              std::string_view extension_id,
                              std::string_view browser_version);

enum class SharedHomeInstallOutcome {
  kInstalled,
  kDownloadFailed,
  kInstallFailed,
  // The profile is being destroyed. Nothing is reported for it.
  kProfileGone,
};

// The SHAAR_EVENT_EXTENSION payload for a finished install, or nullopt when
// nothing is reported (`kProfileGone`).
std::optional<std::string> SharedHomeInstallEventPayload(
    std::string_view extension_id,
    SharedHomeInstallOutcome outcome);

// What the user approved when the extension was made global. The Web Store
// serves its current version, so the install checks the package against this
// instead of granting whatever the package asks for.
struct SharedHomeApproval {
  SharedHomeApproval();
  SharedHomeApproval(base::Version version,
                     std::optional<base::DictValue> manifest);
  SharedHomeApproval(SharedHomeApproval&&);
  SharedHomeApproval& operator=(SharedHomeApproval&&);
  ~SharedHomeApproval();

  // The approved version. An older package is rejected.
  base::Version version;
  // The manifest of an approved copy in another profile. A newer package is
  // accepted only if it asks for no more permissions than this manifest.
  // Without one, only `version` itself is accepted.
  std::optional<base::DictValue> manifest;
};

// The manifest of an approved copy of `extension_id` among `profiles`, skipping
// `target`: an enabled or user-disabled Web Store extension at
// `approved_version` or newer that is not waiting for the user to accept new
// permissions. nullopt when no profile has one.
std::optional<base::DictValue> FindApprovedSharedHomeManifest(
    const std::vector<Profile*>& profiles,
    const Profile* target,
    const std::string& extension_id,
    const base::Version& approved_version);
// Same, among the loaded regular profiles.
std::optional<base::DictValue> FindApprovedSharedHomeManifest(
    const Profile* target,
    const std::string& extension_id,
    const base::Version& approved_version);

// The two Chromium steps of one install. Destroying the steps cancels an
// unfinished download; neither callback runs after that.
class SharedHomeInstallSteps {
 public:
  // An empty path means the download failed.
  using Downloaded = base::OnceCallback<void(base::FilePath crx_path)>;
  using Installed = base::OnceCallback<void(bool installed)>;

  virtual ~SharedHomeInstallSteps() = default;
  virtual void Download(const GURL& url, Downloaded done) = 0;
  // Owns `crx_path` from here on and deletes it.
  virtual void Install(const base::FilePath& crx_path,
                       const std::string& extension_id,
                       Installed done) = 0;
};

// Steps backed by the profile's browser-process URL loader factory and a Web
// Store CrxInstaller that installs without a prompt only what `approval`
// covers. The CRX must carry the Web Store publisher proof and the expected
// ID. The caller keeps `profile` alive for the steps' lifetime.
std::unique_ptr<SharedHomeInstallSteps> CreateWebStoreInstallSteps(
    Profile* profile,
    SharedHomeApproval approval);
// Same steps downloading through `url_loader_factory`.
std::unique_ptr<SharedHomeInstallSteps> CreateWebStoreInstallSteps(
    Profile* profile,
    SharedHomeApproval approval,
    scoped_refptr<network::SharedURLLoaderFactory> url_loader_factory);

using SharedHomeInstallFinished =
    base::OnceCallback<void(SharedHomeInstallOutcome)>;

// Starts one install of `extension_id` into `profile` from `download_url`
// (see SharedHomeCrxDownloadURL). The install observes the profile and stops,
// reporting kProfileGone, before the profile is destroyed: that cancels a
// running download and drops the install's Profile pointer. A CrxInstaller
// that already started keeps a keep-alive on the profile until it finishes
// and stops on its own at profile shutdown; only its result is dropped.
// Returns false, without running `finished`,
// when the same extension is already being installed into that profile.
// `finished` runs exactly once otherwise, never synchronously.
bool StartSharedHomeInstall(Profile* profile,
                            const std::string& extension_id,
                            const GURL& download_url,
                            std::unique_ptr<SharedHomeInstallSteps> steps,
                            SharedHomeInstallFinished finished);

size_t ActiveSharedHomeInstallCountForTesting();

}  // namespace shaar::extensions_host

#endif  // CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_SHARED_EXTENSION_INSTALL_H_
