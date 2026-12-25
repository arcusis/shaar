# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How often the control app sends its notification. The apps themselves run only in CI."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import notifications


class NotificationControlTests(unittest.TestCase):
    def run_control(self, shown_after):
        """Runs the control on a Mac that draws only this banner, counted from one. Nothing is built or started."""
        case, folder = mock.Mock(), Path(self.enterContext(tempfile.TemporaryDirectory()))
        sent = []

        def run(command, **_):
            if command[0] == "open":
                sent.append(command)
                (folder / "control.log").touch()

        fakes = {"require_hosted_runner": mock.Mock(), "start_notification_center": mock.Mock(),
                 "allow_questions": lambda *_: ["Control"], "alerts": lambda _: [], "system_log": mock.Mock(),
                 "banner": lambda *_: len(sent) == shown_after, "remove": mock.Mock(),
                 "wait_until": lambda condition, *_: condition(),
                 "Path": lambda path: folder / "Control.app" if path.startswith("/Applications") else Path(path)}
        with mock.patch.multiple(notifications, **fakes), mock.patch.object(notifications.subprocess, "run", run), \
                mock.patch.object(notifications.tempfile, "mkdtemp", lambda: str(folder)), \
                mock.patch.object(notifications.shutil, "rmtree"):
            notifications.control(case)
        return sent, case

    def test_it_sends_again_only_until_a_banner_is_there(self):
        for shown_after, sent, is_tested in ((1, 1, True), (2, 2, True), (3, 3, True), (0, 3, False)):
            with self.subTest(shown_after=shown_after):
                commands, case = self.run_control(shown_after)
                self.assertEqual(len(commands), sent)
                self.assertTrue(all("-n" in command for command in commands[1:]))
                self.assertEqual(case.not_tested.called, not is_tested)
                self.assertEqual(case.save.call_args.args[1]["sent"], sent)


if __name__ == "__main__":
    unittest.main()
