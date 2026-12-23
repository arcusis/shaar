# Tabs without access to the local network

The engine can mark a tab, and the mark keeps everything in that tab away from this Mac and the local network. **Shaar marks no tab today:** a tab that an agent uses reaches what the user's own tabs reach, with the same questions. A tab without the mark is not changed in any way. Patch `0205` and `local_network/shaar_local_network_rule.cc` implement it, from ABI minor 31 on (see [[Engine_ABI_Conventions]]).

## What the mark does

- **One place decides:** the check of the address that a connection really reached, in the network service (`local_network_access_checker.cc`). A public name that leads to a local address is refused as well. The refusal comes before Chromium's own rules, because one of them lets a page reach its own address.
- **This Mac's own public address counts as local.** With IPv6 a Mac usually has a public address, and a program that listens on all addresses answers there too. For a marked tab the network service compares a public address with those of the network interfaces (`own_networks.cc`, patch `0205`): the Mac's own addresses and every address in the same directly connected network are refused. The list is read on another thread, dropped at every change, and read again while it is in use. While it is not known, a marked tab is refused. A network is never taken for wider than `/48` (IPv4 `/16`), because a VPN may name a much wider one: addresses beyond that are not refused.
- **What asks there:** the main page, redirects, frames, requests, the page's own workers, WebSocket, WebTransport, and downloads.
- **Switched off for a marked tab:** connecting ahead (`preconnect`, `dns-prefetch`), and loading pages ahead (speculation rules). They know nothing of the tab. WebRTC gets no direct UDP: the mark sets that itself, because ordinary tabs start with `default_public_interface_only` (patch `0211`), where calls may use UDP and a page learns no local address. Private windows set the strict rule too.
- **Not given to a marked tab, because the browser itself would load an address that the page names:** loading ahead in a hidden page (`<link rel="prerender">`), payment requests, installing a web app, and passkeys for related sites. Such a load belongs to no tab.
- **No service or shared workers** (patch `0207`). They belong to a site and not to a tab: such a worker could answer for a refused address, or use an Allow that the user gave the site. A marked tab neither uses nor starts one. The cost: no offline use, no push messages, and a site that insists on a shared worker can fail there.
- **No file panel** (patch `0209`): nobody may be there to answer it. A file field, `showOpenFilePicker`, `showSaveFilePicker` and `showDirectoryPicker` end as if the user had cancelled, also on a click. The app asks the user in its own window and hands the files to the field with `DOM.setFileInputFiles`, which opens no panel; a folder works too. This counts at once, not from the next load, and panels work again as soon as the mark is gone. The print dialog and the questions of a page (`alert`, `confirm`) are not part of it.
- **No floating video** (patch `0210`): neither the page nor Chromium itself can start one. The page hears that picture-in-picture is not available. A video that already floats when the tab gets the mark goes on; the app ends it.
- **No menus, panels, pointer or front for the page** (patch `0212`). After any click, also one of the agent, a page could open these over the user's window, and only the user could close them. Each is refused where the browser process would open it, with the answer that Chromium already has for a hidden tab or a cancelled request, so neither page nor renderer waits. It counts at once and ends with the mark.
  - The menu of a list (`<select>`), the panels of colour and date fields, and the suggestions of a field. Letters typed in a closed list still choose, because that needs no menu.
  - Picking a colour from the whole screen (`EyeDropper`) and holding the pointer (`requestPointerLock`).
  - Passkeys, sign-in with another site (FedCM) and digital credentials.
  - Coming to the front: up to five seconds after a click a page can activate a tab that it opened, and Chromium would then show its own hidden window and activate the app.
  - The choice of a certificate for a site that asks who the user is (patch `0213`). The request ends.
  - Not changed: the menu of a right click, which a page cannot open by itself.
  - Still open: a site that the user allowed to send notifications can show one without asking.
  - Read in the source and compiled, not seen in a running engine.
- **It belongs to the tab**, not to a page or a process. Crash, reload, back, forward and a sleeping tab keep it. Tabs that a page opens get it before they load.
- **No windows:** a page in a marked tab gets a tab instead of a window. The tab comes to the front only when the page that asked is in front, and the window is not raised. This holds for `window.open` and for links. A floating page window is refused.

## The one allowed address

`shaar_tab_load_allowed_local_url` loads an address and allows exactly its host and port. The allowance ends for good when the main page goes to any other host or port, and new tabs do not get it. A request that is redirected through another address does not get it back. Frames of other sites inside the allowed page do not get it either. It is only for the load that the app starts: when the page that was there before starts a load, or the load does not start, the allowance ends.

The back/forward cache is emptied when the allowance ends. That happens while Chromium reports the end of a navigation, and is safe there: `BackForwardCacheImpl::Flush` only marks the stored pages, and a later task destroys them. A page is marked as stored before it is in that list, so none is met half stored.

## Certificates, for every tab

Any server can show any certificate, and a certificate names addresses: of its issuer, a revocation list, or an OCSP server. Chromium fetches them by itself with one plain GET. For every tab, also without the mark, such a fetch is refused when it leads to this Mac: to a loopback address or an address of its own interfaces, judged by the address that was really reached, and again after a redirect (patch `0208`). A company's certificate server in the local network stays reachable. While the Mac's own addresses are not known yet, only loopback is refused, so that no page gets a certificate error from a slow list. That is the case at the start and for some milliseconds after a change of the network. Chromium's own unit tests of this fetcher use a server on this device and cannot pass with the patch.

## What it does not cover

- The same site in a normal tab may reach a local address when the user allowed it, and can pass on what it read through its storage or its server.
- A connection may be opened before it is refused. No request is sent over it.
- A download does not start when the frame that asked for it is gone before the server answers: the tab was closed, or the page removed the frame or went on. Otherwise nobody could tell whose it is. In a normal tab it still starts.
- WebRTC over TCP stays possible, and early hints can open a connection. No request is sent.
- The network code sends some requests by itself and knows no tab there. It fetches a certificate that a server left out, from an address that another certificate names. Such a fetch never leads to this Mac (see below), but another device in the network can still get one plain GET without cookies. It delivers reports and renews sessions, which need `https`: a connection to this Mac can be opened, and without a valid certificate no request follows. The page reads no answer from any of these.
- An address that is reached through a proxy cannot be judged.
- A download that is resumed never has the mark, also while its tab is open and when Chromium resumes it by itself. It follows no redirect to another site then, and the page cannot read it.
- With IPv4 behind a router the public address belongs to the router and is on no interface of this Mac. A page can try it, and some routers answer from the inside.
- A download whose folder cannot be written to may still open Chromium's save panel. Read in the source, not seen in a running engine.
- The number of tabs that a page may open has no limit in the engine. The app has to set one.
- A page that is open when the mark is set or removed keeps its old rule until the next load. Set the mark on a blank tab.

## What is measured

`scripts/test-tabs-without-local-network.py` runs the app hidden and counts what arrives at two servers on the same Mac. The page that arrives in 17 ways from an ordinary tab sends nothing from a marked one. The script also proves the allowance, workers, file panels, downloads, popups and the removed mark. It does not prove:

- connecting ahead and prerender: Shaar has both switched off in every tab, so there is no control,
- this Mac's own address in the network, unless the script gets it with `--own-address`,
- WebRTC, and everything under "What it does not cover".

Only read in the source or covered by unit tests: all the rest of this note.
