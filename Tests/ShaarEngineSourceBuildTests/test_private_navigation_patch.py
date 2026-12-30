# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Links in a private window open as tabs of that window."""

from pathlib import Path
import hashlib
import json
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = "ThirdParty/ChromiumEngine/patches/0083-shaar-managed-window-requests.patch"
LIFECYCLE = ENGINE / "layer/chrome/browser/shaar/windows_tabs/shaar_windows_tabs_lifecycle.cc"


class PrivateNavigationPatchTests(unittest.TestCase):
    def test_patch_is_listed_with_its_digest(self):
        patches = json.loads((ENGINE / "source-build.json").read_text())["patches"]
        digests = {entry["file"]: entry["sha256"] for entry in patches}
        self.assertEqual(digests[PATCH], hashlib.sha256((ROOT / PATCH).read_bytes()).hexdigest())

    def test_the_layer_decides_before_chromium_picks_a_window(self):
        patch = (ROOT / PATCH).read_text().split(
            "+++ b/chrome/browser/ui/navigator/browser_navigator.cc", 1)[1].split("\ndiff --git ", 1)[0]
        added = [line[1:] for line in patch.splitlines() if line.startswith("+")]
        self.assertIn('  if (base::CommandLine::ForCurrentProcess()->HasSwitch("shaar-embedder")) {', added)
        self.assertLess(
            patch.index("shaar::windows_tabs::DispositionForNavigation("),
            patch.index(" if (!AdjustNavigateParamsForURL(params)) {"))
        navigate_hunk = patch.split("NavigateImpl(", 1)[1]
        self.assertFalse([line for line in navigate_hunk.splitlines()
                          if line.startswith("-") and not line.startswith("---")])

    def test_only_private_windows_are_affected(self):
        source = LIFECYCLE.read_text()
        body = source.split("WindowOpenDisposition DispositionForNavigation(", 1)[1].split("\n}", 1)[0]
        self.assertIn("handle->kind != SHAAR_WINDOW_PRIVATE", body)
        self.assertIn("DecidePrivateNavigation(!state->closing, url, disposition)", body)
        self.assertTrue(body.rstrip().endswith("return disposition;"))

    def test_a_regular_link_asks_the_app_when_no_private_window_is_open(self):
        source = LIFECYCLE.read_text()
        body = source.split("WindowOpenDisposition DispositionForNavigation(", 1)[1].split("\n}", 1)[0]
        request = body.index("RequestPrivateWindow(browser, url);")
        self.assertLess(body.index("disposition == WindowOpenDisposition::kOffTheRecord"), request)
        self.assertLess(body.index("!HasOpenPrivateWindow(browser->GetProfile())"), request)
        self.assertLess(request, body.index("return WindowOpenDisposition::kIgnoreAction;", request))
        ask = source.split("void RequestPrivateWindow(", 1)[1].split("\n}", 1)[0]
        self.assertIn("url.SchemeIsHTTPOrHTTPS()", ask)
        self.assertIn('RequestOpenURL(*source, url, "newPrivateWindow");', ask)


if __name__ == "__main__":
    unittest.main()
