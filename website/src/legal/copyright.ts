// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { repository, type SitePage } from "../content";
import { company, legalTable, relatedLinks, sourceBlob, updatedLine } from "./shared";

const components = legalTable(
  ["Component", "License", "Where it is used"],
  [
    [
      `<a href="https://www.chromium.org/">Chromium</a> 157.0.8103.51`,
      "BSD-style license and component licenses",
      `The browser engine in both editions. Full component credits are in the app at <code>chrome://credits</code> (<a href="${sourceBlob}/THIRD_PARTY_NOTICES.md">pin and notes</a>)`,
    ],
    [
      `<a href="https://github.com/ungoogled-software/ungoogled-chromium">ungoogled-chromium</a>`,
      "BSD-3-Clause",
      "Upstream source of privacy-oriented Chromium changes used to build the engine",
    ],
    [
      `<a href="https://publicsuffix.org/">Public Suffix List</a>`,
      "MPL-2.0",
      `Domain-boundary data bundled as a resource (<a href="${sourceBlob}/ThirdParty/PublicSuffix/LICENSE">license text</a>)`,
    ],
    [
      `<a href="https://sparkle-project.org/">Sparkle</a>`,
      "MIT-style license",
      "Software updates in the website download only. The Mac App Store edition does not include it",
    ],
    [
      `<a href="https://github.com/dequelabs/axe-core">axe-core</a> 4.14.0`,
      "MPL-2.0",
      `Inspector accessibility audits you start yourself (<a href="${sourceBlob}/ThirdParty/axe-core/LICENSE">license text</a>)`,
    ],
    [
      "React, Vue.js and Angular DevTools",
      "MIT",
      `Built-in extensions for local development pages (<a href="${sourceBlob}/ThirdParty/FrameworkDevTools/licenses/react-LICENSE">license texts</a>)`,
    ],
    [
      `<a href="https://easylist.to/">EasyList / EasyPrivacy</a> tracker domain rules`,
      `<a href="https://creativecommons.org/licenses/by-sa/3.0/">CC BY-SA 3.0</a>`,
      `Tracker domain list used for private-window protection. Attribution: The EasyList authors (<a href="${sourceBlob}/Resources/Privacy/tracker-domains.json">data and revision</a>)`,
    ],
    [
      `<a href="https://github.com/electron/electron">Electron</a> Mac App Store patches`,
      "MIT",
      `Adapted parts of the engine build for the Mac App Store edition (<a href="${sourceBlob}/ThirdParty/ChromiumEngine/notices/README.md">notice</a>)`,
    ],
    [
      "Cocoa display patch",
      "Apache-2.0",
      `Engine patch that restores native compositing (<a href="${sourceBlob}/ThirdParty/ChromiumEngine/notices/README.md">notice</a>)`,
    ],
  ],
);

function body(): string {
  return `${updatedLine()}
    <h2 id="copyright">Copyright</h2>
    <p>Shaar is copyright © 2026 ${company}. All rights in Shaar not granted by the licenses on this page are reserved.</p>

    <h2 id="source-license">Source code license</h2>
    <p>The Shaar source code is licensed under the Mozilla Public License 2.0 (MPL-2.0). Read the <a href="/license/#mpl">full text</a> or <a href="/licenses/MPL-2.0.txt">download it</a>. The source is at <a href="${repository}">arcusis/shaar</a>. MPL-2.0 applies to source files; it does not grant rights in the Shaar or ${company} names or logos.</p>
    <p>The <a href="/terms/">terms and EULA</a> explain how this license relates to the Mac App Store edition and to the website download.</p>

    <h2 id="third-party">Third-party components</h2>
    <p>Shaar is built on other people's work, and each project keeps its own license. These are the main components. The complete texts are on the <a href="/notice/">third-party notices</a> page and in the repository's <a href="${sourceBlob}/THIRD_PARTY_NOTICES.md">THIRD_PARTY_NOTICES.md</a>, <a href="${sourceBlob}/NOTICE">NOTICE</a> and <a href="${sourceBlob}/CREDITS.md">CREDITS.md</a>.</p>
    ${components}

    <h2 id="website">This website</h2>
    <p>The website uses Cabinet Grotesk and Switzer by Indian Type Foundry under the <a href="https://www.fontshare.com/licenses/itf-ffl">ITF Free Font License</a>, and Geist Mono by Vercel under the SIL Open Font License 1.1 (<a href="/licenses/Geist-Mono-OFL.txt">license</a>). See <a href="/license/">license and credits</a> for more.</p>

    <h2 id="trademarks">Trademarks and independence</h2>
    <p>Shaar and ${company} are names used by ${company}. Apple, Mac, macOS, the App Store and Mac App Store are trademarks of Apple Inc. Chromium, Chrome, Google, Google Meet and Chrome Web Store are trademarks of Google LLC. Microsoft and Microsoft Teams are trademarks of Microsoft Corporation. Bitwarden, Arc and other names belong to their owners. Names are used only to describe compatibility or inspiration.</p>
    <p>Shaar's design is inspired by Arc, made by The Browser Company. Shaar is independent and is not affiliated with, sponsored by or endorsed by The Browser Company, Apple, Google or Microsoft.</p>

    <h2 id="notices">Copyright concerns</h2>
    <p>If you think Shaar or this website uses your work without permission, tell us through a <a href="${repository}/issues">GitHub issue</a>, with enough detail to find the material, and we will look into it.</p>
    ${relatedLinks([
      ["/legal/", "Legal hub"],
      ["/license/", "License and credits"],
      ["/notice/", "Third-party notices"],
      [`${sourceBlob}/CREDITS.md`, "Project credits"],
    ])}`;
}

export function copyrightPage(): SitePage {
  return {
    path: "/copyright/",
    title: "Copyright and notices",
    heading: "Copyright and notices",
    description: `Copyright ${company}, the MPL-2.0 source license, Chromium and third-party notices, and trademarks.`,
    body: body(),
  };
}
