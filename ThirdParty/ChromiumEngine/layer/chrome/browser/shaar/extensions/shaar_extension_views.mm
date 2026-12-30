// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/extensions/shaar_extensions.h"

#import <AppKit/AppKit.h>

#include <pthread.h>

#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/json/json_reader.h"
#include "base/location.h"
#include "base/no_destructor.h"
#include "base/task/single_thread_task_runner.h"
#include "base/uuid.h"
#include "chrome/browser/extensions/component_loader.h"
#include "chrome/browser/extensions/extension_view.h"
#include "chrome/browser/extensions/extension_view_host.h"
#include "chrome/browser/extensions/extension_view_host_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/shaar/lifecycle/shaar_lifecycle.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#include "chrome/browser/ui/browser.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "content/public/browser/web_contents.h"
#include "ui/gfx/geometry/size.h"
#include "url/gurl.h"

namespace {

constexpr char kManagerID[] = "bphhlegomeaogfihjcipdbcfbgkcfafp";
struct FrameworkDevToolsBundle {
  const char* name;
  const char* id;
};
constexpr FrameworkDevToolsBundle kFrameworkDevTools[] = {
    {"react", "fmkadmapgofadopljbjfkapdkoienihi"},
    {"vue", "nhdogjmejiglipccpnnnanhbledajbpd"},
    {"angular", "ienfalfjdbdpebioblfackkekamfmbnh"},
};
thread_local std::string g_probe_extension_id;

shaar_error_code ProbeFailure(shaar_error_code code, const char* message,
                              shaar_error* error) {
  if (error) {
    const uint32_t size = error->size;
    if (size >= offsetof(shaar_error, code) + sizeof(error->code))
      error->code = code;
    if (size >= offsetof(shaar_error, platform_code) + sizeof(error->platform_code))
      error->platform_code = 0;
    if (size >= offsetof(shaar_error, message) + sizeof(error->message))
      error->message = {message, std::strlen(message)};
  }
  return code;
}

class EmbeddedExtensionView final : public extensions::ExtensionView {
 public:
  explicit EmbeddedExtensionView(extensions::ExtensionViewHost* host)
      : host_(host) {}

  gfx::NativeView GetNativeView() override {
    return host_->host_contents()->GetNativeView();
  }
  void ResizeDueToAutoResize(content::WebContents*,
                             const gfx::Size&) override {
    // Shaar hosts extension popups inside a docked side drawer that owns the
    // NSView frame; mutating the NSView size here shrinks WebContentsViewCocoa
    // away from its container and breaks hit-testing.
  }
  void RenderFrameCreated(content::RenderFrameHost*) override {
    if (content::WebContents* contents = host_->host_contents()) {
      contents->UpdateWebContentsVisibility(content::Visibility::VISIBLE);
    }
  }
  bool HandleKeyboardEvent(content::WebContents*,
                           const input::NativeWebKeyboardEvent&) override {
    return false;
  }
  void OnLoaded() override {
    if (content::WebContents* contents = host_->host_contents()) {
      contents->UpdateWebContentsVisibility(content::Visibility::VISIBLE);
      contents->Focus();
    }
  }

 private:
  extensions::ExtensionViewHost* host_;
};

struct PopupHost {
  shaar_engine* engine;
  shaar_profile* profile;
  shaar_window* window;
  shaar_tab* owner_tab;
  Browser* browser;
  std::unique_ptr<EmbeddedExtensionView> view;
  std::unique_ptr<extensions::ExtensionViewHost> host;
};

std::unordered_map<std::string, PopupHost>& Popups() {
  static base::NoDestructor<std::unordered_map<std::string, PopupHost>> popups;
  return *popups;
}

bool OwnedWindow(shaar_engine* engine, shaar_window* window) {
  return engine && window &&
         shaar::windows_tabs::Registry().FindWindowOwner(window) == engine;
}

struct ActivePopupTarget {
  shaar_tab* tab = nullptr;
  content::WebContents* contents = nullptr;
};

// Resolves the active regular tab belonging to `host`'s exact (engine, window,
// browser). Never crosses profiles, windows, or into a private/OTR browser,
// and never grants new activeTab permissions.
std::optional<ActivePopupTarget> ActiveTabForPopup(
    const PopupHost& host,
    shaar_tab* excluded_tab,
    bool require_active_browser) {
  if (!host.engine || !host.window || !host.browser)
    return std::nullopt;
  auto& registry = shaar::windows_tabs::Registry();
  Profile* browser_profile = host.browser->GetProfile();
  auto* state = registry.FindWindowState(host.engine, host.window);
  bool browser_matches_window_profile = false;
  if (state) {
    for (const auto& [profile_id, registered] : state->browsers_by_profile) {
      if (registered == host.browser) {
        browser_matches_window_profile = true;
        break;
      }
    }
  }
  TabStripModel* model = host.browser->tab_strip_model();
  content::WebContents* active =
      model ? model->GetActiveWebContents() : nullptr;
  const bool active_matches_profile =
      active && browser_profile &&
      active->GetBrowserContext() == browser_profile;
  auto regular = active_matches_profile
                     ? (require_active_browser
                            ? registry.FindSelectedRegularTab(host.engine,
                                                              active)
                            : registry.FindRegularTab(host.engine, active))
                     : std::nullopt;
  shaar::extensions_host::PopupTargetFacts facts = {
      .engine_quitting = registry.EngineQuitRequested(host.engine),
      .window_closing = !state || state->closing,
      .browser_closing = registry.IsClosingBrowser(host.browser),
      .browser_is_off_the_record =
          !browser_profile || browser_profile->IsOffTheRecord(),
      .browser_matches_window_profile = browser_matches_window_profile,
      .browser_is_active_in_window =
          state != nullptr && state->active_browser == host.browser,
      .active_tab_matches_browser =
          regular.has_value() &&
          registry.FindBrowserForTab(host.engine, host.window, regular->tab) ==
              host.browser,
      .active_tab_matches_window =
          regular.has_value() && regular->window == host.window,
      .active_tab_is_closing_tab =
          regular.has_value() && regular->tab == excluded_tab,
  };
  if (!shaar::extensions_host::CanUsePopupTarget(facts, require_active_browser))
    return std::nullopt;
  return ActivePopupTarget{regular->tab, active};
}

}  // namespace

namespace shaar::extensions_host {

bool CanUsePopupTarget(const PopupTargetFacts& facts,
                       bool require_active_browser) {
  if (facts.engine_quitting || facts.window_closing || facts.browser_closing ||
      facts.browser_is_off_the_record ||
      !facts.browser_matches_window_profile ||
      !facts.active_tab_matches_browser || !facts.active_tab_matches_window ||
      facts.active_tab_is_closing_tab) {
    return false;
  }
  if (require_active_browser && !facts.browser_is_active_in_window)
    return false;
  return true;
}

bool ValidProbeExtensionPath(const base::FilePath& data_root,
                             const base::FilePath& requested) {
  const base::FilePath canonical_data = base::MakeAbsoluteFilePath(data_root);
  const base::FilePath canonical_path = base::MakeAbsoluteFilePath(requested);
  if (canonical_data.empty() || canonical_path.empty())
    return false;
  const base::FilePath root = canonical_data.DirName();
  if (root.BaseName().value().rfind("arcusis-engine-probe-", 0) != 0 ||
      canonical_data != root.Append("Chromium") ||
      canonical_path != root.Append("Extension") ||
      !base::DirectoryExists(canonical_path))
    return false;
  std::string marker;
  return base::ReadFileToString(root.Append(".arcusis-probe"), &marker) &&
         marker == "arcusis-engine-probe-v1\n";
}

bool ValidPopupOrigin(std::string_view extension_id, const GURL& url) {
  return url.is_valid() && url.SchemeIs("chrome-extension") &&
         url.host() == extension_id && !url.has_username() &&
         !url.has_password() && !url.has_port();
}

std::optional<std::string> OpenPopup(shaar_engine* engine,
                                     shaar_profile* profile_handle,
                                     shaar_window* window,
                                     shaar_tab* tab,
                                     Browser* browser,
                                     Profile* profile,
                                     const extensions::Extension& extension,
                                     const GURL& url) {
  if (!OwnedWindow(engine, window) || !profile_handle || !browser || !profile ||
      profile->IsOffTheRecord() || browser->GetProfile() != profile ||
      !ValidPopupOrigin(extension.id(), url))
    return std::nullopt;
  auto host = extensions::ExtensionViewHostFactory::CreatePopupHost(
      extension, url, browser);
  if (!host || !host->host_contents() ||
      host->host_contents()->GetBrowserContext() != profile)
    return std::nullopt;
  auto view = std::make_unique<EmbeddedExtensionView>(host.get());
  host->set_view(view.get());
  std::string popup_id = base::Uuid::GenerateRandomV4().AsLowercaseString();
  auto [entry, inserted] = Popups().emplace(
      popup_id, PopupHost{engine, profile_handle, window, tab, browser,
                          std::move(view), std::move(host)});
  if (!inserted)
    return std::nullopt;
  // ExtensionHost::Close() (triggered when an extension popup calls
  // window.close(), e.g. Bitwarden after autofill/popout) invokes its
  // close_handler_ with a CHECK; always bind a deferred close handler so it
  // never traps with SIGTRAP.
  entry->second.host->SetCloseHandler(base::BindOnce(
      [](shaar_engine* target_engine, shaar_profile* target_profile,
         std::string target_popup_id, extensions::ExtensionHost*) {
        base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
            FROM_HERE,
            base::BindOnce(
                [](shaar_engine* eng, shaar_profile* prof, std::string id) {
                  ClosePopup(eng, prof, id);
                },
                target_engine, target_profile, std::move(target_popup_id)));
      },
      engine, profile_handle, popup_id));
  auto reopened = Popups().find(popup_id);
  if (reopened != Popups().end() && reopened->second.host)
    reopened->second.host->CreateRendererSoon();
  return popup_id;
}

content::WebContents* ProbePopupContents(shaar_engine* engine,
                                         shaar_profile* profile,
                                         shaar_window* window,
                                         shaar_tab* tab,
                                         std::string_view popup_id) {
  if (!engine || !profile || !window || !tab || popup_id.empty())
    return nullptr;
  auto entry = Popups().find(std::string(popup_id));
  if (entry == Popups().end())
    return nullptr;
  PopupHost& host = entry->second;
  auto& registry = shaar::windows_tabs::Registry();
  const bool tab_in_same_browser =
      host.owner_tab == tab ||
      (host.browser &&
       registry.FindBrowserForTab(engine, window, tab) == host.browser);
  if (host.engine != engine || host.profile != profile ||
      host.window != window || !tab_in_same_browser ||
      registry.FindTabWindow(tab) != window)
    return nullptr;
  content::WebContents* contents = host.host ? host.host->host_contents() : nullptr;
  if (!contents || !host.browser ||
      contents->GetBrowserContext() != host.browser->GetProfile())
    return nullptr;
  NSView* view = contents->GetNativeView().GetNativeNSView();
  if (!view || !view.window || view.window.isVisible)
    return nullptr;
  return contents;
}

content::WebContents* OwnerTabContentsForPopup(
    shaar_engine* engine,
    content::WebContents* popup_contents) {
  if (!engine || !popup_contents)
    return nullptr;
  for (const auto& [id, host] : Popups()) {
    if (host.engine != engine || !host.host ||
        host.host->host_contents() != popup_contents)
      continue;
    auto target =
        ActiveTabForPopup(host, /*excluded_tab=*/nullptr,
                          /*require_active_browser=*/true);
    return target ? target->contents : nullptr;
  }
  return nullptr;
}

bool ClosePopup(shaar_engine* engine,
                shaar_profile* profile,
                std::string_view popup_id) {
  auto entry = Popups().find(std::string(popup_id));
  if (entry == Popups().end() || entry->second.engine != engine ||
      entry->second.profile != profile)
    return false;
  PopupHost removed = std::move(entry->second);
  Popups().erase(entry);
  return true;
}

bool RegisterBundledManager(Profile* profile) {
  if (!profile || profile->IsOffTheRecord())
    return false;
  NSString* path = [[NSBundle mainBundle] pathForResource:@"ExtensionManager"
                                                   ofType:nil];
  if (!path)
    return false;
  auto* loader = extensions::ComponentLoader::Get(profile);
  if (!loader)
    return false;
  if (loader->Exists(kManagerID))
    return true;
  return loader->AddOrReplace(
             base::FilePath::FromUTF8Unsafe(path.UTF8String)) == kManagerID;
}

std::string_view FrameworkDevToolsID(std::string_view name) {
  for (const auto& bundle : kFrameworkDevTools) {
    if (name == bundle.name)
      return bundle.id;
  }
  return {};
}

bool ValidFrameworkDevToolsPath(const base::FilePath& root,
                                const base::FilePath& requested) {
  const base::FilePath canonical_root = base::MakeAbsoluteFilePath(root);
  const base::FilePath canonical_path = base::MakeAbsoluteFilePath(requested);
  return !canonical_root.empty() && !canonical_path.empty() &&
         !base::IsLink(requested) &&
         canonical_path.DirName() == canonical_root &&
         FrameworkDevToolsID(canonical_path.BaseName().AsUTF8Unsafe()).size() &&
         base::DirectoryExists(canonical_path);
}

bool FrameworkDevToolsManifestIsLocal(std::string_view manifest) {
  auto parsed = base::JSONReader::Read(manifest, base::JSON_PARSE_RFC);
  if (!parsed || !parsed->is_dict())
    return false;
  const auto allowed_match = [](const base::Value& value) {
    if (!value.is_string())
      return false;
    const std::string& match = value.GetString();
    return match == "http://localhost/*" ||
           match == "https://localhost/*" ||
           match == "http://127.0.0.1/*" ||
           match == "https://127.0.0.1/*";
  };
  const auto allowed_matches = [&](const base::ListValue* matches) {
    if (!matches || matches->empty())
      return false;
    for (const auto& match : *matches) {
      if (!allowed_match(match))
        return false;
    }
    return true;
  };
  const auto& dict = parsed->GetDict();
  if (!allowed_matches(dict.FindList("host_permissions")) ||
      dict.contains("optional_host_permissions"))
    return false;
  for (const char* field : {"content_scripts", "web_accessible_resources"}) {
    const auto* entries = dict.FindList(field);
    if (!entries)
      return false;
    for (const auto& entry : *entries) {
      if (!entry.is_dict() ||
          !allowed_matches(entry.GetDict().FindList("matches")))
        return false;
    }
  }
  return true;
}

bool RegisterBundledFrameworkDevTools(Profile* profile, std::string* failure) {
  if (failure)
    failure->clear();
  if (!profile || profile->IsOffTheRecord()) {
    if (failure)
      *failure = "regularProfileRequired";
    return false;
  }
  NSString* resources = [[NSBundle mainBundle] resourcePath];
  auto* loader = extensions::ComponentLoader::Get(profile);
  if (!resources || !loader) {
    if (failure)
      *failure = "bundleOrLoaderUnavailable";
    return false;
  }
  const base::FilePath root =
      base::FilePath::FromUTF8Unsafe(resources.UTF8String)
          .Append("FrameworkDevTools");
  for (const auto& bundle : kFrameworkDevTools) {
    const base::FilePath path = root.Append(bundle.name);
    if (!ValidFrameworkDevToolsPath(root, path)) {
      if (failure)
        *failure = std::string(bundle.name) + "MissingOrUnsafe";
      return false;
    }
    std::string manifest;
    if (!base::ReadFileToString(path.Append("manifest.json"), &manifest) ||
        !FrameworkDevToolsManifestIsLocal(manifest)) {
      if (failure)
        *failure = std::string(bundle.name) + "ManifestUnsafe";
      return false;
    }
    if (loader->Exists(bundle.id))
      continue;
    if (loader->AddOrReplace(path) != bundle.id) {
      if (failure)
        *failure = std::string(bundle.name) + "IdentityMismatch";
      return false;
    }
  }
  return true;
}

void ClosePopupsForWindow(shaar_engine* engine, shaar_window* window) {
  std::vector<PopupHost> removed;
  for (auto it = Popups().begin(); it != Popups().end();) {
    if (it->second.engine == engine && it->second.window == window) {
      removed.push_back(std::move(it->second));
      it = Popups().erase(it);
    } else {
      ++it;
    }
  }
}

void ClosePopupsForTab(shaar_engine* engine, shaar_tab* tab) {
  std::vector<PopupHost> removed;
  for (auto it = Popups().begin(); it != Popups().end();) {
    if (it->second.engine == engine && it->second.owner_tab == tab) {
      // Keep the popup open by retargeting to the active tab of the same
      // regular profile and window. Close only when no such tab remains.
      if (auto target =
              ActiveTabForPopup(it->second, tab,
                                /*require_active_browser=*/false)) {
        it->second.owner_tab = target->tab;
        ++it;
      } else {
        removed.push_back(std::move(it->second));
        it = Popups().erase(it);
      }
    } else {
      ++it;
    }
  }
}

void ClosePopupsForBrowser(shaar_engine* engine, Browser* browser) {
  std::vector<PopupHost> removed;
  for (auto it = Popups().begin(); it != Popups().end();) {
    if (it->second.engine == engine && it->second.browser == browser) {
      removed.push_back(std::move(it->second));
      it = Popups().erase(it);
    } else {
      ++it;
    }
  }
}

void ClosePopupsForEngine(shaar_engine* engine) {
  std::vector<PopupHost> removed;
  for (auto it = Popups().begin(); it != Popups().end();) {
    if (it->second.engine == engine) {
      removed.push_back(std::move(it->second));
      it = Popups().erase(it);
    } else {
      ++it;
    }
  }
}

}  // namespace shaar::extensions_host

extern "C" SHAAR_EXPORT shaar_error_code shaar_test_load_component_extension(
    shaar_engine* engine, shaar_profile* profile_handle, shaar_bytes path,
    shaar_bytes* extension_id, shaar_error* error) {
  if (extension_id) *extension_id = {};
  if (!engine || !profile_handle || !path.data || !path.size || !extension_id)
    return ProbeFailure(SHAAR_INVALID_ARGUMENT, "missing probe input", error);
  if (!pthread_main_np())
    return ProbeFailure(SHAAR_INVALID_ARGUMENT, "main thread required", error);
  if (!shaar::lifecycle::EngineIsReady(engine))
    return ProbeFailure(SHAAR_NOT_READY, "engine is not ready", error);
  const char* testing = std::getenv("SHAAR_ENGINE_TESTING");
  if (!testing || std::strcmp(testing, "1") != 0)
    return ProbeFailure(SHAAR_POLICY_BLOCKED, "verification mode required", error);
  std::string requested(path.data, path.size);
  if (requested.find('\0') != std::string::npos ||
      !shaar::extensions_host::ValidProbeExtensionPath(
          base::FilePath::FromUTF8Unsafe(engine->data_root),
          base::FilePath::FromUTF8Unsafe(requested)))
    return ProbeFailure(SHAAR_POLICY_BLOCKED, "foreign probe extension path", error);
  auto* services = shaar::EngineContext().profile_services;
  Profile* profile = services ? services->ResolveProfile(engine, profile_handle) : nullptr;
  if (!profile || profile->IsOffTheRecord())
    return ProbeFailure(SHAAR_WRONG_PROFILE, "regular probe profile required", error);
  auto* loader = extensions::ComponentLoader::Get(profile);
  if (!loader)
    return ProbeFailure(SHAAR_NOT_READY, "component loader unavailable", error);
  g_probe_extension_id = loader->AddOrReplace(
      base::FilePath::FromUTF8Unsafe(requested));
  if (g_probe_extension_id.empty())
    return ProbeFailure(SHAAR_CHROMIUM_ERROR, "probe component failed to load", error);
  *extension_id = {g_probe_extension_id.data(), g_probe_extension_id.size()};
  return ProbeFailure(SHAAR_OK, "", error);
}

extern "C" SHAAR_EXPORT void* shaar_extension_popup_view(shaar_engine* engine,
                                                         shaar_window* window,
                                                         shaar_bytes popup_id) {
  if (!pthread_main_np() || !OwnedWindow(engine, window) || !popup_id.data ||
      !popup_id.size)
    return nullptr;
  auto entry = Popups().find(std::string(popup_id.data, popup_id.size));
  if (entry == Popups().end() || entry->second.engine != engine ||
      entry->second.window != window || !entry->second.host ||
      !entry->second.host->host_contents())
    return nullptr;
  shaar_tab* tab = entry->second.owner_tab;
  if (tab && shaar::windows_tabs::Registry().FindTabWindow(tab) != window) {
    if (auto target =
            ActiveTabForPopup(entry->second, tab,
                              /*require_active_browser=*/false)) {
      entry->second.owner_tab = target->tab;
    } else {
      // Between WebContentsDestroyed and CleanupTab the closing tab is already
      // unbound; do not erase the popup here — leave teardown to CleanupTab /
      // ClosePopupsFor*.
      return nullptr;
    }
  }
  NSView* view =
      entry->second.host->host_contents()->GetNativeView().GetNativeNSView();
  return (__bridge void*)view;
}
