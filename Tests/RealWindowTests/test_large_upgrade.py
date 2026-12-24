# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the update with much data is made, read and judged. The app itself runs only in CI."""

import copy
import json
from pathlib import Path
import socket
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from browser import BrowserError
from desktop import DesktopError
import evidence
from fake_desktop import fake_desktop
import saved_data
from scenarios import certificate_choice, large_upgrade
from scenarios.update import KEYCHAIN_SERVICES
import site_server
import speed
from steps import Case


ORIGIN = "http://127.0.0.1:5000"
MADE = [saved_data.new_id(), saved_data.new_id()]
ENGINE = saved_data.ENGINE_KIND
PROCESSES = large_upgrade.processes  # Every test below replaces it.


SEARCH = "https://search.example/?q=html%3Fname%3Dswitch"  # What 0.3.4 opens for the end of an address.


def add_tab(workspace, url):
    """A tab that opens in the first Space of the large window, which then shows it."""
    space = workspace["windows"][0]["session"]["spaces"][0]
    space["tabs"].append({"id": saved_data.new_id(), "url": url, "title": "Search", "isPinned": False})
    space["selectedTabID"] = space["tabs"][-1]["id"]


def workspace_of(session):
    return saved_data.large_workspace(session, [saved_data.new_tab(ORIGIN, name)
                                                for name in large_upgrade.SECOND_WINDOW])


class LargeSessionTests(unittest.TestCase):
    def setUp(self):
        self.session = saved_data.large_session(ORIGIN, MADE)

    def test_it_is_as_large_as_promised(self):
        self.assertEqual(len(self.session["profiles"]), 6)
        self.assertEqual([item["id"] for item in self.session["profiles"][:2]], MADE)
        self.assertEqual(len(self.session["spaces"]), 20)
        self.assertEqual(sum(len(space["tabs"]) for space in self.session["spaces"]), 1000)
        found = saved_data.counts(workspace_of(self.session))
        self.assertEqual({kind for kind, least in saved_data.LEAST.items() if found[kind] < least}, set())

    def test_no_id_is_used_twice(self):
        session = self.session
        tabs = [tab for space in session["spaces"] for tab in space["tabs"]]
        parts = [*session["profiles"], *session["spaces"], *session["favorites"], *tabs,
                 *(folder for space in session["spaces"] for folder in space["folders"]),
                 *(item["tab"] for item in (*session["closedTabs"], *session["favoritePages"]))]
        self.assertEqual(len({item["id"] for item in parts}), len(parts))

    def test_the_second_window_shares_the_pinned_tabs_and_has_pages_of_its_own(self):
        """The rules by which 0.3.4 accepts a workspace.json. It would start with an empty window otherwise."""
        workspace = workspace_of(self.session)
        first, second = (window["session"] for window in workspace["windows"])
        shared = [tab["id"] for space in workspace["catalog"]["spaces"] for tab in space["tabs"]]
        self.assertEqual(len(shared), saved_data.SPACES * saved_data.PINNED)
        for window in workspace["windows"]:
            pinned = [tab["id"] for space in window["session"]["spaces"] for tab in space["tabs"] if tab["isPinned"]]
            self.assertEqual([pin["tabID"] for pin in window["pins"]], pinned)
            self.assertEqual([pin["pinID"] for pin in window["pins"]], shared)
        ids = [{tab["id"] for space in session["spaces"] for tab in space["tabs"]}
               | {page["tab"]["id"] for page in session["favoritePages"]} for session in (first, second)]
        self.assertFalse(ids[0] & ids[1])
        self.assertEqual([tab["title"] for tab in second["spaces"][0]["tabs"] if not tab["isPinned"]],
                         [f"Page {name}" for name in large_upgrade.SECOND_WINDOW])
        self.assertFalse([space for space in workspace["catalog"]["spaces"] if "selectedTabID" in space
                          or space["splits"] or any(folder["isCollapsed"] for folder in space["folders"])])
        self.assertEqual(workspace["focusedWindowID"], workspace["windows"][0]["id"])

    def test_the_tab_that_comes_back_is_the_last_one_closed_in_the_selected_space(self):
        workspace, first = workspace_of(self.session), self.session["selectedSpaceID"]
        self.assertEqual(saved_data.last_closed(workspace), "closed-01-1")
        self.session["closedTabs"].append({"tab": saved_data.new_tab(ORIGIN, "mini"), "spaceID": first})
        self.assertEqual(saved_data.last_closed(workspace), "mini")
        self.session["selectedSpaceID"] = self.session["spaces"][1]["id"]
        self.assertEqual(saved_data.last_closed(workspace), "closed-02-1")
        self.session["closedTabs"].clear()
        self.assertEqual(saved_data.last_closed(workspace), "")

    def test_every_space_has_its_own_page_on_screen_and_a_split_has_two(self):
        workspace = workspace_of(self.session)
        workspace["focusedWindowID"] = workspace["windows"][1]["id"]
        workspace["windows"][0]["session"]["spaces"][4].pop("selectedTabID")
        pages = saved_data.selected_pages(workspace)
        self.assertEqual([pages[f"Space 0{number}"] for number in (1, 2, 3, 5)],
                         [["s01-t06"], ["s02-t05"], ["s03-t05", "s03-t06"], []])

    def test_a_space_that_shows_another_page_than_the_session_has_is_strange(self):
        workspace = workspace_of(self.session)
        self.assertEqual(saved_data.strange_pages(workspace, ORIGIN), {})
        spaces = workspace["windows"][0]["session"]["spaces"]
        add_tab(workspace, SEARCH)
        spaces[1]["tabs"][4]["url"] = f"{ORIGIN}/acount.html?name=switch"
        spaces[2]["tabs"][5]["url"] = SEARCH  # The other half of the split.
        spaces[3].pop("selectedTabID")
        self.assertEqual(saved_data.strange_pages(workspace, ORIGIN), {
            "Space 01": [SEARCH], "Space 02": [f"{ORIGIN}/acount.html?name=switch"],
            "Space 03": [f"{ORIGIN}/titled.html?name=s03-t05", SEARCH], "Space 04": []})

    def test_a_split_is_also_read_as_0_3_4_saves_it(self):
        """The file is a part of what 0.3.4 made of the large session. It saves another form than it was given."""
        saved = saved_data.read_json(Path(__file__).with_name("space_saved_by_0_3_4.json"))
        workspace = workspace_of(self.session)
        workspace["windows"][0]["session"]["spaces"][saved_data.SPLIT_SPACE - 1] = saved
        self.assertNotIn("tabIDs", saved["splits"][0])
        self.assertEqual(saved_data.selected_pages(workspace)["Space 03"], ["s03-t05", "s03-t06"])

    def test_all_panes_of_a_split_in_a_split_are_found(self):
        inner = {"axis": "rows", "children": [{"pane": "b"}, {"pane": "c"}], "weights": [0.5, 0.5]}
        split = {"root": {"axis": "columns", "children": [{"pane": "a"}, inner], "weights": [0.5, 0.5]}}
        self.assertEqual(saved_data.split_tabs(split), ["a", "b", "c"])

    def test_tabs_and_folders_that_belong_together_are_both_pinned_or_both_loose(self):
        for space in self.session["spaces"]:
            folders = {folder["id"]: folder for folder in space["folders"]}
            children = [(tab, tab["folderID"]) for tab in space["tabs"] if "folderID" in tab]
            children += [(folder, folder["parentID"]) for folder in space["folders"] if "parentID" in folder]
            self.assertEqual({parent for _, parent in children}, set(folders))
            self.assertTrue(all(child["isPinned"] == folders[parent]["isPinned"] for child, parent in children))

    def test_the_selected_tabs_are_loose_and_in_no_folder(self):
        """A pinned one can be on another place, and one in a closed folder has no row."""
        for space in self.session["spaces"]:
            selected = next(tab for tab in space["tabs"] if tab["id"] == space["selectedTabID"])
            self.assertFalse(selected["isPinned"] or "folderID" in selected)

    def test_the_space_with_the_split_starts_with_it(self):
        space = self.session["spaces"][saved_data.SPLIT_SPACE - 1]
        self.assertIn(space["selectedTabID"], space["splits"][0]["tabIDs"])
        names = [next(tab["title"] for tab in space["tabs"] if tab["id"] == wanted)
                 for wanted in space["splits"][0]["tabIDs"]]
        self.assertEqual(names, ["Page s03-t05", "Page s03-t06"])


class LossTests(unittest.TestCase):
    def setUp(self):
        self.workspace = workspace_of(saved_data.large_session(ORIGIN, MADE))

    def lost_after(self, change):
        after = copy.deepcopy(self.workspace)
        change(after, after["windows"][0]["session"])
        return saved_data.lost(saved_data.workspace_items(self.workspace), saved_data.workspace_items(after))

    def test_nothing_is_lost_without_a_change_or_when_something_is_added(self):
        self.assertEqual(self.lost_after(lambda workspace, session: None), {})

        def add(workspace, session):
            session["closedTabs"].append({"tab": saved_data.new_tab(ORIGIN, "more"), "index": 0})
            for space in session["spaces"]:
                space["newField"] = 1
                space["tabs"][7]["newField"] = "of a newer build"

        self.assertEqual(self.lost_after(add), {})

    def test_every_kind_of_loss_is_seen(self):
        changes = {
            "a tab": lambda workspace, session: session["spaces"][4]["tabs"].pop(30),
            "the address": lambda workspace, session: session["spaces"][4]["tabs"][30].update(url="about:blank"),
            "the order": lambda workspace, session: session["spaces"][4]["tabs"].reverse(),
            "a pin": lambda workspace, session: session["spaces"][4]["tabs"][0].update(isPinned=False),
            "the binding of a pin": lambda workspace, session: workspace["windows"][0]["pins"].pop(),
            "a folder": lambda workspace, session: session["spaces"][4]["folders"].pop(),
            "the folder of a tab": lambda workspace, session: session["spaces"][4]["tabs"][10].pop("folderID"),
            "a closed folder": lambda workspace, session: session["spaces"][4]["folders"][2].update(isCollapsed=False),
            "the split": lambda workspace, session: session["spaces"][2]["splits"].clear(),
            "its place": lambda workspace, session: session["spaces"][2]["splits"][0].update(ratio=0.5),
            "a closed tab": lambda workspace, session: session["closedTabs"].pop(),
            "a page of a Favorite": lambda workspace, session: session["favoritePages"].pop(),
            "a Favorite": lambda workspace, session: workspace["catalog"]["favorites"].pop(),
            "a Space": lambda workspace, session: workspace["catalog"]["spaces"].pop(),
            "the name of a profile": lambda workspace, session: workspace["catalog"]["profiles"][3].update(name="x"),
            "a window": lambda workspace, session: workspace["windows"].pop(),
            "the selected tab": lambda workspace, session: session["spaces"][5].pop("selectedTabID"),
            "the selected Space": lambda workspace, session: session.update(
                selectedSpaceID=session["spaces"][1]["id"]),
        }
        for name, change in changes.items():
            with self.subTest(name):
                self.assertTrue(self.lost_after(change))

    def test_the_choices_of_profiles_may_change_their_order_only(self):
        session = saved_data.large_session(ORIGIN, MADE)
        before = saved_data.changed_preferences(session, Path("/a"), "a" * 32)
        first, engine, *others = before["profileSearchEngines"]
        turned = {**before, "version": 3, "profileSearchEngines": [*others, first, engine]}
        changed = {**before, "profileSearchEngines": [first, "google", *others]}
        items = saved_data.preference_items
        self.assertEqual(saved_data.lost(items(before), items(turned)), {})
        self.assertEqual(list(saved_data.lost(items(before), items(changed))), ["profileSearchEngines"])

    def test_a_long_list_is_shortened_but_counted(self):
        short = saved_data.shortened({str(number): number for number in range(100)})
        self.assertEqual((short["number"], len(short["first"])), (100, 12))
        self.assertEqual(saved_data.shortened({}), {})


class EngineDataTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)
        self.place = self.folder / "Profile 1"
        (self.place / "Extensions" / ("a" * 32) / "1.0").mkdir(parents=True)
        self.write(self.place / "History", "CREATE TABLE urls (url)", "INSERT INTO urls VALUES ('http://a/one')")
        self.write(self.place / "Cookies", "CREATE TABLE cookies (host_key, name, path, is_persistent)",
                   "INSERT INTO cookies VALUES ('a', 'user', '/', 1), ('a', 'session', '/', 0)")
        page = {"type": "url", "name": "One", "url": "http://a/one"}
        (self.place / "Bookmarks").write_text(json.dumps({"roots": {"other": {"type": "folder", "children": [page]}}}))
        self.preferences(1)

    @staticmethod
    def write(file, *statements):
        connection = sqlite3.connect(file)
        for statement in statements:
            connection.execute(statement)
        connection.commit()
        connection.close()

    def preferences(self, microphone):
        exceptions = {"media_stream_mic": {"http://a,*": {"setting": microphone}}, "site_engagement": {"x": {}}}
        (self.place / "Preferences").write_text(json.dumps(
            {"https_only_mode_enabled": False, "profile": {"content_settings": {"exceptions": exceptions}}}))

    def test_everything_of_a_profile_is_read(self):
        self.assertEqual(saved_data.engine_items(self.folder), {
            "Profile 1, history http://a/one": True, "Profile 1, cookie a user /": True,
            "Profile 1, bookmark One http://a/one": True, f"Profile 1, extension {'a' * 32}": True,
            "Profile 1, permission media_stream_mic http://a,*": 1,
            "Profile 1, setting https_only_mode_enabled": False})

    def test_each_loss_is_seen(self):
        before = saved_data.engine_items(self.folder)
        self.preferences(2)
        self.write(self.place / "Cookies", "DELETE FROM cookies")
        (self.place / "History").unlink()
        (self.place / "Bookmarks").unlink()
        (self.place / "Extensions" / ("a" * 32) / "1.0").rmdir()
        (self.place / "Extensions" / ("a" * 32)).rmdir()
        lost = saved_data.lost(before, saved_data.engine_items(self.folder))
        self.assertEqual({name.split()[2] for name in lost},
                         {"history", "cookie", "bookmark", "extension", "permission"})

    def test_what_the_engine_has_put_back_is_read_from_both_of_its_files(self):
        self.assertEqual(saved_data.engine_resets(self.folder), {})
        place = next(self.folder.rglob("Preferences")).parent
        (place / "Secure Preferences").write_text(json.dumps({"prefs": {"tracked_preferences_reset": ["b", "a"]}}))
        self.assertEqual(list(saved_data.engine_resets(self.folder).values()), [["a", "b"]])

    def test_rows_that_wait_in_a_second_file_count_too(self):
        connection = sqlite3.connect(self.place / "History")
        self.addCleanup(connection.close)
        connection.execute("PRAGMA journal_mode=WAL")
        connection.execute("INSERT INTO urls VALUES ('http://a/two')")
        connection.commit()
        self.assertEqual(saved_data.rows(self.place / "History", "SELECT url FROM urls"),
                         ["http://a/one", "http://a/two"])


LOADED = {"event": "load"}


class ScenarioTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name).resolve()
        self.browser = mock.Mock(desktop=fake_desktop(), app=self.folder / "Shaar.app", pid=7, patience=0,
                                 lost_addresses=None, info={"CFBundleExecutable": "Shaar"})
        self.browser.data_directories.return_value = [self.folder / "data"]
        self.case = large_upgrade.UpdateCase(self.browser, evidence.Evidence(self.folder / "evidence"), "case")
        self.update = large_upgrade.Update(self.browser, self.folder, crossed=False)
        for name in ("look", "shoot"):
            self.enterContext(mock.patch.object(self.case, name))
        self.replace(processes=lambda browser: [])

    def statuses(self):
        return [check.status for check in self.case.evidence.checks]

    def replace(self, **functions):
        for name, function in functions.items():
            self.enterContext(mock.patch.object(large_upgrade, name, function))

    def test_the_question_check_compares_with_the_old_build(self):
        self.update.questions = 1
        for questions, crossed, status in ((["a"], False, evidence.PASS), (["a", "b"], False, evidence.FAIL),
                                           ([], True, evidence.NOT_TESTED)):
            self.case.questions, self.update.crossed = questions, crossed
            large_upgrade.check_questions(self.case, self.update)
            self.assertEqual(self.statuses()[-1], status)

    def test_a_lost_sign_in_is_excused_only_when_macos_took_the_key_from_another_app(self):
        self.update.shown = {"signed in": ["alice", "bob"]}
        for users, questions, crossed, status in (
                (["alice", "bob"], [], False, evidence.PASS), (["alice", "alice"], [], False, evidence.FAIL),
                ([None, None], ["a"], False, evidence.FAIL), ([None, None], [], True, evidence.FAIL),
                ([None, None], ["a"], True, evidence.NOT_TESTED), (["alice", "bob"], ["a"], True, evidence.PASS)):
            self.case.questions, self.update.crossed = questions, crossed
            large_upgrade.check_signed_in(self.case, self.update, users)
            self.assertEqual(self.statuses()[-1], status, (users, questions, crossed))

    def test_lost_cookies_are_excused_for_the_same_reason_only(self):
        self.update.before = {ENGINE: {"P, cookie a": True, "P, history b": True}}
        for left, questions, crossed, status in (
                ({"P, history b": True}, [], False, evidence.FAIL), ({"P, history b": True}, [], True, evidence.FAIL),
                ({"P, history b": True}, ["a"], True, evidence.PASS), ({"P, cookie a": True}, ["a"], True,
                                                                       evidence.FAIL)):
            self.case.questions, self.update.crossed = questions, crossed
            large_upgrade.check_nothing_lost(self.case, self.update, {ENGINE: left})
            self.assertEqual(self.statuses()[-2:], [status, evidence.PASS])

    def test_only_what_the_engine_puts_back_after_the_update_fails(self):
        for resets, status in (({"P": ["old"]}, evidence.PASS), ({"P": ["new", "old"]}, evidence.FAIL),
                               ({"Q": ["old"]}, evidence.FAIL)):
            self.update.resets = {"P": ["old"]}
            with mock.patch.object(saved_data, "engine_resets", return_value=resets):
                large_upgrade.check_nothing_lost(self.case, self.update, {})
            self.assertEqual(self.statuses()[-1], status, resets)

    def test_while_a_person_browses_only_some_kinds_have_to_stay(self):
        self.update.before = {"windows, Spaces and tabs": {"a": 1}, "settings": {"b": 1}}
        large_upgrade.check_nothing_lost(self.case, self.update, {"settings": {"b": 1}}, *large_upgrade.IN_USE)
        self.assertEqual(self.statuses(), [evidence.PASS, evidence.PASS])

    def test_a_question_is_counted_and_closed_before_the_window_comes(self):
        self.browser.window.side_effect = [None, None, {"id": 1}, {"id": 1}, {"id": 1}]
        asked = iter([["May it?"], [], [], []])
        dismiss = mock.Mock()
        self.replace(keychain_prompts=lambda case: next(asked, []), dismiss_security_agent=dismiss, QUIET=0.5,
                     subprocess=mock.Mock())
        large_upgrade.start(self.case, self.update, large_upgrade.NEW)
        self.assertEqual(self.case.questions, ["May it?"])
        dismiss.assert_called_once_with(self.case)
        self.assertEqual(self.update.starts[0]["build"], large_upgrade.NEW)

    def test_a_start_without_a_window_stops_the_case(self):
        self.browser.window.return_value = None
        self.replace(keychain_prompts=lambda case: [], START_LIMIT=0.4, subprocess=mock.Mock())
        with self.assertRaises(BrowserError):
            large_upgrade.start(self.case, self.update, large_upgrade.NEW)

    def test_no_case_starts_beside_an_app_that_still_runs(self):
        opened = mock.Mock()
        self.replace(processes=lambda browser: ["7 Shaar"], subprocess=opened)
        with self.assertRaisesRegex(BrowserError, "still runs"):
            large_upgrade.start(self.case, self.update, large_upgrade.NEW)
        opened.run.assert_not_called()
        left = iter([["7 Shaar"], []])
        stop = mock.Mock()
        self.replace(processes=lambda browser: next(left), stop=stop)
        self.case.begin()
        stop.assert_called_once_with(self.browser)
        self.assertEqual(list(left), [])

    def test_an_app_that_ends_counts_until_its_process_is_gone(self):
        program = self.browser.app / "Contents/MacOS/Shaar"
        listing = f"  71 {program}\n  72 {program} Helper\n  73 /bin/zsh\n"
        with mock.patch.object(large_upgrade.subprocess, "run", return_value=mock.Mock(stdout=listing)):
            self.assertEqual(PROCESSES(self.browser), [f"71 {program}"])

    def test_only_the_old_build_gets_more_time(self):
        self.replace(stop=mock.Mock())
        for control, build, patience in ((False, large_upgrade.OLD, large_upgrade.PATIENCE),
                                         (False, large_upgrade.NEW, 0),
                                         (True, large_upgrade.NEW, large_upgrade.PATIENCE)):
            self.update.control = control
            self.update.install(build)
            self.assertEqual(self.browser.patience, patience)
            self.assertEqual(self.case.patient(8), 8 + patience)

    def test_the_build_under_test_is_known_by_its_program_and_not_by_its_number(self):
        apps = [self.folder / name for name in ("Old.app", "New.app")]
        for app, text in zip(apps, ("one", "two")):
            (app / "Contents/MacOS").mkdir(parents=True)
            (app / "Contents/MacOS/Shaar").write_text(text)
        self.assertFalse(large_upgrade.same_program(self.browser.info, *apps))
        (apps[1] / "Contents/MacOS/Shaar").write_text("one")
        self.assertTrue(large_upgrade.same_program(self.browser.info, *apps))
        self.assertEqual(len(large_upgrade.CASES) - len(large_upgrade.cases_for(True)), 2)
        self.assertEqual(large_upgrade.cases_for(False), large_upgrade.CASES)

    def forbid_elements(self):
        for name in ("tree", "parts", "find"):
            getattr(self.browser.desktop, name).side_effect = AssertionError("The app was asked about its elements")
        for name in ("element", "elements", "control", "click_control", "open", "enter_address", "keyboard_path"):
            getattr(self.browser, name).side_effect = AssertionError("The app was asked about its elements")

    def test_what_the_large_session_shows_is_found_out_without_a_look_at_the_elements(self):
        """With a page that answers as the test server does, and an app that must not be asked."""
        self.forbid_elements()
        self.enterContext(mock.patch.object(large_upgrade.time, "sleep"))
        self.browser.ordinary_windows.side_effect = [[{"title": "Settings"}], []]
        self.browser.large_windows.return_value = [{}, {}]
        self.browser.desktop.windows.return_value = []
        dark = {"received": 1, "data": {"background": "rgb(24, 26, 27)", "scheme": "dark", "user": "alice"},
                "state": {"outerWidth": 780, "hidden": False}}
        self.browser.site.configure_mock(origin=ORIGIN, **{"wait.return_value": dark, "events.return_value": [dark]})
        self.replace(mini_windows=lambda case: [], keychain_prompts=lambda case: [])
        self.enterContext(mock.patch.object(large_upgrade.speed, "wait_for_calm"))
        workspace = workspace_of(saved_data.large_session(ORIGIN, MADE))
        self.assertEqual(large_upgrade.windows_shown(self.case),
                         {"windows": 2, "Mini windows": 0, "width of the second one": 780})
        self.assertEqual(large_upgrade.missing_spaces(self.case, workspace), [])
        large_upgrade.take_pictures(self.case)
        self.assertTrue(large_upgrade.extension_works(self.case))
        self.assertEqual(large_upgrade.who_is_signed_in(self.case), ["alice", "alice"])
        large_upgrade.UpdateCase(self.browser, self.case.evidence, "look").look("picture")

    def test_a_page_that_turns_dark_late_counts_and_one_that_stays_white_does_not(self):
        white, dark = ({"data": {"background": colour, "scheme": scheme}}
                       for colour, scheme in (("rgb(255, 255, 255)", None), ("rgb(24, 26, 27)", "dark")))
        for looks, works in (([[white], [white, dark]], True), ([[white]] * 9, False)):
            seen = iter(looks)
            self.browser.site.events.side_effect = lambda *_, **__: next(seen, looks[-1])
            self.replace(load=lambda *_: 0)
            with mock.patch.object(large_upgrade, "wait_until", lambda condition, *_: condition() or condition()):
                self.assertEqual(large_upgrade.extension_works(self.case), works)

    def save_workspace(self, workspace):
        (self.folder / "data").mkdir(exist_ok=True)
        (self.folder / "data/workspace.json").write_text(json.dumps(workspace))

    def tries_to_load(self, *answers, opens=None):
        """How often the address was typed, and how often the app was at rest before that.

        A page that does not load can leave a tab with the address `opens`.
        """
        workspace, answers = workspace_of(saved_data.large_session(ORIGIN, MADE)), iter(answers)
        self.save_workspace(workspace)

        def wait(*_, **__):
            answer = next(answers)
            if opens and not answer:
                add_tab(workspace, opens)
                self.save_workspace(workspace)
            return answer

        self.browser.site.wait.side_effect = wait
        with mock.patch.object(large_upgrade.speed, "type_address") as self.typed, \
                mock.patch.object(large_upgrade.speed, "wait_for_calm") as rested:
            try:
                large_upgrade.load(self.case, "/titled.html?name=a", "a")
            except BrowserError as error:
                return self.typed.call_count, rested.call_count, str(error)
        return self.typed.call_count, rested.call_count, ""

    def test_a_page_of_the_build_under_test_that_does_not_load_stops_the_case(self):
        self.assertEqual(self.tries_to_load(None, LOADED, opens=SEARCH), (1, 0, "a did not load"))
        self.browser.close_tab.assert_not_called()

    def test_a_page_of_0_3_4_gets_one_more_try_that_is_written_down(self):
        note = {"typed": "/titled.html?name=a", "not loaded": "a", "opened and closed": None}
        for answers, result, notes in (([LOADED], (1, 0, ""), []), ([None, LOADED], (2, 1, ""), [note]),
                                       ([None, None, LOADED], (2, 1, "a did not load"), [note])):
            self.browser.lost_addresses = []
            self.assertEqual(self.tries_to_load(*answers), result)
            self.assertEqual(self.browser.lost_addresses, notes)
        self.browser.close_tab.assert_not_called()  # Return opened no tab, so it would be one of the session.

    def test_the_second_try_closes_the_tab_that_the_first_one_opened(self):
        self.browser.lost_addresses = []
        self.browser.close_tab.side_effect = lambda: self.assertEqual(self.typed.call_count, 1)
        self.assertEqual(self.tries_to_load(None, LOADED, opens=SEARCH), (2, 2, ""))
        self.browser.close_tab.assert_called_once_with()
        self.assertEqual(self.browser.lost_addresses[0]["opened and closed"], SEARCH)

    def shows_data(self, *opened):
        """0.3.4 saves the large session, with these pages opened in its first Space."""
        workspace = workspace_of(saved_data.large_session(ORIGIN, MADE))
        for url in opened:
            add_tab(workspace, url)
        self.save_workspace(workspace)
        self.browser.site.origin = ORIGIN
        windows = {"windows": 2, "Mini windows": 0, "width of the second one": 780}
        self.replace(start=mock.Mock(), windows_shown=lambda case: windows, missing_spaces=lambda *_: [],
                     take_pictures=mock.Mock(), who_is_signed_in=lambda case: ["alice", "bob"],
                     open_mini_window=mock.Mock(), finish=mock.Mock(), check_kinds=mock.Mock())
        with mock.patch.multiple(large_upgrade.Update, install=mock.Mock(), keep_copy=mock.DEFAULT,
                                 read=lambda update: {"settings": large_upgrade.SETTINGS}) as patched:
            large_upgrade.show_data(self.case, self.update)
        return patched["keep_copy"].call_count, bool(self.update.before)

    def test_data_with_a_page_that_is_not_of_the_session_is_not_compared(self):
        self.assertEqual(self.shows_data(SEARCH), (0, False))
        self.assertNotIn(evidence.FAIL, self.statuses())
        last = self.case.evidence.checks[-1]
        self.assertEqual((last.name, last.status), (large_upgrade.FIT_TO_COMPARE, evidence.NOT_TESTED))
        self.assertIn(SEARCH, last.detail)

    def test_the_data_of_0_3_4_is_compared_when_every_space_shows_a_page_of_the_session(self):
        self.assertEqual(self.shows_data(), (1, True))
        self.assertEqual(set(self.statuses()), {evidence.PASS})

    def test_each_build_can_take_the_place_of_the_other_again_and_again(self):
        new = self.folder / large_upgrade.PARKED[large_upgrade.NEW]
        self.browser.app.write_text("old")
        new.write_text("new")
        self.replace(stop=mock.Mock(), read_info=mock.Mock())
        for build, content in ((large_upgrade.NEW, "new"), (large_upgrade.NEW, "new"), (large_upgrade.OLD, "old"),
                               (large_upgrade.NEW, "new")):
            self.update.install(build)
            self.assertEqual(self.browser.app.read_text(), content)
        self.assertEqual((self.folder / large_upgrade.PARKED[large_upgrade.OLD]).read_text(), "old")

    def walk_through(self, shown, most=None):
        """Goes through three Spaces while these pages come on screen. The third Space has the split."""
        session = saved_data.large_session(ORIGIN, MADE)
        workspace = workspace_of({**session, "spaces": session["spaces"][:3]})
        self.replace(comes_on_screen=lambda case, page, timeout: page in shown, keychain_prompts=lambda case: [])
        self.browser.desktop.key.reset_mock()
        with mock.patch.object(large_upgrade.speed, "wait_for_calm"):
            wrong = large_upgrade.missing_spaces(self.case, workspace, most)
        self.keys = "".join(call.args[0] for call in self.browser.desktop.key.call_args_list)
        return wrong

    def test_the_walk_ends_where_it_started(self):
        pages = ["s01-t06", "s02-t05", "s03-t05", "s03-t06"]
        self.assertEqual((self.walk_through(pages), self.keys), ([], "]]]"))
        self.assertEqual((self.walk_through(pages, most=2), self.keys), ([], "]["))

    def test_every_space_has_to_bring_its_own_page_on_screen(self):
        for shown, wrong in ((["s02-t05", "s03-t05", "s03-t06"], ["Space 01"]),
                             (["s01-t06", "s02-t05", "s03-t05"], ["Space 03"]),
                             ([], ["Space 01", "Space 02", "Space 03"])):
            self.assertEqual([item["Space"] for item in self.walk_through(shown)], wrong)

    def test_a_space_without_a_selected_tab_is_not_a_pass(self):
        with mock.patch.object(saved_data, "selected_pages", return_value={"Space 05": []}):
            self.assertEqual(len(self.walk_through([])), 1)

    def planted(self):
        self.update.workspace = workspace_of(saved_data.large_session(ORIGIN, MADE))
        with mock.patch.object(large_upgrade.subprocess, "run", return_value=mock.Mock(stdout=f"{self.folder}\n")):
            return large_upgrade.plant_old_ai_control(self.update)

    def test_the_old_files_have_ai_control_switched_on_and_nobody_answers(self):
        sockets = self.planted()
        entry = saved_data.read_json(self.folder / "data/ai-control/control.json")
        self.assertEqual([item["id"] for item in entry["profiles"]], MADE[:1])
        self.assertTrue(sockets[0].is_socket())
        self.assertEqual([large_upgrade.answers(path) for path in sockets], [False, False])
        sockets[0].unlink()
        with socket.socket(socket.AF_UNIX) as listener:
            listener.bind(str(sockets[0]))
            listener.listen()
            self.assertTrue(large_upgrade.answers(sockets[0]))

    def first_start(self, listening=False, switch=False, windows=2, opens=True):
        self.update.before = {"settings": {}}
        self.update.shown = {"windows": {"windows": 2}}
        self.update.workspace = workspace_of(saved_data.large_session(ORIGIN, MADE))
        self.replace(comes_on_screen=lambda *_: opens, plant_old_ai_control=lambda update: [Path("ctl.sock")],
                     start=mock.Mock(), finish=mock.Mock(), stop=mock.Mock(), answers=lambda path: listening,
                     windows_shown=lambda case: {"windows": windows})
        with mock.patch.object(large_upgrade.Update, "settings", return_value={"AIControlIsOn": switch}), \
                mock.patch.object(large_upgrade.Update, "put_copy_back"), \
                mock.patch.object(large_upgrade.Update, "read", return_value={"settings": {}}):
            large_upgrade.first_start(self.case, self.update)
        failed = [check.name for check in self.case.evidence.checks if check.status == evidence.FAIL]
        self.case.evidence.checks.clear()
        return failed

    def test_the_first_start_sees_ai_control_that_came_on_and_a_window_that_is_missing(self):
        self.assertEqual(self.first_start(), [])
        on = ["old files of AI control switch nothing on"]
        self.assertEqual(self.first_start(listening=True), on)
        self.assertEqual(self.first_start(switch=True), on)
        self.assertEqual(self.first_start(windows=1), ["the same windows are open"])
        self.assertEqual(self.first_start(opens=False), ["the session opens by itself"])

    def test_the_way_back_writes_the_loss_down_and_fails_nothing(self):
        self.update.used = {ENGINE: {"P, history b": True}}
        for problem in (None, BrowserError("no window")):
            self.replace(stop=mock.Mock(), start=mock.Mock(side_effect=problem), finish=mock.Mock(),
                         windows_shown=lambda case: {}, who_is_signed_in=lambda case: [None, None])
            with mock.patch.object(large_upgrade.Update, "read", return_value={ENGINE: {}}):
                large_upgrade.way_back(self.case, self.update)
            saved = json.loads(self.case.path("way-back.json").read_text())
            self.assertEqual(list(saved["lost"][ENGINE]), ["P, history b"])
            self.assertEqual("stopped" in saved, problem is not None)
        self.assertEqual(self.statuses(), [evidence.PASS, evidence.PASS])

    def test_a_kill_meets_the_first_start_with_the_old_data(self):
        self.update.before = {"settings": {"a": 1}}
        self.update.shown = {"windows": {"windows": 2}, "signed in": ["alice", "bob"]}
        order = mock.Mock()
        self.browser.running.return_value = 7
        self.replace(kill=order.kill, start=order.start, finish=order.finish, subprocess=order.subprocess,
                     windows_shown=lambda case: {"windows": 1}, who_is_signed_in=lambda case: ["alice", "bob"])
        self.browser.start_app = order.start_app
        with mock.patch.multiple(large_upgrade.Update, put_copy_back=order.put_copy_back, install=order.install,
                                 read=lambda update: {"settings": {}}):
            large_upgrade.killed_early(0)(self.case, self.update)
        self.assertEqual([call[0] for call in order.mock_calls],
                         ["put_copy_back", "install", "start_app", "kill", "start", "finish", "start", "finish"])
        self.assertEqual(self.browser.desktop.patience, {7: 0})
        self.assertEqual(self.statuses(), [evidence.FAIL, evidence.FAIL, evidence.PASS, evidence.PASS])

    def test_without_data_of_the_old_build_nothing_counts_as_passed(self):
        self.browser.data_directories.return_value = [self.folder / "nothing"]
        for action in (large_upgrade.show_data, large_upgrade.measure(large_upgrade.NEW), large_upgrade.first_start,
                       large_upgrade.in_use, large_upgrade.way_back, large_upgrade.killed_early(0)):
            with self.assertRaises(BrowserError):
                action(self.case, self.update)
        self.assertEqual(self.statuses(), [])


    def run_in_order(self, made, before):
        ran = []

        def run_cases(browser, evidence, cases, kind):
            ran.extend(cases)
            self.update.made, self.update.before = made, before if len(ran) > 1 else {}

        self.replace(run_cases=run_cases)
        large_upgrade.run_in_order(self.browser, self.case.evidence, self.update)
        return len(ran)

    def test_without_the_data_no_other_case_runs(self):
        self.assertEqual(self.run_in_order(made=False, before={}), 1)
        self.assertEqual(self.run_in_order(made=True, before={}), 2)
        self.assertEqual(self.statuses(), [evidence.NOT_TESTED] * 2)
        self.assertEqual(self.run_in_order(made=True, before={"settings": {}}), len(large_upgrade.CASES))

    def test_lost_addresses_are_written_down_also_when_the_case_stops(self):
        def action(case, update):
            case.browser.lost_addresses.append("lost")
            raise BrowserError("stopped")

        with self.assertRaises(BrowserError):
            large_upgrade.noting_lost_addresses(action)(self.case, self.update)
        self.assertIsNone(self.browser.lost_addresses)
        self.assertEqual(self.statuses(), [evidence.PASS])

    def lose_an_address(self, *_):
        """Command-T opens an empty panel, and the page loads at the second try."""
        self.browser.element.return_value = {"value": ""}
        self.case.site.wait = mock.Mock(side_effect=[None, {"data": {}}])
        self.case.open("http://a/", "a")

    def test_a_lost_address_is_red_in_every_step_except_the_two_of_0_3_4_before_the_update(self):
        line = "Command-T: the typed address is not lost"
        for name, action in large_upgrade.CASES.items():  # The same for the new app and for the build to compare.
            self.case.evidence.checks.clear()
            before = name.endswith(("the old version makes it", "the old version shows it"))
            step = large_upgrade.noting_lost_addresses(self.lose_an_address) if before else self.lose_an_address
            with self.subTest(name=name):
                self.assertEqual(action.__name__ == "noted", before)
                step(self.case, self.update)
                failed = [check.name for check in self.case.evidence.checks if check.status == evidence.FAIL]
                self.assertEqual(failed, [] if before else [line])
                self.assertIsNone(self.browser.lost_addresses)

    def test_only_what_0_3_4_does_before_the_update_may_be_typed_twice(self):
        noted = [name for name, action in large_upgrade.CASES.items() if action.__name__ == "noted"]
        self.assertEqual(noted, [f"{large_upgrade.CASE}, the old version makes it",
                                 f"{large_upgrade.CASE}, the old version shows it"])

    def test_the_large_session_comes_after_the_last_step_by_hand(self):
        order = mock.Mock()
        names = ("open_account", "sign_in", "open_page", "bookmark_page", "add_extension", "finish",
                 "write_large_session")
        self.browser.element.return_value = {"label": "Work, Profile: Work"}
        self.replace(first_spaces=lambda update: (["Personal", "Work"], MADE), grant_in_old_version=mock.Mock(),
                     stop=mock.Mock(), is_user=lambda *_: True, **{name: getattr(order, name) for name in names})
        with mock.patch.object(self.case, "open"):
            large_upgrade.make_data(self.case, self.update)
        self.assertEqual([call[0] for call in order.mock_calls][-2:], ["finish", "write_large_session"])
        order.write_large_session.assert_called_once_with(self.update, MADE)

    def measured(self, control=False, right=True):
        order = mock.Mock()
        wait = {"seconds": 1.5}
        order.one_round.return_value = {"page": wait, "page in the far Space": wait,
                                        "list": {**wait, "seconds until its page": 1.2 if right else None}}
        self.update.workspace = workspace_of(saved_data.large_session(ORIGIN, MADE))
        self.browser.window.return_value = {"frame": {"x": 0, "y": 31, "width": 1024, "height": 677}}
        self.update.before = {"settings": {}}
        self.replace(start=order.start, stop=order.stop)
        with mock.patch.multiple(large_upgrade.Update, put_copy_back=order.put_copy_back, install=order.install), \
                mock.patch.object(large_upgrade.speed, "one_round", order.one_round):
            large_upgrade.measure(large_upgrade.NEW)(self.case, self.update)
        return order

    def test_the_measurement_starts_with_the_same_data_and_asks_the_app_nothing(self):
        self.forbid_elements()
        order = self.measured()
        self.assertEqual([call[0] for call in order.mock_calls],
                         ["put_copy_back", "install", "start", "one_round", "stop"])
        self.assertEqual(order.one_round.call_args.args[1].space, "Space 20")
        self.assertEqual(self.statuses(), [evidence.PASS, evidence.PASS])

    def test_the_time_of_a_wrong_list_does_not_count(self):
        self.measured(right=False)
        self.assertEqual(self.statuses(), [evidence.PASS, evidence.FAIL])


class SpeedTests(unittest.TestCase):
    def test_the_time_of_ps_is_read(self):
        self.assertEqual([speed.seconds_in(text) for text in ("  0:01.50", "2:03.25", "1:00:02")],
                         [1.5, 123.25, 3602])

    @staticmethod
    def looks(*kinds):
        """Pictures of one colour each. A few points can differ, as on the edge of a letter."""
        return [[[kind * 20] * 3] * 999 + [[0, 0, 0]] for kind in kinds]

    def test_the_list_is_there_with_the_first_picture_that_stays(self):
        for kinds, number in (((1, 1, 2, 3, 3, 3), 3), ((1, 2), 1), ((1, 3, 1, 3, 3), 3), ((3, 3, 3), None)):
            self.assertEqual(speed.first_like_the_last(self.looks(*kinds)), number, kinds)

    def test_one_row_with_other_letters_is_another_list(self):
        plain = [[20, 20, 20]] * 5000
        self.assertFalse(speed.alike(plain, [[200, 200, 200]] * 30 + plain[30:]))
        self.assertTrue(speed.alike(plain, [[24, 20, 20]] * 5000))

    def test_the_last_space_is_the_far_one_and_its_list_stands_in_the_sidebar(self):
        far = speed.far_space({"frame": {"x": 0, "y": 31, "width": 1024, "height": 677}},
                              {"Space 01": ["s01-t06"], "Space 06": ["s06-t05"]})
        self.assertEqual((far.space, far.page), ("Space 06", "s06-t05"))
        self.assertTrue(all(50 <= x < 156 and 150 < y < 643 for x, y in speed.text_points(far.area)))

    def case(self, directory):
        self.site = site_server.Site()
        self.addCleanup(self.site.server_close)
        self.addCleanup(self.site.shutdown)
        browser = mock.Mock(desktop=fake_desktop(), site=self.site, pid=7)
        browser.desktop.stacks.return_value = "stacks"
        browser.desktop.screenshot.side_effect = self.take_picture
        browser.desktop.pixels.side_effect = lambda path, points: [[int(path.read_text())] * 3] * len(points)
        self.colour, self.pictures, self.in_picture = 0, 0, {}
        case = Case(browser, evidence.Evidence(Path(directory)), "speed")
        case.path("").mkdir(parents=True)
        self.enterContext(mock.patch.object(speed, "processor_seconds", return_value=0))
        self.enterContext(mock.patch.multiple(speed, SETTLE=0.2, STUCK=0.1, LIMIT=3))
        clock = mock.Mock(monotonic=lambda: 100 + self.pictures / 10)
        for module in (speed, site_server):
            self.enterContext(mock.patch.object(module, "time", clock))
        return case

    def take_picture(self, path):
        """Each picture takes a tenth of a second, and no other time passes. The first one is before the key."""
        self.pictures += 1
        self.in_picture.get(self.pictures, lambda: None)()
        path.write_text(str(self.colour))

    def test_the_list_and_the_page_have_times_of_their_own(self):
        far = speed.Far("Space 06", "s06-t05", {"x": 0, "y": 0, "width": 180, "height": 90})
        page = {"page": "s06-t05", "event": "state", "state": {"hidden": False}}
        with tempfile.TemporaryDirectory() as directory:
            case = self.case(directory)
            self.in_picture = {4: lambda: setattr(self, "colour", 90), 9: lambda: self.site.receive(page)}
            found = speed.list_wait(case, far)
            self.assertEqual(case.path("slow-Space 06.txt").read_text(), "stacks")
        self.assertEqual((found["not before"], found["seconds"], found["seconds until its page"]), (0.2, 0.3, 0.8))

    def test_a_list_that_never_comes_has_no_time(self):
        far = speed.Far("Space 06", "s06-t05", {"x": 0, "y": 0, "width": 180, "height": 90})
        with tempfile.TemporaryDirectory() as directory:
            case = self.case(directory)
            with mock.patch.object(speed, "LIMIT", 0.4):
                found = speed.list_wait(case, far)
        self.assertEqual((found["seconds"], found["seconds until its page"]), (None, None))


class KeychainTests(unittest.TestCase):
    def test_both_builds_may_read_the_key_and_the_keychains_are_as_before_when_it_stops(self):
        calls = []

        def security(*arguments):
            calls.append(" ".join(map(str, arguments)))
            return '    "/a/login.keychain-db"\n' if arguments[-1] == "user" else ""

        with mock.patch.object(certificate_choice, "require_hosted_runner"), \
                mock.patch.object(certificate_choice, "security", security), \
                mock.patch.object(large_upgrade, "security", security), \
                mock.patch.object(large_upgrade, "app_signature", side_effect=["teamid:EXAMPLE", "cdhash:12ab"]), \
                self.assertRaises(RuntimeError):
            with large_upgrade.shared_keychain(Path("/b"), Path("old"), Path("new")):
                raise RuntimeError
        own = "/b/update.keychain-db"
        self.assertIn(f"default-keychain -d user -s {own}", calls)
        opened = [call for call in calls if "-S apple-tool:,teamid:EXAMPLE,cdhash:12ab -s " in call]
        self.assertEqual(len(opened), len(KEYCHAIN_SERVICES))
        self.assertEqual(calls[-3:], ["default-keychain -d user -s /a/login.keychain-db",
                                      "list-keychains -d user -s /a/login.keychain-db", f"delete-keychain {own}"])

    def test_no_keychain_is_touched_outside_a_hosted_run(self):
        with mock.patch.dict("os.environ", GITHUB_ACTIONS="false"), \
                mock.patch.object(subprocess, "run") as ran, \
                mock.patch.object(large_upgrade, "app_signature", return_value="teamid:EXAMPLE"), \
                mock.patch.object(large_upgrade, "security", return_value=""), \
                self.assertRaises(DesktopError):
            with large_upgrade.shared_keychain(Path("/b"), Path("old")):
                pass
        ran.assert_not_called()


if __name__ == "__main__":
    unittest.main()
