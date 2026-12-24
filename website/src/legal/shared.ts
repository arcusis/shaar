// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { repository, siteOrigin } from "../content";

export const company = "Arcusis LTD";
export const legalEffective = "December 17, 2026";
// The day on which the last change of the Privacy Policy is published.
export const privacyEffective = "December 24, 2026";
export const sourceBlob = `${repository}/blob/production`;
export const contactIssues = `${repository}/issues`;
export const contactAdvisory = `${repository}/security/advisories/new`;
export const legalEmail = "legal@arcusis.com";
export const websiteHost = new URL(siteOrigin).host;

export const appleStandardEula =
  "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/";

/** Public history of one legal page's source file. */
export function changeHistory(file: string): string {
  return `${repository}/commits/production/website/src/legal/${file}`;
}

export function mailLink(): string {
  return `<a href="mailto:${legalEmail}">${legalEmail}</a>`;
}

export function updatedLine(effective = legalEffective): string {
  return `<p class="source-note">Effective ${effective}. Issued by ${company}.</p>`;
}

/** A small data table. Cells are trusted HTML written in this repository. */
export function legalTable(headers: string[], rows: string[][]): string {
  const head = headers.map((cell) => `<th scope="col">${cell}</th>`).join("");
  const body = rows
    .map((row) => `<tr>${row.map((cell) => `<td>${cell}</td>`).join("")}</tr>`)
    .join("");
  return `<div class="legal-table-scroll" tabindex="0"><table class="legal-table"><thead><tr>${head}</tr></thead><tbody>${body}</tbody></table></div>`;
}

export function relatedLinks(links: [href: string, label: string][]): string {
  const items = links.map(([href, label]) => `<a href="${href}">${label} ↗</a>`).join("");
  return `<div class="related-links">${items}</div>`;
}

/** Links shared by every legal page, minus the page itself. */
export function legalLinks(current: string): string {
  const all: [string, string][] = [
    ["/legal/", "Legal hub"],
    ["/privacy/", "Privacy Policy"],
    ["/terms/", "Software License Agreement"],
    ["/website-terms/", "Website Terms of Use"],
    ["/copyright/", "Copyright, trademarks and notices"],
  ];
  return relatedLinks(all.filter(([href]) => href !== current));
}
