# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the sidebar of a private window is judged. The app itself runs only in CI."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import evidence
from fake_desktop import fake_desktop
from scenarios import private_sidebar
from scenarios.private_windows import MARKER
import steps


def node(text, y=0, role="AXButton", **more):
    return {"role": role, "label": text, "frame": {"x": 10, "y": y, "width": 100, "height": 30}, **more}


def window(names, private, *parts):
    rows = [node(f"Page {name}, 127.0.0.1", 100 + 30 * place, identifier=f"sidebar-tab-select-{name}")
            for place, name in enumerate(names)]
    marker = [node("", identifier=MARKER)] if private else []
    return {"role": "AXWindow", "children": [*marker, *rows, *parts]}


class PrivateSidebarTests(unittest.TestCase):
    def judge(self, action, *windows, menu=()):
        """The results of a step, by the name of the check."""
        items = [node(text, 300, "AXMenuItem") for text in menu]
        browser = mock.Mock(pid=1)
        browser.desktop = fake_desktop()
        browser.desktop.tree.return_value = {"children": [*windows, *items]}
        with (tempfile.TemporaryDirectory() as folder, mock.patch("time.sleep"),
              mock.patch.object(steps.Case, "look"), mock.patch("builtins.print")):
            found = evidence.Evidence(Path(folder))
            action(steps.Case(browser, found, "case"))
            return {check.name: check.status for check in found.checks}

    def test_a_pinned_section_or_an_entry_in_a_private_window_is_a_failure(self):
        ordinary = window(private_sidebar.ORDINARY, False, node("Pinned"))
        good = self.judge(private_sidebar.nothing_is_pinned, ordinary, window(private_sidebar.PRIVATE, True),
                          menu=["Keep tab alive"])
        self.assertEqual({evidence.PASS}, set(good.values()), good)
        bad = self.judge(private_sidebar.nothing_is_pinned, ordinary,
                         window(private_sidebar.PRIVATE, True, node("Pinned")), menu=["Keep tab alive", "Pin tab"])
        self.assertEqual(evidence.FAIL, bad["the private window has no Pinned section and no Favorites"])
        self.assertEqual(evidence.FAIL, bad["the menu of a private tab offers no pin and no Favorite"])

    def test_the_parts_of_the_other_window_do_not_count(self):
        both = [window(private_sidebar.ORDINARY, False, node("Pinned")), window(private_sidebar.PRIVATE, True)]
        case = mock.Mock()
        case.browser.pid, case.browser.desktop.tree.return_value = 1, {"children": both}
        self.assertIsNone(private_sidebar.part(case, "Pinned"))
        self.assertIsNotNone(private_sidebar.part(case, "Pinned", private=False))
        self.assertEqual(private_sidebar.PRIVATE, list(private_sidebar.rows(case)))
        self.assertEqual(private_sidebar.ORDINARY, list(private_sidebar.rows(case, private=False)))


if __name__ == "__main__":
    unittest.main()
