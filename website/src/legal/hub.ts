// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import type { SitePage } from "../content";
import {
  appleStandardEula,
  company,
  legalTable,
  mailLink,
  relatedLinks,
  updatedLine,
} from "./shared";

function body(): string {
  const documents = legalTable(
    ["Document", "What it governs"],
    [
      [
        '<a href="/privacy/">Privacy Policy</a>',
        "How we handle personal data in connection with Shaar and this website, what Shaar stores on your Mac, and which network requests it makes.",
      ],
      [
        '<a href="/terms/">Software License Agreement</a>',
        "Your use of the Shaar app. Apple's Standard EULA governs the Mac App Store Edition. The Agreement governs the Website Download Edition.",
      ],
      ['<a href="/website-terms/">Website Terms of Use</a>', "Your use of this website."],
      [
        '<a href="/copyright/">Copyright, trademarks and notices</a>',
        "Copyright, the MPL-2.0 source license, the Chromium license and other third-party notices, trademarks, and how to report infringement.",
      ],
    ],
  );
  return `<p>Shaar and this website are provided by ${company}. The documents below set out your rights and ours.</p>
    ${updatedLine()}
    ${documents}
    <h2 id="editions">Which edition do I have</h2>
    <p>If you installed Shaar from the Mac App Store, you have the Mac App Store Edition, and Apple updates it. If you downloaded a disk image or ZIP archive from this website or from GitHub, you have the Website Download Edition, and it updates itself through Sparkle. Each document states where the two editions differ.</p>
    <h2 id="contact">Contact</h2>
    <p>Legal and privacy enquiries: ${mailLink()}. Security vulnerabilities: see <a href="/verification/">Security and verification</a>. License texts: <a href="/license/">license and credits</a> and <a href="/notice/">third-party notices</a>.</p>
    ${relatedLinks([
      ["/privacy/", "Privacy Policy"],
      ["/terms/", "Software License Agreement"],
      ["/website-terms/", "Website Terms of Use"],
      ["/copyright/", "Copyright, trademarks and notices"],
      [appleStandardEula, "Apple's Standard EULA"],
    ])}`;
}

export function legalHubPage(): SitePage {
  return {
    path: "/legal/",
    title: "Legal",
    heading: "Legal",
    description: `The Privacy Policy, Software License Agreement, Website Terms of Use and copyright notices for Shaar, issued by ${company}.`,
    body: body(),
  };
}
