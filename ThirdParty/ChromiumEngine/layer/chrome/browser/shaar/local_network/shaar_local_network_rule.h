// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_LOCAL_NETWORK_SHAAR_LOCAL_NETWORK_RULE_H_
#define CHROME_BROWSER_SHAAR_LOCAL_NETWORK_SHAAR_LOCAL_NETWORK_RULE_H_

#include <optional>

#include "services/network/public/mojom/client_security_state.mojom-forward.h"
#include "ui/base/window_open_disposition.h"

class GURL;
struct NavigateParams;

namespace blink {
struct RendererPreferences;
}

namespace content {
class WebContents;
}

namespace url {
class Origin;
}

// A tab can carry a mark that keeps its pages away from this Mac and the local
// network. The mark belongs to the tab, so it outlives pages and renderers. A
// tab without the mark is not touched by anything in this file.
//
// What the mark does not stop, because no tab is known there:
// - WebRTC over TCP and early hints can open a connection, without a request.
// - A download that is resumed is loaded without the mark, also while its tab is
//   open. It follows no redirect to another site.
// - The network code sends some requests by itself: it fetches a certificate
//   that a server left out, which never leads to this Mac but can lead to
//   another device in the network, delivers reports, and renews sessions.
// The page reads no answer from any of these.
namespace shaar::local_network {

bool IsRefused(content::WebContents* contents);

// Sets or removes the mark. False when the tab does not end up as asked. The
// mark ends open questions for the camera, the microphone or the screen, and
// what the pages already record. A call that is open keeps its connection.
bool SetRefused(content::WebContents* contents, bool refused);

// Allows the host and port of `url` for the main page of a marked tab, until
// that page goes anywhere else. It is for a load that starts right after this.
// False without the mark, or without a host.
bool AllowHostOf(content::WebContents* contents, const GURL& url);

// Takes the allowance back when that load does not start.
void EndAllowance(content::WebContents* contents);

// Marks a tab that a page in `opener` opens. The allowance is not passed on.
void Inherit(content::WebContents* opener, content::WebContents* opened);

// Moves the mark with its allowance to the contents that replace a sleeping tab.
void CarryOver(content::WebContents* from, content::WebContents* to);

// What the network service must know, or null without the mark. `requester` is
// the page or frame that asks, and is empty for the main page's own address.
network::mojom::LocalNetworkRefusalPtr RefusalFor(
    content::WebContents* contents,
    const std::optional<url::Origin>& requester);

// Keeps WebRTC of a marked tab from sending UDP directly.
void ApplyToRendererPreferences(content::WebContents* contents,
                                blink::RendererPreferences* preferences);

// Pages of a marked tab get no window of their own, but a tab, and one in the
// background stays there. Empty when the page may not open at all.
std::optional<WindowOpenDisposition> DispositionWithoutWindow(
    WindowOpenDisposition wanted, bool opener_is_shown);

// Applies the rule above to a navigation from a marked tab. False refuses it.
bool KeepInItsWindow(NavigateParams* params);

}  // namespace shaar::local_network

#endif  // CHROME_BROWSER_SHAAR_LOCAL_NETWORK_SHAAR_LOCAL_NETWORK_RULE_H_
