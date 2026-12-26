// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { repository, type SitePage } from "../content";
import { escapeHtml } from "../html";
import {
  changeHistory,
  company,
  legalLinks,
  legalTable,
  mailLink,
  sourceBlob,
  updatedLine,
} from "./shared";

export const fontCredits = `This website uses Arcusis Sans (Copyright 2015 <a href="https://github.com/googlefonts/rubik">The Rubik Project Authors</a>) under the <a href="/licenses/ArcusisSans-OFL.txt">SIL Open Font License 1.1</a>, and Geist Mono by Vercel under the SIL Open Font License 1.1 (<a href="/licenses/Geist-Mono-OFL.txt">license</a>).`;

const components = legalTable(
  ["Component", "License", "Where it is used"],
  [
    [
      `<a href="https://www.chromium.org/">Chromium</a> 157.0.8103.51`,
      "BSD-style license and component licenses",
      `The browser engine in both editions. Full component credits are offline under <strong>Shaar → About Shaar → Acknowledgements</strong> (<a href="${sourceBlob}/THIRD_PARTY_NOTICES.md">sources and notices</a>)`,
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
      `Built-in extensions for local development pages (<a href="${sourceBlob}/THIRD_PARTY_NOTICES.md#built-in-framework-devtools">license texts</a>)`,
    ],
    ["Material Symbols Outlined", "Apache-2.0", "Icon font in Angular DevTools"],
    [
      `<a href="https://easylist.to/">EasyList / EasyPrivacy</a> tracker domain rules`,
      `<a href="https://creativecommons.org/licenses/by-sa/3.0/">CC BY-SA 3.0</a>`,
      `Tracker domain list used for private-window protection. Attribution: The EasyList authors (<a href="${sourceBlob}/Resources/Privacy/tracker-domains.json">data and revision</a>)`,
    ],
    [
      `Arcusis Sans, based on <a href="https://github.com/googlefonts/rubik">Rubik</a>`,
      "SIL Open Font License 1.1",
      `Font of the launch animation (<a href="${sourceBlob}/Resources/Fonts/OFL.txt">license text</a>)`,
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

const chromiumLicense = `Copyright 2015 The Chromium Authors

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

   * Redistributions of source code must retain the above copyright
notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above
copyright notice, this list of conditions and the following disclaimer
in the documentation and/or other materials provided with the
distribution.
   * Neither the name of Google LLC nor the names of its
contributors may be used to endorse or promote products derived from
this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.`;

function copyrightAndLicenses(): string {
  return `${updatedLine()}
    <h2 id="copyright">1. Copyright notice</h2>
    <p>Shaar and this website are Copyright © 2026 ${company}. All rights reserved, except as expressly granted under the licenses identified on this page.</p>

    <h2 id="source-license">2. Source code license</h2>
    <p>2.1 The source code of Shaar and of this website is available at <a href="${repository}">${repository.replace("https://", "")}</a> and is licensed under the Mozilla Public License, version 2.0 (“MPL-2.0”). Read the <a href="/license/#mpl">full text</a> or <a href="/licenses/MPL-2.0.txt">download it</a>. Each source file carries the notice required by Exhibit A of MPL-2.0.</p>
    <p>2.2 As MPL-2.0 provides, Covered Software is provided on an “as is” basis, without warranty of any kind. MPL-2.0 does not grant rights in the trademarks of ${company} (Section 5).</p>
    <p>2.3 The distributed app is licensed to you under the <a href="/terms/">Software License Agreement</a> or, for the Mac App Store Edition, under Apple's Standard EULA. Neither limits the rights that MPL-2.0 or any other license on this page grants you.</p>

    <h2 id="chromium">3. Chromium</h2>
    <p>Shaar's browser engine is built from <a href="https://www.chromium.org/">Chromium</a> with changes from the ungoogled-chromium project and from ${company}. Chromium is distributed under the following license. Chromium includes many third-party components under their own licenses. Their complete notices are available offline under <strong>Shaar → About Shaar → Acknowledgements</strong>.</p>
    <pre class="license-text" tabindex="0">${escapeHtml(chromiumLicense)}</pre>

    <h2 id="third-party">4. Other third-party components</h2>
    <p>The principal third-party components of Shaar are listed below. Each remains subject to its own license. For sources and license references, see the <a href="/notice/">third-party notices</a> page and in the repository's <a href="${sourceBlob}/THIRD_PARTY_NOTICES.md">THIRD_PARTY_NOTICES.md</a>, <a href="${sourceBlob}/NOTICE">NOTICE</a> and <a href="${sourceBlob}/CREDITS.md">CREDITS.md</a>. Where a license requires that the source code of a component be made available, it is available in the Shaar repository or from the component's upstream project.</p>
    ${components}
    <p>${fontCredits} See <a href="/license/">license and credits</a>.</p>`;
}

function trademarksAndNotices(): string {
  return `<h2 id="trademarks">5. Trademarks</h2>
    <p>5.1 “Shaar”, “Arcusis” and the Shaar and Arcusis logos and app icons are trademarks of ${company}. You may use the name “Shaar” to refer accurately to the browser. You may not use the trademarks of ${company} in a way that suggests sponsorship or endorsement by ${company}, or as the name or icon of another product.</p>
    <p>5.2 If you distribute a modified version of Shaar, you must give it a different name and icon. You may describe it as “based on Shaar” if you also state that it is not provided or endorsed by ${company}.</p>
    <p>5.3 Apple, Mac, macOS, App Store and Mac App Store are trademarks of Apple Inc., registered in the U.S. and other countries and regions. Chromium, Chrome, Google, Google Meet and Chrome Web Store are trademarks of Google LLC. Microsoft and Microsoft Teams are trademarks of Microsoft Corporation. Bitwarden is a trademark of Bitwarden, Inc. Arc is a trademark of The Browser Company of New York, Inc. All other trademarks are the property of their respective owners. Third-party names are used only to identify products and compatibility, and their use does not imply any affiliation or endorsement.</p>

    <h2 id="independence">6. Independence</h2>
    <p>Shaar is an independent product of ${company}. Its design was inspired by the Arc browser. Shaar is not affiliated with, sponsored by or endorsed by The Browser Company of New York, Inc., Apple Inc., Google LLC or Microsoft Corporation.</p>

    <h2 id="infringement">7. Notices of claimed infringement</h2>
    <p>${company} respects the intellectual property rights of others. If you believe that material in Shaar, on this website or in the Shaar repository infringes your copyright or trademark, send a written notice to ${mailLink()} that includes:</p>
    <ol type="a">
      <li>your name, postal address, telephone number and email address;</li>
      <li>an identification of the copyrighted work or trademark that you claim is infringed;</li>
      <li>an identification of the material that you claim is infringing, with information sufficient for us to locate it, such as a URL or a file path in the repository;</li>
      <li>a statement that you have a good-faith belief that the use of the material is not authorized by the rights holder, its agent or the law;</li>
      <li>a statement that the information in the notice is accurate and that you are the rights holder or are authorized to act on its behalf; and</li>
      <li>your physical or electronic signature.</li>
    </ol>
    <p>We will review each complete notice and may remove or disable access to the material concerned. If we do, we will make reasonable efforts to inform the person who made it available, who may respond with a counter-notice containing the corresponding information. Material hosted by GitHub is also subject to <a href="https://docs.github.com/en/site-policy/content-removal-policies/dmca-takedown-policy">GitHub's DMCA Takedown Policy</a>.</p>

    <h2 id="contact">8. Contact</h2>
    <p>Licensing questions and notices may be sent to ${company} at ${mailLink()}. The complete history of this page is <a href="${changeHistory("copyright.ts")}">publicly available</a>.</p>
    ${legalLinks("/copyright/")}`;
}

export function copyrightPage(): SitePage {
  return {
    path: "/copyright/",
    title: "Copyright, trademarks and notices",
    heading: "Copyright, trademarks and notices",
    description: `Copyright ${company}, the MPL-2.0 source license, the Chromium license and third-party notices, trademarks, and how to report infringement.`,
    body: [copyrightAndLicenses(), trademarksAndNotices()].join("\n    "),
  };
}
