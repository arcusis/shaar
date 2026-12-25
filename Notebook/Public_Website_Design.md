# Public website design

The public site in `website/` presents Shaar's early public beta and the page inventory from issue #337: home, download, changelog, building, privacy, license, notices and security/verification, plus the handbook added for 0.3.0 (#3767). Product claims follow the repository README and release notes; release requirements follow `scripts/release-config.sh`. Related: [[Product_Identity]], [[Build_And_Run]], [[Releasing]].

## Legal pages

`/legal/`, `/privacy/`, `/terms/` and `/copyright/` (#3871) live in `website/src/legal/`; the footer has a Legal group. See [[Legal_Hub]].

## Composition

An original vector landscape opens the home page: layered green hills, a winding gateway path and a rising/setting sun. Large typography sits in clear sky. Subsequent sections alternate real repository screenshots with concise feature explanations: Spaces/profiles, Command-T and extensions. A compact sticky navigation, continuous rules and generous asymmetric spacing join the sections. A closing download invitation leads to installation details. Supporting pages use the same navigation and an uncluttered reading column.

## Handbook

`/handbook/` (`website/src/handbook.ts`, #3767) is a task-oriented guide with a table of contents, real WebP screenshots under `website/screens`, and a keyboard shortcut table. Its sections cover Spaces and profiles, keyboard shortcuts and the command launcher, extensions and passkeys, Mini windows for CLI and OAuth links, media, meetings, fullscreen and Picture in Picture, privacy, site controls and developer tools, and AI agents. The navigation and footer link to it. It describes only behavior in the released browser; update it with the release, not ahead of it.

## Search and the page for people who come from Arc

`/arc-alternative/` (`website/src/arc.ts`) says what carries over from Arc, what does not, and who should choose another browser. It names Arc because people search for that name, and says that Shaar has no tie with its maker. The steps for the import are those of 0.3.6 and were tried in window tests with invented data, never with a real Arc sidebar ([[Browser_Import_Fidelity]]). Lines that hold for one version are in `versionLimits`. A test compares `checkedFor` with the release and fails when only one of them changes, so both change in the commit that brings the website to a new release. The last chapter of the handbook has the same facts for Arc, Chrome, Edge and Firefox.

Titles say what a page is in words that people search for. The large line on the home page is not a title and stays. Structured data repeats only what a page shows, so there are no ratings. Arcusis has the identifier `https://arcusis.com/#organization` there, so that all its websites describe one company, while the app and this site keep identifiers of their own under `https://shaar.arcusis.com/`. There is no `llms.txt` and no markup for questions: [Google's guide](https://developers.google.com/search/docs/fundamentals/ai-optimization-guide) says that AI answers use the same pages and signals as search.

`website/src/page-dates.json` holds the last change of each page, because a build date in the sitemap would claim changes that did not happen.

## Release snapshot and limits

`website/src/content.ts` holds the `version` constant and, beside it, the size and SHA-256 sum of the DMG and the ZIP. The download page, both links, the release page link and the changelog derive from them (#3788). A release changes the version, the two sizes and sums (GitHub shows them for each file of the release) and the highlights, and only after the matching GitHub release is public. The Sparkle feed URL does not change.

The same file defines the two public limitations: `streamingNotice` (this build does not include Google Widevine, so some protected audio and video may not play) and `passkeyNotice` (the Bitwarden extension can open its own passkey prompt, but iCloud Keychain passkeys are not supported). The download page, the changelog and the handbook reuse them, and site tests cover the published links and this guidance. After a deploy, verify the public pages, release links and the desktop and mobile layouts. See [[Shaar_0.3_Releases]].

## Page headers and Cloudflare

Cloudflare can add scripts to the HTML it proxies: the Web Analytics beacon and JavaScript detections. The content policy blocks both, but each page then logs errors and contradicts the site's "no analytics scripts" statement (#3976). `_headers` therefore sends `Cache-Control: no-transform` with every page, which Cloudflare documents as an opt-out for both. It also stops edge compression, so pages are sent uncompressed (the home page is 42 KB instead of 9 KB) while `/assets/*` keeps the default header and stays compressed. `pnpm check:served` requests pages as a browser does and fails on any script the build did not add. Plain requests do not receive the beacon.

## Narrow screens

Tables on the legal pages keep words whole on phones and tablets and scroll sideways inside their own area, with an edge shadow while columns are hidden. Screens up to 30rem wide get `art/shaar-small.webp` through a `<picture>` element (#3978). `srcset` with `sizes` would not help phones with a 3x screen, because the landscape is wider than the screen and they would still choose the desktop file.

## Mac App Store status

`appStore` in `website/src/content.ts` holds the store status shown on the home hero, the download page and the handbook. Apple's App Store badge may only link to an app that is live (before release Apple only offers a pre-order badge), so while Shaar is in App Review the site shows a plain text pill, "Coming soon to the Mac App Store", with no Apple logo. After approval, replace it with Apple's official "Download on the Mac App Store" badge linking to the app page; a site test guards against an early badge or store link. See [[App_Store_Listing]].

## Visual system

The site follows the Arcusis 2027 brand. Arcusis Sans, upright and italic, sets headings and text, and Geist Mono sets code. Both Arcusis Sans files are in `website/fonts/` with their license. `website/scripts/fonts.ts` checks their SHA-256 sums, so a missing or changed font fails the build. Update the sums together with the files.

- The palette is the first block of variables in `website/src/styles.css`. Dark surfaces are Forest `#184742` with Paper text. Links are Olive with an underline, and Paper on Forest. Links over the landscape keep the color of the text, because Olive falls below 4.5:1 there at dusk. Lines are Mist. Arcusis Green appears only in the logo.
- English headings have weight 570. Text has weight 400 and a line height of 1.6. Text and its background have a contrast of at least 4.5:1.
- The header shows the symbol of Shaar from `Branding/shaar-logo.svg`, because each product keeps its own symbol and name. The footer of every page shows the Arcusis logo, unchanged and in Arcusis Green, inside a link to https://arcusis.com/ that says "The company behind Shaar". The headers have no such link.
- Pictures show arcusis.com and its site icon only in the 2027 design. The site controls and the HTTPS warning were cut from older captures, because the window around them showed the former design. No picture shows icons of extensions in the toolbar until there is a new capture. `scripts/screen-assets.test.ts` knows the sums of the former pictures and fails when one comes back.
- The sky and the landscape have their own colors in `website/src/sky.ts` and `website/src/scene.ts`. The sample window shows the colors of the app. Neither uses the palette.

## Motion and accessibility

The sun makes one slow rise-and-set cycle, then rests; hills enter with restrained transform/opacity motion. A visible replay/pause control governs the landscape. Hover/focus transitions stay brief. `prefers-reduced-motion: reduce` disables landscape and entrance animations and smooth scrolling. Content remains visible without JavaScript. Semantic landmarks, skip link, visible keyboard focus, sufficient contrast, image descriptions and 44px control targets apply throughout. Mobile stacks feature stories, keeps navigation reachable and never relies on hover.

## Reference boundaries

Browser research: [Ardia](https://ardia.dev/) supplied only the hills/sun concept; [Yet Another Browser](https://yetanotherbrowser.com/) supplied screenshot-led feature storytelling; [Phi](https://phibrowser.com/) supplied restrained motion and typographic polish; [Aside](https://aside.com/) supplied compact navigation and continuous scrolling composition. No reference code or assets are reused. Zerm's local site supplied only page inventory, not its product claims or license.

## Hosting boundary

TypeScript generates static HTML and a small client bundle. Cloudflare Workers serves `dist/` through the assets binding, with real 404s and clean directory URLs. See [static assets](https://developers.cloudflare.com/workers/static-assets/), [HTML handling](https://developers.cloudflare.com/workers/static-assets/routing/advanced/html-handling/) and [Wrangler configuration](https://developers.cloudflare.com/workers/wrangler/configuration/). PR checks require no cloud credentials. Deployment runs only on `production` pushes with a separately provisioned token/account variable; domain configuration remains an explicit operator step. The existing Sparkle feed remains `https://arcusis.github.io/shaar/appcast.xml`; this site never publishes or proxies it.

CI: `website-checks.yml` runs `check:served`, `check:a11y` and `check:anchors` against the local Wrangler server on every PR and deploy. After a deploy that actually ran, `website-deploy.yml` runs `check:served` against `https://shaar.arcusis.com` through `SITE_CHECK_ORIGIN`, so a bad live site fails the workflow (#3853). `check:a11y` runs Chrome in its own process group and waits for the whole group to exit before deleting the temp profile; a cleanup failure only warns, so a clean axe result keeps exit code 0 (Linux runners failed with ENOTEMPTY when Chrome helpers were still writing). The browser gets 30 seconds to start (`scripts/browser.ts`). With 10 seconds, 5 of 162 checks from 15 to 23 December 2026 failed on hosted runners. Of the others 68 had their report within 4 seconds and 89 only after 6 to 14, so the limit cut off the slowest starts. Why some runners are slow is not known yet; each check now prints how long the start took. A browser that ends before it is ready, also by a signal, is started once more with a new profile. One that hangs is not. Both errors show the browser's own output.
