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

    def test_the_same_number_of_tabs_in_few_or_many_spaces(self):
        for spaces, each in ((2, 500), (20, 50)):
            session = many_tabs.with_profiles(new_session(), 2, spaces, each)
            self.assertEqual([len(session["profiles"]), len(session["spaces"]), len(many_tabs.saved_tabs(session))],
                             [2, spaces, 1000])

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

    def test_only_the_tab_that_must_sleep_uses_a_non_development_document(self):
        self.case.site.origin = "http://127.0.0.1:49168"
        session = many_tabs.sleepable_pages(self.case)(new_session())
        front, other, moved = many_tabs.saved_tabs(session)
        self.assertEqual([tab["url"] for tab in (front, other)],
                         [f"http://127.0.0.1:9/titled.html?name={name}" for name in ("front", "other")])
        file = self.case.path("moved.html").resolve()
        self.assertEqual(moved["url"], file.as_uri())
        self.assertFalse(moved["keepAlive"] or moved["isPinned"])
        html = file.read_text(encoding="utf-8")
        self.assertIn("<title>Page moved</title>", html)
        self.assertIn(self.case.site.origin + "/report", html)
        self.assertIn("hidden: document.hidden", html)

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
                                 change_times=mock.Mock(return_value=[0, pause]),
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


class WaitingTimeTests(unittest.TestCase):
    """The app is made up: it answers a key by a report of the page, or never."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)
        app = mock.Mock(desktop=fake_desktop(), pid=7)
        app.data_directories.return_value = [self.folder]
        self.case = steps.Case(app, evidence.Evidence(self.folder), "waits")
        self.case.desktop.stacks = mock.Mock(return_value="main thread")
        self.enterContext(mock.patch.object(many_tabs.speed, "processor_seconds", return_value=0))
        self.enterContext(mock.patch.multiple(many_tabs.speed, STUCK=0.1, LIMIT=0.5))

    def answer(self, seconds, hidden=False):
        def events(page, event=None, since=0):
            shown = {"received": since + seconds, "state": {"hidden": hidden}}
            return [shown] if many_tabs.time.monotonic() >= shown["received"] else []
        self.case.site.events.side_effect = events

    def wait(self):
        return many_tabs.page_after_key(self.case, "next", many_tabs.NEXT_SPACE, "space-2-tab-001")

    def test_a_quick_page_leaves_no_sample(self):
        self.answer(0.02)
        self.assertEqual(self.wait()["seconds"], 0.02)
        self.case.desktop.key.assert_called_once_with("]", "ctrl+alt")
        self.case.desktop.stacks.assert_not_called()

    def test_a_slow_page_leaves_one_sample_and_its_time(self):
        self.answer(0.3)
        self.assertEqual(self.wait()["seconds"], 0.3)
        self.case.desktop.stacks.assert_called_once_with(7)
        self.assertEqual(self.case.path("slow-next.txt").read_text(), "main thread")

    def test_a_page_that_stays_hidden_has_no_time(self):
        self.answer(0, hidden=True)
        self.assertIsNone(self.wait()["seconds"])

    def test_a_round_ends_when_a_page_never_comes(self):
        self.answer(0, hidden=True)
        with mock.patch.object(many_tabs.speed, "page_wait", return_value={"seconds": 1}):
            self.assertEqual(list(many_tabs.one_round(self.case, "read")), ["new page", "next Space"])

    def test_reading_that_takes_too_long_leaves_a_sample(self):
        def tree(pid):
            many_tabs.time.sleep(0.3)
            raise many_tabs.subprocess.TimeoutExpired("tree", 0.3)
        self.case.desktop.tree.side_effect = tree
        found = many_tabs.read_elements(self.case, "reading")
        self.assertIsNone(found["elements"])
        self.assertGreaterEqual(found["seconds"], 0.3)
        self.case.desktop.stacks.assert_called_once_with(7)

    def measure(self, answers):
        """Runs the whole case. Tells in which order things happened."""
        order = []
        (self.folder / "workspace.json").write_text("the saved session")
        self.case.browser.launch.side_effect = lambda: order.append((self.folder / "workspace.json").read_text())
        self.case.browser.quit.return_value = True
        self.case.site.wait.side_effect = lambda *_, since, **__: {"received": since + 1}

        def one_round(case, name):
            order.append(name)
            (self.folder / "workspace.json").write_text("changed")
            return answers

        def read(case, name):
            order.append(name)
            return {"seconds": 2, "elements": 60}

        with mock.patch.multiple(many_tabs, start_saved=mock.DEFAULT, quit_app=mock.DEFAULT,
                                 one_round=one_round, read_elements=read), \
                mock.patch.object(many_tabs.speed, "wait_for_calm", return_value=True), \
                mock.patch.object(self.case, "shoot"):
            many_tabs.waiting_times(2, 2, 500)(self.case)
        return order, [item.status for item in self.case.evidence.checks]

    def test_the_first_process_is_measured_before_anything_reads_its_elements(self):
        order, statuses = self.measure({"back to the first Space": {"seconds": 1}})
        self.assertEqual(order, ["the saved session", "untouched",
                                 "the saved session", "reading", "read", "reading-again"])
        self.assertEqual(statuses, ["pass", "pass"])

    def test_a_round_that_ended_early_is_not_measured(self):
        self.assertEqual(self.measure({"new page": {"seconds": None}})[1], ["fail", "fail"])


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
