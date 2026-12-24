# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Shaar deletes no history by its age before the app has named a time."""

import unittest

from test_agent_tab_mark_patch import PATCHES, added

PATCH = (PATCHES / "0226-shaar-history-kept-for-a-chosen-time.patch").read_text()


class HistoryKeptTests(unittest.TestCase):
    def test_shaar_does_not_start_the_rule_of_90_days(self):
        self.assertIn('!base::CommandLine::ForCurrentProcess()->HasSwitch("shaar-embedder")) {', added(PATCH))
        self.assertIn("     expirer_.StartExpiringOldStuff(base::Days(kExpireDaysThreshold));", PATCH)

    def test_no_visit_is_too_old_without_a_time(self):
        self.assertIn("+  if (expirer_.expiration_threshold().is_zero())\n     return false;", PATCH)

    def test_the_expiry_starts_only_once(self):
        self.assertEqual(added(PATCH).count("expirer_.StartExpiringOldStuff(time);"), 1)
        self.assertIn("  } else {\n    expirer_.set_expiration_threshold(time);", added(PATCH))


if __name__ == "__main__":
    unittest.main()
