# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The service for notifications starts with the first notification, not with the app."""

import unittest

from test_agent_tab_mark_patch import PATCHES, added

PATCH = PATCHES / "0221-shaar-notification-service-at-first-use.patch"


class NotificationStartTests(unittest.TestCase):
    def test_shaar_returns_before_the_early_start(self):
        patch = PATCH.read_text()
        self.assertRegex(added(patch), r'HasSwitch\("shaar-embedder"\)\) \{\n    return;\n  \}')
        self.assertLess(patch.index("+    return;"), patch.index(" // Force start the notification service"))
        self.assertNotRegex(patch, r"(?m)^-(?!-- )")


if __name__ == "__main__":
    unittest.main()
