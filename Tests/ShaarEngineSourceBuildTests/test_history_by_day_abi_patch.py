# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""An app can tell by the interface number whether the engine lists history by day."""

import re
import unittest

from test_agent_tab_mark_patch import PATCHES


class HistoryByDayInterfaceTests(unittest.TestCase):
    def test_the_patches_only_raise_the_minor(self):
        for name, old, new in (("0227-shaar-history-by-day-abi", 33, 34),
                               ("0228-shaar-history-count-of-days-abi", 34, 35)):
            patch = (PATCHES / f"{name}.patch").read_text()
            self.assertEqual(re.findall(r"(?m)^[-+](?![-+]).*", patch),
                             [f"-#define SHAAR_ENGINE_ABI_MINOR {old}u", f"+#define SHAAR_ENGINE_ABI_MINOR {new}u"])


if __name__ == "__main__":
    unittest.main()
