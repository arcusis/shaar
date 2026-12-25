// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run the accessibility rules on a served page.

import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { accessibilityStandards } from "../src/a11y";
import { type DevToolsSession, localTarget, withBrowserPage } from "./devtools";

const defaultUrl = "http://localhost:8787/";

// Evaluated in the page through DevTools. Nothing is added to the shipped assets.
function axeRunExpression(): string {
  const standards = JSON.stringify(accessibilityStandards);
  return `axe.run(document, {runOnly: {type: 'tag', values: ${standards}}}).then(result => JSON.stringify({
  url: location.href, passes: result.passes.length,
  violations: result.violations.map(violation => ({id: violation.id, impact: violation.impact, nodes: violation.nodes.map(node => ({target: node.target, summary: node.failureSummary}))})),
  incomplete: result.incomplete.map(check => check.id)
}))`;
}

async function runAxe(page: DevToolsSession, url: string) {
  const require = createRequire(import.meta.url);
  const axe = readFileSync(require.resolve("axe-core/axe.min.js"), "utf8");
  await page.open(url);
  await page.evaluate(`${axe}\n'axe ready'`);
  return JSON.parse(await page.evaluate(axeRunExpression()));
}

const { href } = localTarget(process.argv[2] ?? defaultUrl);
const report = await withBrowserPage((page) => runAxe(page, href));
console.log(JSON.stringify(report, null, 2));
if (!report.passes) throw new Error("The accessibility check found nothing to check.");
if (report.violations.length) process.exitCode = 1;
