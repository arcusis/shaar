# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import meeting_cookie_scope as scenario


class MeetingCookieScopeTests(unittest.TestCase):
    def check_rules(self, pairs, expected):
        with tempfile.TemporaryDirectory() as directory:
            profile = Path(directory)
            path = profile / "Preferences"
            cookies = {key: {"setting": 1} for key in pairs}
            settings = {"exceptions": {"cookies": cookies}}
            path.write_text(json.dumps({"profile": {"content_settings": settings}}))
            browser, evidence = Mock(), Mock()
            browser.data_directories.return_value = [profile]
            self.assertEqual(scenario.installed(browser, evidence), path)
            self.assertIs(evidence.check.call_args.args[2], expected)

    def test_only_primary_host_counts(self):
        pairs = [f"https://[*.]microsoftonline.com,https://{top}:443" for top in scenario.TOPS]
        self.check_rules(pairs + [
            "https://notmicrosoftonline.com,*",
            "https://microsoftonline.com.example.org,*",
            "https://example.org/microsoftonline.com,*",
            "https://example.org,https://microsoftonline.com",
        ], True)

    def test_extra_sign_in_origin_fails(self):
        pairs = [f"https://microsoftonline.com,https://{top}" for top in scenario.TOPS]
        self.check_rules(pairs, True)
        self.check_rules(pairs + ["https://login.microsoftonline.com:443,https://example.org"], False)
