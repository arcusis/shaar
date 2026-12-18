// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The contracts and the browser installer share one checkout-local browser directory, which CI caches.
const path = require('node:path');

process.env.PLAYWRIGHT_BROWSERS_PATH = path.resolve(__dirname, '../../build/PlaywrightBrowsers');
