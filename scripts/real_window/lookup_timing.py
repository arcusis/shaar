# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Measure fresh names and immediate repeats with a loopback document."""

import json
from pathlib import Path
import secrets
from urllib.parse import urlsplit

from site_server import Handler

DOCUMENT = b"""<!doctype html><title>Lookup</title><script>
addEventListener("load", () => {
  const n = performance.getEntriesByType("navigation")[0];
  parent.postMessage({dns: n.domainLookupEnd - n.domainLookupStart,
                      firstByte: n.responseStart, request: n.requestStart}, "*");
});
</script>"""

DRIVER = b"""<!doctype html><title>Compare name lookups</title><script type="module">
const names = NAMES;
const samples = [];
for (const name of names) {
  for (const phase of ["cold", "warm"]) {
    const frame = document.createElement("iframe");
    const origin = "http://" + name + ":" + location.port;
    const sample = await new Promise(resolve => {
      function finish(data) {
        removeEventListener("message", received);
        clearTimeout(timer);
        frame.remove();
        resolve(data);
      }
      function received(e) {
        if (e.source === frame.contentWindow && e.origin === origin) finish(e.data);
      }
      const timer = setTimeout(() => finish(null), 4000);
      addEventListener("message", received);
      frame.src = origin + "/document?" + phase;
      document.body.append(frame);
    });
    samples.push({phase, sample});
    if (!sample) break;
  }
}
await fetch("/report", {method:"POST",body:JSON.stringify({page:"timing",event:"done",samples})});
</script><body>Comparing name lookups</body>"""


class TimingHandler(Handler):
    def do_GET(self):
        route = urlsplit(self.path).path
        if route == "/document":
            self.close_connection = True
            self.respond(DOCUMENT, "text/html", {"Connection": "close"})
        elif route == "/compare":
            names = [f"{secrets.token_hex(8)}.127.0.0.1.sslip.io" for _ in range(12)]
            self.respond(DRIVER.replace(b"NAMES", json.dumps(names).encode()), "text/html")
        else:
            super().do_GET()


def measure(browser, choose, check_choice):
    rows = []
    browser.site.RequestHandlerClass = TimingHandler
    for mode in ("unchanged", "system", "system", "unchanged"):
        browser.start_clean()
        if not browser.quit():
            raise RuntimeError("Setup did not quit")
        path = choose(browser, mode)
        browser.site.reset()
        browser.site.RequestHandlerClass = TimingHandler
        browser.launch()
        try:
            browser.enter_address(browser.site.origin + "/compare")
            report = browser.site.wait("timing", "done", timeout=115)
            if not report:
                raise RuntimeError("Missing page measurements")
            rows.append({"mode": mode, "samples": report["samples"]})
            Path("build/timing.json").write_text(json.dumps(rows))
        finally:
            if not browser.quit():
                browser.stop()
        check_choice(path, mode)
    for mode in ("unchanged", "system"):
        pairs = sum(item["phase"] == "warm" and item["sample"] is not None
                    for row in rows if row["mode"] == mode for item in row["samples"])
        if pairs < 20:
            raise RuntimeError(f"Only {pairs} complete pairs for {mode}")
    return rows
