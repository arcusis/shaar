// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Record the day each page last changed, for the sitemap.

import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { homePage } from "../src/components/home";
import type { SitePage } from "../src/content";
import { Pages } from "../src/pages";

/** The day a page last changed, and the sum of its text on that day. */
export type PageDates = Record<string, { changed: string; sum: string }>;

const datesFile = fileURLToPath(new URL("../src/page-dates.json", import.meta.url));

// The licenses and notices that the build copies from the repository do not count.
export function datedPages(): SitePage[] {
  return [homePage(), ...Pages("", "", "")];
}

export function readPageDates(): PageDates {
  return JSON.parse(readFileSync(datesFile, "utf8"));
}

function sumOf({ title, description, heading, body }: SitePage): string {
  const text = [title, description, heading, body].join("\n");
  return createHash("sha256").update(text).digest("hex").slice(0, 12);
}

/** Keeps the day of every page whose text is the same, and gives the others the day `today`. */
export function updatedDates(pages: SitePage[], dates: PageDates, today: string): PageDates {
  return Object.fromEntries(
    pages.map((page) => {
      const sum = sumOf(page);
      const known = dates[page.path];
      return [page.path, known?.sum === sum ? known : { changed: today, sum }];
    }),
  );
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const today = new Date().toISOString().slice(0, 10);
  const dates = updatedDates(datedPages(), readPageDates(), today);
  writeFileSync(datesFile, `${JSON.stringify(dates, null, 2)}\n`);
  console.log(`Updated ${datesFile}.`);
}
