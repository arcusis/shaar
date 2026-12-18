// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Installs the pinned Chromium headless shell where the contracts look for it.
// Extra arguments (for example --with-deps in CI) pass through to `playwright install`.
require('./playwright-browsers.cjs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

// Playwright 1.58 never finishes extracting the browser archive on Node 26: the install hangs
// after "extracting archive". Node 22 (CI) and 24 extract it in under a second.
const LAST_WORKING_NODE_MAJOR = 24;
const major = Number(process.versions.node.split('.')[0]);
if (major > LAST_WORKING_NODE_MAJOR) {
  console.error(`Node ${process.versions.node} cannot extract the Playwright 1.58 browser archive. ` +
    'Run this with Node 22, as CI does:\n' +
    '  brew install node@22\n' +
    '  PATH="$(brew --prefix node@22)/bin:$PATH" pnpm --dir Tests/InspectorContractTests run install-browser');
  process.exit(1);
}

const cli = path.join(path.dirname(require.resolve('playwright/package.json')), 'cli.js');
const result = spawnSync(process.execPath, [cli, 'install', 'chromium', '--only-shell', ...process.argv.slice(2)],
  { stdio: 'inherit' });
process.exit(result.status ?? 1);
