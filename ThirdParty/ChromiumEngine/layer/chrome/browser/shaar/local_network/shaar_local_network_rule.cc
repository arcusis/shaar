// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/local_network/shaar_local_network_rule.h"

#include <string>
#include <utility>

#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/renderer_preferences_util.h"
#include "chrome/browser/shaar/media/shaar_media_permission.h"
#include "chrome/browser/shaar/permissions/shaar_asking_page.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/navigator/browser_navigator_params.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "content/public/browser/back_forward_cache.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/web_contents_user_data.h"
#include "net/base/host_port_pair.h"
#include "services/network/public/mojom/client_security_state.mojom.h"
#include "third_party/blink/public/common/renderer_preferences/renderer_preferences.h"
#include "third_party/blink/public/mojom/peerconnection/webrtc_ip_handling_policy.mojom.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace shaar::local_network {
namespace {

std::string HostAndPort(const GURL& url) {
  return url.has_host() ? net::HostPortPair::FromURL(url).ToString()
                        : std::string();
}

std::string HostAndPort(const url::Origin& origin) {
  return HostAndPort(origin.GetTupleOrPrecursorTupleIfOpaque().GetURL());
}

class TabRule final : public content::WebContentsObserver,
                      public content::WebContentsUserData<TabRule> {
 public:
  ~TabRule() override = default;

  const std::string& allowed() const { return allowed_; }
  void Allow(std::string host_and_port) { allowed_ = std::move(host_and_port); }

  void EndAllowance() {
    allowed_.clear();
    // A page that could still use the allowance must not come back. The cache
    // only marks its pages here and destroys them in a later task.
    web_contents()->GetController().GetBackForwardCache().Flush();
  }

  // content::WebContentsObserver:
  void DidStartNavigation(content::NavigationHandle* handle) override {
    if (allowed_.empty() || !handle->IsInPrimaryMainFrame() ||
        handle->IsSameDocument() ||
        HostAndPort(web_contents()->GetLastCommittedURL()) == allowed_) {
      return;
    }
    // The allowance is for the load that the app starts. The page that is still
    // there must not use it, neither with a new address nor with an old one.
    if (handle->IsRendererInitiated() || handle->IsHistory())
      EndAllowance();
  }

  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (allowed_.empty() || !handle->IsInPrimaryMainFrame() ||
        HostAndPort(web_contents()->GetLastCommittedURL()) == allowed_) {
      return;
    }
    // Another address that did not become the page changes nothing, for example
    // one that is replaced by the allowed address before it answers.
    if (!handle->HasCommitted() && HostAndPort(handle->GetURL()) != allowed_)
      return;
    EndAllowance();
  }

 private:
  friend WebContentsUserData;
  explicit TabRule(content::WebContents* contents)
      : content::WebContentsObserver(contents),
        content::WebContentsUserData<TabRule>(*contents) {}

  // Host and port that the main page may reach, or empty.
  std::string allowed_;

  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(TabRule);

TabRule* RuleOf(content::WebContents* contents) {
  // A page inside a page, such as a guest view, follows the tab.
  return contents
             ? TabRule::FromWebContents(contents->GetOutermostWebContents())
             : nullptr;
}

void UpdateRendererPreferences(content::WebContents* contents) {
  blink::RendererPreferences* preferences = contents->GetMutableRendererPrefs();
  renderer_preferences_util::UpdateFromSystemSettings(
      preferences, Profile::FromBrowserContext(contents->GetBrowserContext()));
  ApplyToRendererPreferences(contents, preferences);
  contents->SyncRendererPrefs();
}

}  // namespace

bool IsRefused(content::WebContents* contents) {
  return RuleOf(contents) != nullptr;
}

bool SetRefused(content::WebContents* contents, bool refused) {
  if (!contents || contents->IsBeingDestroyed())
    return false;
  if (IsRefused(contents) == refused)
    return true;
  if (refused)
    TabRule::CreateForWebContents(contents);
  else
    contents->RemoveUserData(TabRule::UserDataKey());
  // Pages from before the change must not come back under the old rule.
  contents->GetController().GetBackForwardCache().Flush();
  UpdateRendererPreferences(contents);
  if (refused) {
    permissions::AskingPage::EndAllOf(contents);
    media::StopCapturing(contents);
  }
  return IsRefused(contents) == refused;
}

bool AllowHostOf(content::WebContents* contents, const GURL& url) {
  TabRule* rule = RuleOf(contents);
  const std::string host_and_port = HostAndPort(url);
  if (!rule || !url.SchemeIsHTTPOrHTTPS() || host_and_port.empty())
    return false;
  // An older attempt that ends later must not take the new allowance with it.
  contents->Stop();
  rule->Allow(host_and_port);
  return true;
}

void EndAllowance(content::WebContents* contents) {
  if (TabRule* rule = RuleOf(contents))
    rule->EndAllowance();
}

void Inherit(content::WebContents* opener, content::WebContents* opened) {
  if (IsRefused(opener))
    SetRefused(opened, true);
}

void CarryOver(content::WebContents* from, content::WebContents* to) {
  const TabRule* rule = RuleOf(from);
  if (rule && SetRefused(to, true))
    RuleOf(to)->Allow(rule->allowed());
}

network::mojom::LocalNetworkRefusalPtr RefusalFor(
    content::WebContents* contents,
    const std::optional<url::Origin>& requester) {
  const TabRule* rule = RuleOf(contents);
  if (!rule)
    return nullptr;
  auto refusal = network::mojom::LocalNetworkRefusal::New();
  if (!requester || HostAndPort(*requester) == rule->allowed())
    refusal->allowed_host_and_port = rule->allowed();
  return refusal;
}

void ApplyToRendererPreferences(content::WebContents* contents,
                                blink::RendererPreferences* preferences) {
  if (!IsRefused(contents))
    return;
  preferences->webrtc_ip_handling_policy =
      blink::mojom::WebRtcIpHandlingPolicy::kDisableNonProxiedUdp;
  preferences->webrtc_ip_handling_urls.clear();
}

std::optional<WindowOpenDisposition> DispositionWithoutWindow(
    WindowOpenDisposition wanted, bool opener_is_shown) {
  switch (wanted) {
    case WindowOpenDisposition::NEW_POPUP:
    case WindowOpenDisposition::NEW_WINDOW:
    case WindowOpenDisposition::SINGLETON_TAB:
    case WindowOpenDisposition::NEW_FOREGROUND_TAB:
      return opener_is_shown ? WindowOpenDisposition::NEW_FOREGROUND_TAB
                             : WindowOpenDisposition::NEW_BACKGROUND_TAB;
    case WindowOpenDisposition::NEW_PICTURE_IN_PICTURE:
      return std::nullopt;
    default:
      return wanted;
  }
}

bool KeepInItsWindow(NavigateParams* params) {
  BrowserWindowInterface* const window = params->browser;
  const bool opener_is_shown =
      window && window->GetTabStripModel()->GetActiveWebContents() ==
                    params->source_contents;
  const std::optional<WindowOpenDisposition> disposition =
      DispositionWithoutWindow(params->disposition, opener_is_shown);
  if (!disposition)
    return false;
  const bool opens_tab =
      *disposition == WindowOpenDisposition::NEW_FOREGROUND_TAB ||
      *disposition == WindowOpenDisposition::NEW_BACKGROUND_TAB;
  // Only an ordinary window holds more than one tab. From any other, Chromium
  // would look for a window of the user.
  if (opens_tab &&
      (!window ||
       window->GetType() != BrowserWindowInterface::Type::TYPE_NORMAL)) {
    return false;
  }
  if (*disposition == params->disposition)
    return true;
  params->disposition = *disposition;
  params->window_action = NavigateParams::WindowAction::kNoAction;
  return true;
}

}  // namespace shaar::local_network
