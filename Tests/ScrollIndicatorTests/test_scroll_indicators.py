# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "scripts"))
SPEC = importlib.util.spec_from_file_location(
    "check_scroll_indicators", REPO / "scripts" / "check-scroll-indicators.py"
)
check_scroll_indicators = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = check_scroll_indicators
SPEC.loader.exec_module(check_scroll_indicators)


class ScrollIndicatorCheckTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="scroll-indicator-tests-")
        self.root = Path(self.temp.name)

    def tearDown(self):
        self.temp.cleanup()

    def test_repository_sources_have_no_scroll_indicators_hidden(self):
        self.assertEqual(check_scroll_indicators.scroll_indicator_errors(REPO), [])

    def test_rejects_scroll_indicators_hidden_and_allows_never(self):
        bad = self.root / "Sources" / "Bad.swift"
        bad.parent.mkdir(parents=True, exist_ok=True)
        bad.write_text("ScrollView { EmptyView() }\n  .scrollIndicators(.hidden)\n", encoding="utf-8")
        good = self.root / "Sources" / "Good.swift"
        good.write_text("ScrollView { EmptyView() }\n  .scrollIndicators(.never)\n", encoding="utf-8")

        errors = check_scroll_indicators.scroll_indicator_errors(self.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("Sources/Bad.swift:2:", errors[0])
        self.assertIn(".scrollIndicators(.never)", errors[0])
