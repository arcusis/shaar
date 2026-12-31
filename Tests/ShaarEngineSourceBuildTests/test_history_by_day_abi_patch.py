# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""An app can tell by the interface number whether the engine lists history by day."""

import unittest

from Tests.ShaarEngineSourceBuildTests.abi_helper import parse_abi_minor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HEADER = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h"


class HistoryByDayInterfaceTests(unittest.TestCase):
    def test_history_abi_bumps_are_folded_into_the_header(self):
        header = HEADER.read_text()
        self.assertGreaterEqual(parse_abi_minor(header), 20)
        self.assertIn("SHAAR_OP_HISTORY_DAYS = 606,", header)
        self.assertIn("SHAAR_OP_HISTORY_COUNT_DAYS = 607,", header)


if __name__ == "__main__":
    unittest.main()
