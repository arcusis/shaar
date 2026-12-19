// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import { HomePage } from "../src/components/home";
import { DocumentPage } from "../src/components/layout";
import { notFoundPage, Pages } from "../src/pages";
import { unexpectedScripts } from "./served-html";

test("built pages contain only the site's own scripts", () => {
  const pages = [...Pages("License", "Notice", "Third-party notices"), notFoundPage];
  for (const html of [HomePage(), ...pages.map(DocumentPage)])
    assert.deepEqual(unexpectedScripts(html), []);
});

test("scripts that Cloudflare adds to a page are reported", () => {
  const beacon = "https://static.cloudflareinsights.com/beacon.min.js/v1";
  const detection = "/cdn-cgi/challenge-platform/scripts/jsd/main.js";
  const injected = `<script type="module" src="${beacon}" data-cf-beacon='{"token":"0"}'></script>
<script>(function(){var u='${detection}';})();</script><script src="${detection}"></script></body>`;
  assert.deepEqual(unexpectedScripts(HomePage().replace("</body>", injected)), [
    beacon,
    `inline: (function(){var u='${detection}';})();`,
    detection,
  ]);
});
