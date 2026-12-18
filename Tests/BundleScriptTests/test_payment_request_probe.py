# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import importlib.util
from pathlib import Path
import sys
import unittest


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "payment_request_probe", ROOT / "scripts/test-payment-request.py")
PROBE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = PROBE
SPEC.loader.exec_module(PROBE)

REFUSED = f"AbortError: {PROBE.BACKGROUND_TAB}"


def case(name, show, surfaces=(), trusted=True):
    return {"name": name, "page": {"trusted": trusted, "show": show}, "surfaces": list(surfaces)}


def report(shown, hidden, hidden_windows=True):
    return {"cases": [hidden, shown], "allWindowsHidden": hidden_windows}


class PaymentRequestVerdictTests(unittest.TestCase):
    def test_engine_65_refuses_the_shown_page_and_fails(self):
        # Recorded on the office mini with engine 65, 2026-12-18.
        checks, passed = PROBE.verdict(report(case("shown", REFUSED), case("hidden", REFUSED)))
        self.assertFalse(passed)
        self.assertEqual(checks, {"sheetOpened": False, "backgroundRefused": True,
                                  "allWindowsHidden": True})

    def test_sheet_window_over_a_shown_page_passes(self):
        for show in ("pending", "NotSupportedError: The payment method is not supported."):
            with self.subTest(show=show):
                _, passed = PROBE.verdict(report(
                    case("shown", show, ["NativeWidgetMacNSWindow"]), case("hidden", REFUSED)))
                self.assertTrue(passed)

    def test_no_sheet_window_fails_even_without_the_refusal(self):
        _, passed = PROBE.verdict(report(case("shown", "pending"), case("hidden", REFUSED)))
        self.assertFalse(passed)

    def test_hidden_page_must_still_be_refused(self):
        sheet = case("shown", "pending", ["NativeWidgetMacNSWindow"])
        for hidden in (case("hidden", "pending"), case("hidden", REFUSED, ["window"]),
                       case("hidden", REFUSED, trusted=False)):
            with self.subTest(hidden=hidden):
                self.assertFalse(PROBE.verdict(report(sheet, hidden))[1])

    def test_untrusted_click_and_visible_windows_fail(self):
        self.assertFalse(PROBE.verdict(report(
            case("shown", "pending", ["w"], trusted=False), case("hidden", REFUSED)))[1])
        self.assertFalse(PROBE.verdict(report(
            case("shown", "pending", ["w"]), case("hidden", REFUSED), hidden_windows=False))[1])

    def test_missing_report_fails(self):
        self.assertFalse(PROBE.verdict(None)[1])
        self.assertFalse(PROBE.verdict({"cases": []})[1])

    def test_cases_open_the_hidden_window_first(self):
        cases = PROBE.probe_cases(4242)
        self.assertEqual([item["name"] for item in cases], ["hidden", "shown"])
        self.assertEqual([item["renderSurface"] for item in cases], [False, True])
        self.assertTrue(all(item["url"] == "http://127.0.0.1:4242/checkout" for item in cases))


if __name__ == "__main__":
    unittest.main()
