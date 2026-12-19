# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import importlib.util
from pathlib import Path
import sys
import unittest


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "download_bubble_probe", ROOT / "scripts/test-download-bubble.py")
PROBE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = PROBE
SPEC.loader.exec_module(PROBE)


def report(*failed, passed=None):
    checks = {name: name not in failed for name in PROBE.REQUIRED_CHECKS}
    return {"checks": checks, "passed": not failed if passed is None else passed}


class DownloadBubbleVerdictTests(unittest.TestCase):
    def test_engine_67_creates_chromium_windows_and_fails(self):
        # Recorded with engine 67, 2026-12-19: hidden page, then shown page.
        self.assertEqual(PROBE.verdict(report("noChromiumWindowCreated")),
                         (["noChromiumWindowCreated"], False))
        self.assertEqual(
            PROBE.verdict(report("noChromiumWindowCreated", "noChromiumWindowOrderedIn")),
            (["noChromiumWindowCreated", "noChromiumWindowOrderedIn"], False))

    def test_every_check_is_required(self):
        self.assertEqual(PROBE.verdict(report()), ([], True))
        for name in PROBE.REQUIRED_CHECKS:
            with self.subTest(check=name):
                partial = report()
                del partial["checks"][name]
                self.assertEqual(PROBE.verdict(partial), ([name], False))

    def test_a_missing_or_failed_report_fails(self):
        for empty in ({}, None):
            failed, passed = PROBE.verdict(empty)
            self.assertEqual(set(failed), PROBE.REQUIRED_CHECKS)
            self.assertFalse(passed)
        self.assertEqual(PROBE.verdict(report(passed=False)), ([], False))


if __name__ == "__main__":
    unittest.main()
