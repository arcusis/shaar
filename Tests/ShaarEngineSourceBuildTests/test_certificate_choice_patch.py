# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The choice of a certificate opens in the window of its page, and nobody but the user answers it."""

import hashlib
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = ENGINE / "patches/0213-shaar-certificate-choice-in-page-window.patch"
LAYER = ENGINE / "layer/chrome/browser/shaar/payments/shaar_payments.mm"
VIEWS = "chrome/browser/ui/views/"


def after(patch, path):
    """The lines around the changes as they are with the patch."""
    text = patch.split(f"diff --git a/{path} ", 1)[1].split("\ndiff --git ", 1)[0]
    return "\n".join(line[1:] for line in text.splitlines() if line[:1] in "+ " and not line.startswith("+++"))


def body(text, start):
    """One function that the patch adds or shows as a whole."""
    return text.split(start, 1)[1].split("\n}\n", 1)[0]


class CertificateChoiceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        patch = PATCH.read_text()
        cls.files = re.findall(r"^diff --git a/(\S+)", patch, re.M)
        cls.dialog = after(patch, VIEWS + "certificate_selector.cc")
        cls.choice = after(patch, VIEWS + "ssl_client_certificate_selector.cc")
        cls.with_page = body(cls.choice, "void SSLClientCertificateSelector::ShowWithPage() {")

    def test_the_patch_is_listed_with_its_digest(self):
        listed = {Path(entry["file"]).name: entry["sha256"]
                  for entry in json.loads((ENGINE / "source-build.json").read_text())["patches"]}
        self.assertEqual(listed[PATCH.name], hashlib.sha256(PATCH.read_bytes()).hexdigest())
        self.assertEqual(self.files, [VIEWS + name for name in (
            "certificate_selector.cc", "ssl_client_certificate_selector.cc", "ssl_client_certificate_selector.h")])

    def test_the_dialog_opens_in_the_window_of_the_page(self):
        self.assertRegex(self.dialog, r"if \(shaar::payments::HostsPage\(web_contents_\)\) \{\n"
                                      r"    shaar::payments::ShowDialog\(this, web_contents_\);\n  \} else \{\n"
                                      r"    constrained_window::ShowWebModalDialogViews\(this, web_contents_\);")

    def test_the_certificate_itself_is_shown_over_the_dialog(self):
        self.assertRegex(self.dialog, r"HostsPage\(web_contents_\)\n\s+\? GetWidget\(\)->GetNativeWindow\(\)\n"
                                      r"\s+: web_contents_->GetTopLevelNativeWindow\(\)")

    def test_a_page_in_the_background_waits_and_hides_its_question(self):
        self.assertRegex(self.with_page, r"if \(shaar::payments::IsHostWindowActive\(contents\)\) \{\n"
                                         r"    if \(!widget\) \{\n      Show\(\);\n"
                                         r"    \} else if \(!widget->IsVisible\(\)\) \{\n"
                                         r"      shaar::payments::ShowOverPage\(widget, contents\);")
        self.assertRegex(self.with_page, r"Visibility::HIDDEN\) \{\n    widget->Hide\(\);")
        self.assertRegex(self.choice, r"void OnVisibilityChanged\(content::Visibility visibility\) override \{\n"
                                      r"(?:.*\n)+?          FROM_HERE, visibility_changed_\);")

    def test_the_question_of_a_new_window_waits_until_the_window_is_there(self):
        """Its page counts as visible before the window is, so no change of the page tells when that happens."""
        check = self.with_page.split("Visibility::VISIBLE) {", 1)[1].split("} else if", 1)[0]
        self.assertRegex(check, r"window_check_\.Start\(\s+FROM_HERE, base::Milliseconds\(250\),")
        self.assertRegex(check, r"BindOnce\(&SSLClientCertificateSelector::ShowWithPage,\s+weak_factory_\.GetWeakPtr")

    def test_a_question_that_nobody_answered_ends_with_its_page(self):
        end = body(self.choice, "void EndWithPage() {")
        self.assertLess(end.index("CancelCertificateSelection();"), end.index("std::move(page_gone_).Run();"))
        self.assertIn("still pending), abort the request.\n    EndWithPage();\n  }\n", self.choice)
        self.assertIn("PrimaryPageChanged(content::Page& page) override {\n"
                      "    if (page_gone_) {\n      EndWithPage();\n", self.choice)

    def test_a_request_that_is_gone_answers_no_other_tab(self):
        """Closing the dialog alone would say "no certificate" for every tab that asks for the same site."""
        gone = body(self.choice, "void SSLClientCertificateSelector::OnCancel() {")
        self.assertLess(gone.index("auth_observer_impl_->CancelCertificateSelection();"), gone.index("CloseDialog();"))

    def test_a_dialog_that_was_never_shown_is_deleted_once(self):
        close = body(self.choice, "void SSLClientCertificateSelector::CloseDialog() {")
        self.assertLess(close.index("GetWidget()->Close();\n    return;"), close.index("InvalidateWeakPtrs();"))
        self.assertLess(close.index("InvalidateWeakPtrs();"), close.index("DeleteSoon(FROM_HERE, this);"))

    def test_a_tab_without_the_local_network_asks_nothing(self):
        show = self.choice.split("shaar::local_network::IsRefused(contents)", 1)[1]
        self.assertTrue(show.startswith(") {\n    return base::OnceClosure();\n  }\n"))
        self.assertIn("new SSLClientCertificateSelector(", show)

    def test_only_shaar_shows_it_with_the_page(self):
        self.assertRegex(self.choice, r'HasSwitch\("shaar-embedder"\)\) \{\n    selector->ShowWithPage\(\);\n'
                                      r"  \} else \{\n    selector->Show\(\);\n")

    def test_a_hidden_dialog_joins_the_window_again(self):
        source = LAYER.read_text()
        self.assertIn("ShowOverPage(widget, contents);", body(source, "views::Widget* ShowDialog("))
        over = body(source, "void ShowOverPage(")
        for step in ("PositionDialog(widget, contents);", "widget->Show();", "[host addChildWindow:sheet"):
            self.assertIn(step, over)


if __name__ == "__main__":
    unittest.main()
