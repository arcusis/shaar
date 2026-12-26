# Legal hub

The public site has a legal hub (#3871) at `/legal/` with three documents issued by Arcusis LTD: the privacy policy (`/privacy/`), terms and EULA (`/terms/`), and copyright and notices (`/copyright/`). The pages are written in `website/src/legal/` (`privacy.ts`, `terms.ts`, `copyright.ts`, `hub.ts`, shared helpers in `shared.ts`) and linked from the site footer. `/privacy/` keeps its address because the App Store listing points to it (`marketing/appstore/listing.json`), so the listing did not change. `/license/` and `/notice/` remain as the full license and notices pages.

The documents are not legal advice. A change of their text goes to the site with the manual website deploy, after a maintainer read it.

## Offline acknowledgements

**Shaar → About Shaar → Acknowledgements** opens a native list and a selectable text view.
Tab moves from search to the list and text. Arrow keys change the component.
English and Hebrew controls surround the original upstream texts.

After copying frameworks and before signing the app, `scripts/bundle-app.sh` runs
`scripts/acknowledgements.py`. It writes `Contents/Resources/Acknowledgements.json`
from the staged files and source notices. Sparkle belongs to the website download
and Electron patches to the Mac App Store engine. The engine supplies Chromium's
generated credits in `resources.pak`. The pack in each current engine contains
483 entries, including repeated names. When changing engines, review the decoded
page and its entries before updating `ThirdParty/ChromiumEngine/notices/credits.sha256`.
When adding a dependency, add its notice and a missing-notice test. To compare
a built app with its inputs, run
`.venv/bin/python scripts/acknowledgements.py build/Shaar.app/Contents developerid --check`
or use the App Store bundle path and `appstore`.

## Decisions

- **EULA:** the Mac App Store edition uses Apple's Standard Licensed Application EULA, which App Store Connect applies when no custom EULA is entered. The listing sets none. The website download has its own short terms. MPL-2.0 section 3.2(b) lets Arcusis distribute binaries under different terms as long as they do not limit the recipient's rights in the source. A custom EULA would need Apple's minimum terms (Apple's "Instructions for Minimum Terms of Developer's End-User License Agreement") and gives nothing the Standard EULA lacks for a free app.
- **Privacy:** "Data Not Collected" means data stays on the Mac. The table below says where in the source to look for each claim. Update the page and the App Store privacy label together if the app starts to collect anything.

## Where each claim comes from

These are sources in code and build scripts, not measurements of a released app.

| Claim | Source |
| --- | --- |
| Updates only in the website download, Sparkle feed on GitHub Pages | `Sources/ArcusisBrowser/AppUpdater.swift`, `Sources/BrowserCore/UpdateFeed.swift`, `Sources/BrowserCore/DistributionChannel.swift`, `Package.swift`, `scripts/release-config.sh` |
| No crash handler in the App Store package | `scripts/release-appstore.sh` (`unsupported_binaries`), [[Engine_MAS_Build]] |
| App Sandbox entitlements | `Resources/Signing/AppStore.entitlements` |
| Permission texts | `Resources/Localizations/InfoPlist.xcstrings` |
| Local data files | [[Session_Durability]], [[Favicon_Cache]], `Sources/BrowserCore/ProductIdentity.swift` |
| Account sign-in and photo request | `Sources/ArcusisBrowser/ProfileAccounts.swift`, `ProfileIdentityBadge.swift` |
| Search engines | `Sources/BrowserCore/BrowserSearchEngine.swift` |
| Bug report stays local | `Sources/ArcusisBrowser/BugReportArchive.swift` |
| Pages in the web engine of macOS: which ones, one data store per profile, clearing and deleting it | [[Protected_Video]], `Sources/ArcusisBrowser/WebKit/WebKitProfileData.swift`, `WebKitPageSetup.swift` (the warning about fraudulent websites keeps its default, on) |
| Question before a page reaches an app on the Mac or the local network | `Sources/ArcusisBrowser/SiteControlsPanel.swift` (`loopbackNetwork`, `localNetwork`) |
| Handoff | `Sources/ArcusisBrowser/BrowserHandoff.swift`, `BrowserWindow.swift` |
| Agent bridge on loopback | `Sources/ArcusisBrowser/AgentBridgeModel.swift`, `AgentBridgeView.swift` |
| Agent bridge powers (page script execution, response bodies, screenshots, same-origin navigate and reload), ten-minute grant, no private windows | `ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_agent_bridge.cc` (`AllowsPageMethod`, `kGrantLifetime`, private-session check) |
| AI programs: off by default, one switch, not in the App Store edition | `Sources/ArcusisBrowser/AgentControl.swift`, `#if !SHAAR_APPSTORE` in all of its files |
| AI programs: every program of the same macOS user, nothing from the network | `Sources/ShaarAgentProtocol/AgentSocket.swift` (`getpeereid`, folder with mode 700) |
| AI programs: what they can do, no question at a step, no private windows, how to stop them, nothing written down | [[AI_Control]], `Sources/ShaarAgentProtocol/AgentCommands.swift`, `AgentTabPlace.swift` (`openWindows`), `AgentTabUse.swift` (`stop`, `endAll`), `AgentPageRecord.swift` |
| USB, serial, HID and Bluetooth chooser for sites | `Sources/ArcusisBrowser/DeviceChooser.swift`, `BrowserRuntimeEvents.swift`, `Resources/Localizations/InfoPlist.xcstrings` |
| Component and extension updater limits | [[Extension_Updates]] |

## Maintainer decisions

- Contact for privacy and legal requests is legal@arcusis.com. Security reports use private GitHub advisories, bugs use GitHub issues.
- The documents name the company as Arcusis LTD only, without registration number or address.
- The website terms have no governing-law or jurisdiction clause. The App Store edition follows Apple's Standard EULA, which has its own.
- The site is English only.

Related: [[App_Store_Listing]], [[Export_Compliance]], [[Public_Website_Design]], [[Releasing]].
