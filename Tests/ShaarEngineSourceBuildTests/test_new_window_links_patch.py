# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A new-window link opens a Shaar window, and no page runs where nobody can see it (#4113)."""

from pathlib import Path
import hashlib
import json
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = "ThirdParty/ChromiumEngine/patches/0083-shaar-managed-window-requests.patch"
LIFECYCLE = ENGINE / "layer/chrome/browser/shaar/windows_tabs/shaar_windows_tabs_lifecycle.cc"


def body_of(source: str, signature: str, end: str = "\n}") -> str:
    return source.split(signature, 1)[1].split(end, 1)[0]


class NewWindowLinksTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.patch = (ROOT / PATCH).read_text()
        cls.source = LIFECYCLE.read_text()

    def test_patch_is_listed_with_its_digest(self):
        patches = json.loads((ENGINE / "source-build.json").read_text())["patches"]
        digests = {entry["file"]: entry["sha256"] for entry in patches}
        self.assertEqual(digests[PATCH], hashlib.sha256((ROOT / PATCH).read_bytes()).hexdigest())

    def test_a_new_window_is_requested_from_the_app(self):
        navigator = self.patch.split("+++ b/chrome/browser/ui/navigator/browser_navigator.cc", 1)[1]
        request = navigator.index("+    params.engine_requested = true;")
        self.assertLess(navigator.index("params(profile, user_gesture);"), request)
        self.assertLess(request, navigator.index("+    return CreateBrowserWindow(std::move(params));"))
        new_window = navigator.split("WindowOpenDisposition::kNewWindow:", 1)[1]
        self.assertIn("+                  HasEngineRequestedWindowHandler()),", new_window)

    def test_the_new_window_follows_the_tab_with_the_link(self):
        opener = body_of(self.source, "content::WebContents* FindOpenerContents(")
        self.assertLess(opener.index("contents->GetOpener()"), opener.index("model->GetOpenerOfTabAt(index)"))

    def test_a_browser_window_without_a_shaar_window_is_closed(self):
        created = body_of(self.source, "void OnBrowserCreated(BrowserWindowInterface* created) override {", "\n  }")
        self.assertLess(created.index("IsKeptOffScreen(created->GetType())"), created.index("&CloseBrowserWithoutWindow"))
        close = body_of(self.source, "void CloseBrowserWithoutWindow(base::WeakPtr<BrowserWindowInterface> created) {")
        self.assertLess(close.index("Registry().OwnsBrowser(browser)"), close.index("CloseBrowser(browser);"))

    def test_the_log_does_not_name_the_page(self):
        close = body_of(self.source, "void CloseBrowserWithoutWindow(base::WeakPtr<BrowserWindowInterface> created) {")
        log = close.split("LOG(WARNING)", 1)[1].split(";", 1)[0]
        self.assertEqual(log.count("<<"), 1)
        self.assertNotIn("URL", close)


if __name__ == "__main__":
    unittest.main()
