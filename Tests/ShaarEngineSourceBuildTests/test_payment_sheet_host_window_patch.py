# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Patch 0186 lets web payment sheets open over pages Shaar hosts (#3938).

Chromium asked its own browser window, which Shaar keeps hidden, whether a tab may show a
payment sheet, so PaymentRequest.show() was always refused as a background tab. The patch
asks the layer about the window that shows the page and parents the sheet to it.
"""

import hashlib
import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = ENGINE / "patches/0186-shaar-payment-sheet-host-window.patch"
LAYER = ENGINE / "layer/chrome/browser/shaar"
DELEGATE = "chrome/browser/payments/chrome_payment_request_delegate.cc"
SHEET = "chrome/browser/ui/views/payments/payment_request_dialog_view.cc"
CONFIRMATION = "chrome/browser/ui/views/payments/secure_payment_confirmation_dialog_view.cc"


def section(patch_text, path):
    text = patch_text[patch_text.index(f"diff --git a/{path}"):]
    following = text.find("diff --git ", 1)
    return text if following == -1 else text[:following]


def added(patch_text, path):
    return "\n".join(
        line[1:] for line in section(patch_text, path).splitlines()
        if line.startswith("+") and not line.startswith("+++"))


def removed(patch_text, path):
    return "\n".join(
        line[1:] for line in section(patch_text, path).splitlines()
        if line.startswith("-") and not line.startswith("---"))


class PaymentSheetHostWindowPatchTests(unittest.TestCase):
    def setUp(self):
        self.patch = PATCH.read_text()

    def test_window_check_asks_the_layer_before_chromium_browser_window(self):
        delegate = added(self.patch, DELEGATE)
        self.assertIn("if (shaar::payments::HostsPage(contents))", delegate)
        self.assertIn("return shaar::payments::IsHostWindowActive(contents);", delegate)
        self.assertIn("FindBrowserWithTab(contents)", delegate)

    def test_both_payment_dialogs_open_in_the_host_window(self):
        for path in (SHEET, CONFIRMATION):
            with self.subTest(path=path):
                self.assertIn("shaar::payments::ShowDialog(this,", added(self.patch, path))
                self.assertIn("constrained_window::ShowWebModalDialogViews",
                              added(self.patch, path))

    def test_resizing_keeps_the_sheet_over_the_page(self):
        sheet = added(self.patch, SHEET)
        self.assertIn("shaar::payments::PositionDialog(GetWidget(), web_contents);", sheet)
        self.assertEqual("", removed(self.patch, SHEET).replace(
            "  views::Widget* widget = constrained_window::ShowWebModalDialogViews(\n"
            "      this, request_->web_contents());", ""))

    def test_layer_refuses_hidden_minimized_and_background_pages(self):
        source = (LAYER / "payments/shaar_payments.mm").read_text()
        rule = source.split("bool AllowsPaymentSheet(", 1)[1].split("}", 1)[0]
        self.assertIn("state.window_visible", rule)
        self.assertIn("!state.window_miniaturized", rule)
        self.assertIn("state.page_visibility == content::Visibility::VISIBLE", rule)
        self.assertIn("GetTopLevelWidgetForNativeView", source)
        self.assertIn("contents->GetNativeView()", source.split("ShowDialog(", 1)[1])

    def test_layer_tests_and_sources_are_built(self):
        build = (LAYER / "BUILD.gn").read_text()
        self.assertIn('"payments/shaar_payments.mm"', build)
        self.assertIn('"payments/shaar_payments_unittest.cc"', build)

    def test_manifest_pins_the_patch_and_layer_files(self):
        manifest = json.loads((ENGINE / "source-build.json").read_text())
        patches = {entry["file"]: entry["sha256"] for entry in manifest["patches"]}
        self.assertEqual(
            patches[str(PATCH.relative_to(ROOT))], hashlib.sha256(PATCH.read_bytes()).hexdigest())
        files = manifest["layer"]["files"]
        for name in ("shaar_payments.h", "shaar_payments.mm", "shaar_payments_unittest.cc"):
            path = LAYER / "payments" / name
            self.assertEqual(files[f"chrome/browser/shaar/payments/{name}"],
                             hashlib.sha256(path.read_bytes()).hexdigest())


if __name__ == "__main__":
    unittest.main()
