// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { repository } from "../content";

export const company = "Arcusis LTD";
export const legalUpdated = "December 15, 2026";
export const sourceBlob = `${repository}/blob/production`;
export const contactIssues = `${repository}/issues`;
export const contactAdvisory = `${repository}/security/advisories/new`;
export const legalEmail = "legal@arcusis.com";

export const appleStandardEula =
  "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/";

export function updatedLine(): string {
  return `<p class="source-note">Last updated ${legalUpdated}. Issued by ${company}.</p>`;
}

/** A small data table. Cells are trusted HTML written in this repository. */
export function legalTable(headers: string[], rows: string[][]): string {
  const head = headers.map((cell) => `<th scope="col">${cell}</th>`).join("");
  const body = rows
    .map((row) => `<tr>${row.map((cell) => `<td>${cell}</td>`).join("")}</tr>`)
    .join("");
  return `<table class="legal-table"><thead><tr>${head}</tr></thead><tbody>${body}</tbody></table>`;
}

export function relatedLinks(links: [href: string, label: string][]): string {
  const items = links.map(([href, label]) => `<a href="${href}">${label} ↗</a>`).join("");
  return `<div class="related-links">${items}</div>`;
}
