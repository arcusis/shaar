// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import type { SitePage } from "../content";
import { appleStandardEula, company, legalTable, relatedLinks, updatedLine } from "./shared";

function body(): string {
  const documents = legalTable(
    ["Document", "What it covers"],
    [
      [
        '<a href="/privacy/">Privacy policy</a>',
        "What Shaar stores on your Mac, which network requests it makes and what differs between the website download and the Mac App Store edition. Shaar does not collect personal data.",
      ],
      [
        '<a href="/terms/">Terms and EULA</a>',
        `Apple's Standard EULA for the Mac App Store edition, and the terms for the website download.`,
      ],
      [
        '<a href="/copyright/">Copyright and notices</a>',
        `Copyright ${company}, the MPL-2.0 source license, Chromium and other third-party notices, and trademarks.`,
      ],
    ],
  );
  return `<p>Shaar is made by ${company}. These documents are written for Shaar and cover both ways to get it: the website download, and the Mac App Store edition.</p>
    ${updatedLine()}
    ${documents}
    <h2 id="editions">Which edition do I have</h2>
    <p>If you installed Shaar from the Mac App Store, you have the Mac App Store edition, and the App Store updates it. If you downloaded a disk image or ZIP from this website or GitHub, you have the website download, and it updates itself through Sparkle. Each document says where the two editions differ.</p>
    <h2 id="more">More</h2>
    <p>Security reporting and release checks are on <a href="/verification/">Security and verification</a>. The full license text is on <a href="/license/">license and credits</a>, and the unabridged notices are on <a href="/notice/">third-party notices</a>.</p>
    ${relatedLinks([
      ["/privacy/", "Privacy policy"],
      ["/terms/", "Terms and EULA"],
      ["/copyright/", "Copyright and notices"],
      [appleStandardEula, "Apple's Standard EULA"],
    ])}`;
}

export function legalHubPage(): SitePage {
  return {
    path: "/legal/",
    title: "Legal",
    heading: "Legal",
    description: `Privacy policy, terms and EULA, and copyright notices for Shaar, issued by ${company}.`,
    body: body(),
  };
}
