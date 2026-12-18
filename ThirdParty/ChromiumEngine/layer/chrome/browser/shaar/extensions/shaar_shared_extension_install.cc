// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/extensions/shaar_shared_extension_install.h"

#include <algorithm>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/json/json_writer.h"
#include "base/location.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/scoped_observation.h"
#include "base/strings/escape.h"
#include "base/strings/strcat.h"
#include "base/task/sequenced_task_runner.h"
#include "base/values.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_observer.h"
#include "chrome/browser/shaar/extensions/shaar_global_extension_storage.h"
#include "content/public/browser/storage_partition.h"
#include "extensions/browser/crx_installer.h"
#include "extensions/browser/disable_reason.h"
#include "extensions/browser/extension_prefs.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/install_approval.h"
#include "extensions/common/extension.h"
#include "extensions/common/manifest.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/shared_url_loader_factory.h"
#include "services/network/public/cpp/simple_url_loader.h"
#include "services/network/public/mojom/fetch_api.mojom-shared.h"

namespace shaar::extensions_host {
namespace {

constexpr net::NetworkTrafficAnnotationTag kSharedHomeTrafficAnnotation =
    net::DefineNetworkTrafficAnnotation("shaar_shared_extension_install", R"(
      semantics {
        sender: "Shaar Global Extensions"
        description:
          "Downloads the Chrome Web Store package of an extension the user "
          "made global, to install it into another Shaar profile."
        trigger:
          "A profile opens, or the user makes an extension global, and the "
          "extension is missing from that profile."
        data:
          "The extension ID, the browser version and the accepted package "
          "format. No cookies or user identifiers."
        destination: GOOGLE_OWNED_SERVICE
      }
      policy {
        cookies_allowed: NO
        setting:
          "Users manage global extensions in Shaar Settings > Extensions."
        policy_exception_justification:
          "Runs only for extensions the user made global."
      })");

class WebStoreInstallSteps final : public SharedHomeInstallSteps {
 public:
  WebStoreInstallSteps(
      Profile* profile,
      SharedHomeApproval approval,
      scoped_refptr<network::SharedURLLoaderFactory> url_loader_factory)
      : profile_(profile),
        approval_(std::move(approval)),
        url_loader_factory_(std::move(url_loader_factory)) {}

  void Download(const GURL& url, Downloaded done) override {
    auto request = std::make_unique<network::ResourceRequest>();
    request->url = url;
    request->credentials_mode = network::mojom::CredentialsMode::kOmit;
    loader_ = network::SimpleURLLoader::Create(std::move(request),
                                               kSharedHomeTrafficAnnotation);
    // The loader is owned here, so destroying the steps cancels the callback
    // and deletes a partial download.
    loader_->DownloadToTempFile(
        url_loader_factory_.get(),
        base::BindOnce(&WebStoreInstallSteps::OnDownloaded,
                       base::Unretained(this), std::move(done)));
  }

  void Install(const base::FilePath& crx_path,
               const std::string& extension_id,
               Installed done) override {
    installer_ = CreateInstaller(extension_id);
    installer_->set_expected_id(extension_id);
    installer_->set_is_gallery_install(true);
    installer_->set_allow_silent_install(true);
    installer_->set_delete_source(true);
    installer_->AddInstallerCallback(
        base::BindOnce(&WebStoreInstallSteps::OnInstalled,
                       weak_factory_.GetWeakPtr(), std::move(done)));
    // InstallCrx requires the Web Store publisher proof for this installer.
    installer_->InstallCrx(crx_path);
  }

 private:
  // With an approved manifest, the installer rejects a package that is older
  // than the approved version or asks for more permissions than that manifest
  // (a loose manifest check). Without one, it accepts only the approved
  // version, whose permissions the user approved.
  scoped_refptr<extensions::CrxInstaller> CreateInstaller(
      const std::string& extension_id) {
    if (!approval_.manifest) {
      auto installer = extensions::CrxInstaller::CreateSilent(profile_);
      installer->set_expected_version(approval_.version,
                                      /*fail_install_if_unexpected=*/true);
      return installer;
    }
    std::unique_ptr<extensions::InstallApproval> approval =
        extensions::InstallApproval::CreateWithNoInstallPrompt(
            profile_, extension_id, approval_.manifest->Clone(),
            /*strict_manifest_check=*/false);
    approval->minimum_version =
        std::make_unique<base::Version>(approval_.version);
    // The installer copies what it needs from `approval`.
    return extensions::CrxInstaller::Create(profile_, nullptr, approval.get());
  }

  void OnDownloaded(Downloaded done, base::FilePath crx_path) {
    loader_.reset();
    // May destroy this object; nothing runs after it.
    std::move(done).Run(std::move(crx_path));
  }

  void OnInstalled(Installed done,
                   const std::optional<extensions::CrxInstallError>& error) {
    // The installer calls this from inside its own method. Report after it
    // returns, so the receiver may release the installer.
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(std::move(done), !error.has_value()));
  }

  raw_ptr<Profile> profile_;
  const SharedHomeApproval approval_;
  scoped_refptr<network::SharedURLLoaderFactory> url_loader_factory_;
  std::unique_ptr<network::SimpleURLLoader> loader_;
  scoped_refptr<extensions::CrxInstaller> installer_;
  base::WeakPtrFactory<WebStoreInstallSteps> weak_factory_{this};
};

class SharedHomeInstall;

// Removes `install` from the active list and hands over its ownership.
std::unique_ptr<SharedHomeInstall> TakeActiveInstall(
    const SharedHomeInstall* install);

// One install of one extension into one profile: download, then install.
// Owned by ActiveInstalls() until it completes.
class SharedHomeInstall final : public ProfileObserver {
 public:
  SharedHomeInstall(Profile* profile,
                    std::string extension_id,
                    GURL download_url,
                    std::unique_ptr<SharedHomeInstallSteps> steps,
                    SharedHomeInstallFinished finished)
      : profile_(profile),
        extension_id_(std::move(extension_id)),
        download_url_(std::move(download_url)),
        steps_(std::move(steps)),
        finished_(std::move(finished)) {
    profile_observation_.Observe(profile);
  }

  bool Matches(const Profile* profile, std::string_view extension_id) const {
    return profile_.get() == profile && extension_id_ == extension_id;
  }

  base::WeakPtr<SharedHomeInstall> GetWeakPtr() {
    return weak_factory_.GetWeakPtr();
  }

  void Begin() {
    if (!download_url_.is_valid()) {
      Complete(SharedHomeInstallOutcome::kDownloadFailed);
      return;
    }
    steps_->Download(download_url_,
                     base::BindOnce(&SharedHomeInstall::OnDownloaded,
                                    weak_factory_.GetWeakPtr()));
  }

  // ProfileObserver:
  void OnProfileWillBeDestroyed(Profile* profile) override {
    Complete(SharedHomeInstallOutcome::kProfileGone);
  }

 private:
  void OnDownloaded(base::FilePath crx_path) {
    if (crx_path.empty()) {
      Complete(SharedHomeInstallOutcome::kDownloadFailed);
      return;
    }
    steps_->Install(crx_path, extension_id_,
                    base::BindOnce(&SharedHomeInstall::OnInstalled,
                                   weak_factory_.GetWeakPtr()));
  }

  void OnInstalled(bool installed) {
    Complete(installed ? SharedHomeInstallOutcome::kInstalled
                       : SharedHomeInstallOutcome::kInstallFailed);
  }

  // Runs once. Deletes this install; nothing may touch members afterwards.
  void Complete(SharedHomeInstallOutcome outcome) {
    // Leave the active list first: `finished` may start the next install.
    std::unique_ptr<SharedHomeInstall> self = TakeActiveInstall(this);
    weak_factory_.InvalidateWeakPtrs();
    profile_observation_.Reset();
    // Destroying the steps cancels an unfinished download.
    steps_.reset();
    profile_ = nullptr;
    SharedHomeInstallFinished finished = std::move(finished_);
    if (finished)
      std::move(finished).Run(outcome);
  }

  raw_ptr<Profile> profile_;
  const std::string extension_id_;
  const GURL download_url_;
  std::unique_ptr<SharedHomeInstallSteps> steps_;
  SharedHomeInstallFinished finished_;
  base::ScopedObservation<Profile, ProfileObserver> profile_observation_{this};
  base::WeakPtrFactory<SharedHomeInstall> weak_factory_{this};
};

std::vector<std::unique_ptr<SharedHomeInstall>>& ActiveInstalls() {
  static base::NoDestructor<std::vector<std::unique_ptr<SharedHomeInstall>>>
      installs;
  return *installs;
}

std::unique_ptr<SharedHomeInstall> TakeActiveInstall(
    const SharedHomeInstall* install) {
  auto& installs = ActiveInstalls();
  auto found = std::ranges::find_if(
      installs, [install](const auto& entry) { return entry.get() == install; });
  if (found == installs.end())
    return nullptr;
  std::unique_ptr<SharedHomeInstall> owned = std::move(*found);
  installs.erase(found);
  return owned;
}

// A copy the user approved: a Web Store extension at the approved version or
// newer. A copy disabled because an update asked for more permissions carries
// permissions the user has not accepted, and a blocked copy is not counted.
bool IsApprovedCopy(Profile* profile,
                    const std::string& extension_id,
                    const base::Version& approved_version) {
  const extensions::Extension* extension =
      extensions::ExtensionRegistry::Get(profile)->GetExtensionById(
          extension_id, extensions::ExtensionRegistry::ENABLED |
                            extensions::ExtensionRegistry::DISABLED);
  if (!extension || !extension->is_extension() ||
      !extension->from_webstore() ||
      extension->version().CompareTo(approved_version) < 0) {
    return false;
  }
  const extensions::ExtensionPrefs* prefs =
      extensions::ExtensionPrefs::Get(profile);
  return prefs &&
         !prefs->HasDisableReason(
             extension_id,
             extensions::disable_reason::DISABLE_PERMISSIONS_INCREASE);
}

}  // namespace

SharedHomeApproval::SharedHomeApproval() = default;
SharedHomeApproval::SharedHomeApproval(base::Version version,
                                       std::optional<base::DictValue> manifest)
    : version(std::move(version)), manifest(std::move(manifest)) {}
SharedHomeApproval::SharedHomeApproval(SharedHomeApproval&&) = default;
SharedHomeApproval& SharedHomeApproval::operator=(SharedHomeApproval&&) =
    default;
SharedHomeApproval::~SharedHomeApproval() = default;

std::optional<base::DictValue> FindApprovedSharedHomeManifest(
    const std::vector<Profile*>& profiles,
    const Profile* target,
    const std::string& extension_id,
    const base::Version& approved_version) {
  if (!approved_version.IsValid())
    return std::nullopt;
  for (Profile* profile : profiles) {
    if (!profile || profile == target ||
        !IsApprovedCopy(profile, extension_id, approved_version)) {
      continue;
    }
    return extensions::ExtensionRegistry::Get(profile)
        ->GetInstalledExtension(extension_id)
        ->manifest()
        ->value()
        ->Clone();
  }
  return std::nullopt;
}

std::optional<base::DictValue> FindApprovedSharedHomeManifest(
    const Profile* target,
    const std::string& extension_id,
    const base::Version& approved_version) {
  return FindApprovedSharedHomeManifest(LoadedRegularProfiles(), target,
                                        extension_id, approved_version);
}

GURL SharedHomeCrxDownloadURL(const GURL& update_url,
                              std::string_view extension_id,
                              std::string_view browser_version) {
  if (!update_url.is_valid() || !update_url.SchemeIsHTTPOrHTTPS() ||
      update_url.has_query() || extension_id.empty() ||
      browser_version.empty()) {
    return GURL();
  }
  const std::string request = base::EscapeQueryParamValue(
      base::StrCat({"id=", extension_id, "&installsource=ondemand&uc"}),
      /*use_plus=*/true);
  const std::string query =
      base::StrCat({"response=redirect&prodversion=", browser_version,
                    "&acceptformat=crx3&x=", request});
  GURL::Replacements replacements;
  replacements.SetQueryStr(query);
  return update_url.ReplaceComponents(replacements);
}

std::optional<std::string> SharedHomeInstallEventPayload(
    std::string_view extension_id,
    SharedHomeInstallOutcome outcome) {
  base::DictValue payload;
  payload.Set("schemaVersion", 1);
  payload.Set("source", "sharedHome");
  payload.Set("extensionId", extension_id);
  switch (outcome) {
    case SharedHomeInstallOutcome::kInstalled:
      payload.Set("kind", "installCompleted");
      break;
    case SharedHomeInstallOutcome::kDownloadFailed:
      payload.Set("kind", "installFailed");
      payload.Set("reason", "download");
      break;
    case SharedHomeInstallOutcome::kInstallFailed:
      payload.Set("kind", "installFailed");
      payload.Set("reason", "install");
      break;
    case SharedHomeInstallOutcome::kProfileGone:
      return std::nullopt;
  }
  std::string json;
  if (!base::JSONWriter::Write(base::Value(std::move(payload)), &json))
    return std::nullopt;
  return json;
}

std::unique_ptr<SharedHomeInstallSteps> CreateWebStoreInstallSteps(
    Profile* profile,
    SharedHomeApproval approval) {
  return CreateWebStoreInstallSteps(
      profile, std::move(approval),
      profile->GetDefaultStoragePartition()
          ->GetURLLoaderFactoryForBrowserProcess());
}

std::unique_ptr<SharedHomeInstallSteps> CreateWebStoreInstallSteps(
    Profile* profile,
    SharedHomeApproval approval,
    scoped_refptr<network::SharedURLLoaderFactory> url_loader_factory) {
  return std::make_unique<WebStoreInstallSteps>(
      profile, std::move(approval), std::move(url_loader_factory));
}

bool StartSharedHomeInstall(Profile* profile,
                            const std::string& extension_id,
                            const GURL& download_url,
                            std::unique_ptr<SharedHomeInstallSteps> steps,
                            SharedHomeInstallFinished finished) {
  CHECK(profile);
  CHECK(steps);
  auto& installs = ActiveInstalls();
  if (std::ranges::any_of(installs, [&](const auto& install) {
        return install->Matches(profile, extension_id);
      })) {
    return false;
  }
  auto install = std::make_unique<SharedHomeInstall>(
      profile, extension_id, download_url, std::move(steps),
      std::move(finished));
  base::WeakPtr<SharedHomeInstall> weak_install = install->GetWeakPtr();
  installs.push_back(std::move(install));
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(&SharedHomeInstall::Begin, weak_install));
  return true;
}

size_t ActiveSharedHomeInstallCountForTesting() {
  return ActiveInstalls().size();
}

}  // namespace shaar::extensions_host
