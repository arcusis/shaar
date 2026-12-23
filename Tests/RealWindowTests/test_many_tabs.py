# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The saved sessions, and how the many-tabs scenarios judge what they see. The app itself runs only in CI."""

import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import evidence
from fake_desktop import fake_desktop
from scenarios import many_tabs, profile_start
import steps


def new_session():
    tab = {"id": "A", "url": "http://127.0.0.1:9/titled.html?name=tab-001", "title": "Page tab-001",
           "isPinned": False, "keepAlive": False}
    space = {"id": "home", "profileID": "me", "name": "Home", "tabs": [tab], "folders": [], "selectedTabID": "A"}
    return {"version": 4, "selectedSpaceID": "home", "profiles": [{"id": "me", "name": "Personal"}], "spaces": [space]}


class SavedSessionTests(unittest.TestCase):
    def test_the_same_tabs_are_spread_over_one_or_ten_profiles(self):
        for count in (1, 10):
            session = many_tabs.with_profiles(new_session(), count)
            tabs = many_tabs.saved_tabs(session)
            self.assertEqual([len(session["profiles"]), len(session["spaces"]), len(tabs)], [count, 30, 3000])
            self.assertEqual(len({tab["id"] for tab in tabs}), 3000)
            self.assertEqual(len({space["profileID"] for space in session["spaces"]}), count)
            self.assertEqual(many_tabs.selected_space(session)["selectedTabID"], tabs[0]["id"])
            self.assertTrue(tabs[0]["url"].endswith(f"name={profile_start.FRONT}"))

    def test_pinned_tabs_stand_first_and_the_first_other_tab_is_in_front(self):
        space = many_tabs.selected_space(many_tabs.with_pages("front", "other", pinned=("pin",))(new_session()))
        self.assertEqual([(tab["title"], tab["isPinned"]) for tab in space["tabs"]],
                         [("Page pin", True), ("Page front", False), ("Page other", False)])
        self.assertEqual(space["selectedTabID"], space["tabs"][1]["id"])

    def test_only_the_busy_pages_are_kept_alive(self):
        front, *busy = many_tabs.saved_tabs(many_tabs.with_busy_pages(new_session()))
        self.assertFalse(front["keepAlive"])
        self.assertTrue(all(tab["keepAlive"] and "/busy.html?name=busy-" in tab["url"] for tab in busy))
        self.assertEqual(len(busy), 20)


class ManyTabsTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)
        self.enterContext(mock.patch("time.sleep"))
        app = mock.Mock(desktop=fake_desktop(), pid=7)
        app.data_directories.return_value = [self.folder]
        self.case = steps.Case(app, evidence.Evidence(self.folder), "many tabs")

    def statuses(self):
        return [item.status for item in self.case.evidence.checks]

    def save(self, *sessions):
        (self.folder / "workspace.json").write_text(json.dumps({"windows": [{"session": item} for item in sessions]}))

    def rows(self, *labels):
        rows = [{"identifier": f"sidebar-tab-select-{number}", "label": label, "frame": {"y": number}}
                for number, label in enumerate(labels)]
        self.case.desktop.tree.return_value = {"children": [{"children": rows}]}

    def test_a_closed_group_leaves_exactly_the_right_tabs(self):
        for labels, right in ((["Page pinned, Pinned", "Page kept"], True), (["Page pinned, Pinned"], False),
                              (["Page pinned, Pinned", "Page kept", "Page other"], False)):
            self.rows(*labels)
            self.assertEqual(many_tabs.has_only(self.case, "Page pinned", "Page kept"), right)

    def test_the_pinned_tab_is_read_in_the_window_that_has_the_other_tab(self):
        def session(name, pin):
            made = many_tabs.with_pages(name, pinned=("pin",))(new_session())
            many_tabs.saved_tabs(made)[0].update(title=f"Page {pin}", url=f"http://site/titled.html?name={pin}")
            return made

        self.save(session("front", "one"), session("target", "two"))
        saved = many_tabs.saved_pin(self.case, "target")
        self.assertTrue(many_tabs.is_page("Page two, Pinned", saved, "two"))
        self.assertFalse(many_tabs.is_page("Page one, Pinned", saved, "two"))
        self.assertFalse(many_tabs.is_page("Page two, Pinned", {**saved, "url": "http://site/?name=one"}, "two"))
        self.assertEqual(many_tabs.saved_pin(self.case, "nobody"), {})

    def test_the_file_tells_how_old_it_is(self):
        session = many_tabs.with_busy_pages(new_session())
        self.assertEqual(many_tabs.newest_saved([session]), 0)
        many_tabs.saved_tabs(session)[3]["title"] = "Page busy-03 at 5000"
        many_tabs.saved_tabs(session)[4]["title"] = "Page busy-04 at 7500"
        self.assertEqual(many_tabs.newest_saved([session]), 7.5)

    def kill(self, saved_at, pause):
        """Kills the app at second 100, with a file whose newest page loaded at `saved_at`."""
        session = many_tabs.with_busy_pages(new_session())
        many_tabs.saved_tabs(session)[1]["title"] = f"Page busy-01 at {saved_at * 1000}"
        self.save(session)
        self.case.evidence.checks.clear()
        with mock.patch.multiple(many_tabs, start_saved=mock.DEFAULT, kill=mock.DEFAULT,
                                 loaded_pages=mock.Mock(return_value=set(many_tabs.BUSY)),
                                 load_times=mock.Mock(return_value=[0, pause]),
                                 comes_on_screen=mock.Mock(return_value=True)), \
                mock.patch("time.time", return_value=100):
            many_tabs.kill_while_loading(self.case)
        return self.statuses()

    def test_a_kill_may_lose_only_the_last_seconds(self):
        self.assertEqual(self.kill(saved_at=98, pause=0.1), ["pass", "pass", "pass"])
        self.assertEqual(self.kill(saved_at=90, pause=0.1), ["pass", "fail", "pass"])

    def test_a_pause_in_the_loading_proves_nothing(self):
        self.assertEqual(self.kill(saved_at=98, pause=0.4), ["pass", "not tested", "pass"])

    def test_only_loads_count_as_opened_pages(self):
        self.case.site.changed = threading.Condition()
        self.case.site.reports = [{"page": "early", "event": "load", "received": 1},
                                  {"page": "front", "event": "load", "received": 5},
                                  {"page": "other", "event": "state", "received": 6}]
        self.assertEqual(many_tabs.loaded_pages(self.case, since=2), {"front"})


class ProfileStartTests(unittest.TestCase):
    def test_only_processes_inside_the_app_count(self):
        listing = "\n".join(("  10 /Applications/Shaar.app/Contents/MacOS/Shaar",
                             "  11 /Applications/Shaar.app/Contents/Frameworks/Helper --type=renderer --id=1",
                             "  12 /Applications/Shaar.app/Contents/Frameworks/Helper --type=gpu-process",
                             "  13 /Applications/Other.app/Contents/MacOS/Other --type=renderer",
                             "  14 grep /Applications/Shaar.app/"))
        self.assertEqual(profile_start.app_processes(listing, "/Applications/Shaar.app"),
                         {10: "app", 11: "renderer", 12: "gpu-process"})

    @unittest.skipUnless(sys.platform == "darwin", "asks macOS")
    def test_macos_tells_the_memory_of_a_process(self):
        before = profile_start.footprint(os.getpid())
        held = bytearray(os.urandom(2**20) * 64)
        self.assertGreater(profile_start.footprint(os.getpid()) - before, len(held) // 2)
        self.assertIsNone(profile_start.footprint(2**30))

    def test_the_middle_start_is_reported(self):
        starts = [{"window": time, "memory after 10 s": {"total": total}}
                  for time, total in ((3, 900), (1, 700), (2, 800))]
        self.assertEqual(profile_start.medians(starts), {"window": 2, "memory after 10 s": 800})


if __name__ == "__main__":
    unittest.main()
