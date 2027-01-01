# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Selection of signed real-window jobs."""

from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
import select_runs
import signed_selection
import signed_release


class SignedSelection(unittest.TestCase):
    def test_both_systems(self):
        rows = signed_selection.jobs("both", "first_start,notifications_60s_proof")
        self.assertEqual(len(rows), 4)
        for runner in ("macos-26", "xcode-27"):
            self.assertEqual([r["name"] for r in rows if r["runner"] == runner],
                             ["first_start", "notifications_60s_proof"])

    def test_one_system(self):
        self.assertEqual(signed_selection.jobs("xcode-27", "last_window_tabs"),
                         [{"name": "last_window_tabs", "runner": "xcode-27"}])

    def test_bad_selection(self):
        for runner, names in (("other", "notifications"), ("both", "../unknown"), ("both", "none")):
            with self.assertRaises(ValueError):
                signed_selection.jobs(runner, names)

    def test_rehearsal_only_uses_published_baseline(self):
        with patch.object(signed_release, "gh", return_value='{"tag_name":"v0.3.7","draft":false,"assets":[]}'):
            self.assertEqual(signed_release.published_baseline("owner/repo", "v0.3.7")["assets"], [])
            with self.assertRaises(SystemExit):
                signed_release.published_baseline("owner/repo", "v0.3.8")

    def test_alert_update_is_only_run_by_name(self):
        self.assertIn("alert_update", select_runs.ONLY_BY_NAME)

    def test_release_plan(self):
        names = (
            "notifications,notifications_late,notifications_refused,"
            "notifications_60s_proof,alert_update,secure_input_isolation,password_secure_input,"
            "first_start,large_upgrade,upgrade_retention,"
            "signed_update,last_window_tabs,floating_video_controls,"
            "close_window_time,close_window_question,panel_typing,panel_return,"
            "site_controls_low_screen,share_panel,floating_find_mouse,localhost_error_pill,"
            "agent_reopen_and_popup,file_viewer_pane,"
            "meeting_cookie_scope"
        )
        rows = signed_selection.jobs("both", names)
        self.assertEqual(len(rows), 48)
        for runner in ("macos-26", "xcode-27"):
            self.assertEqual([row["name"] for row in rows if row["runner"] == runner], names.split(","))

    def test_rehearsal_passes_published_mode_to_reader(self):
        tag = "published-v0.3.7"
        args = ["signed_release.py", "read", "--tag", tag, "--directory", "files"]
        env = {"SIGNED_TAG": tag, "GITHUB_ACTIONS": "true", "GITHUB_REPOSITORY": "owner/repo"}
        with patch.dict("os.environ", env), patch.object(sys, "argv", args), patch.object(signed_release, "read") as read:
            signed_release.main()
        self.assertEqual(read.call_args.args[:2], ("owner/repo", "v0.3.7"))
        self.assertTrue(read.call_args.kwargs["rehearsal"])
