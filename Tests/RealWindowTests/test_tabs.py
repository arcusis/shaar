# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the real-window tests decide which tab is on screen. The app itself runs only in CI."""

import importlib
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from desktop import Desktop
import evidence
from fake_desktop import fake_desktop
import run as runner
from browser import AddressLost, BrowserError
import reduce_motion
from scenarios import (bluetooth_question, clear_site_data, command_panel_clicks, launch_shortcuts, new_window_links,
                       open_from_other_apps, page_menu, panel_return, private_output, private_settings, session,
                       setup_clicks)
import steps
import tabs


class Pages:
    """Test pages that all report at once whether they are hidden."""

    def __init__(self, visible):
        self.visible = visible

    def events(self, page, event, since):
        return [{"state": {"hidden": True}}, {"state": {"hidden": page != self.visible}}]


def make_case(directory, visible=None, **desktop):
    app = mock.Mock(desktop=fake_desktop(**desktop), site=Pages(visible), pid=7)
    return steps.Case(app, evidence.Evidence(Path(directory)), "tabs")


class TabTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = directory.name

    def statuses(self, case):
        return [item.status for item in case.evidence.checks]

    def test_the_page_on_screen_is_the_one_whose_last_report_is_visible(self):
        case = make_case(self.directory, "kestrel")
        self.assertEqual(tabs.on_screen(case, ["harbour", "kestrel"], 0), "kestrel")
        self.assertIsNone(tabs.on_screen(case, ["harbour"], 0))

    def test_another_page_on_screen_fails_the_check_and_is_named(self):
        case = make_case(self.directory, "kestrel")
        with mock.patch.object(tabs, "comes_on_screen", return_value=False):
            self.assertFalse(tabs.check_on_screen(case, "goes back", "harbour", ["harbour", "kestrel"]))
        self.assertIn('"on screen": "kestrel"', case.evidence.checks[0].detail)

    def test_a_tab_that_changes_fails_the_check_that_it_stays(self):
        case = make_case(self.directory, "kestrel")
        with mock.patch.object(tabs.time, "sleep"):
            tabs.check_stays(case, "stays", "kestrel", ["harbour", "kestrel"])
            tabs.check_stays(case, "stays", "harbour", ["harbour", "kestrel"])
        self.assertEqual(self.statuses(case), [evidence.PASS, evidence.FAIL])


    def test_a_lost_address_fails_a_check_and_is_typed_again(self):
        case = make_case(self.directory, **{"windows.return_value": [], "tree.return_value": {}})
        case.browser.open.side_effect = [None, AddressLost("the field is empty"), None]
        tabs.open_tabs(case, ["harbour", "kestrel", "lantern"])
        case.browser.open_after_lost_address.assert_called_once_with("/titled.html?name=kestrel", "kestrel")
        self.assertEqual(self.statuses(case), [evidence.FAIL])
        self.assertIn("the field is empty", case.evidence.checks[0].detail)

    def test_a_lost_address_is_noted_while_a_scenario_goes_on_and_fails_it_at_the_end(self):
        for lost, status in (([], evidence.PASS), ([{"typed": "http://a/", "in the field": ""}], evidence.FAIL)):
            case = make_case(self.directory, **{"windows.return_value": [], "tree.return_value": {}})
            case.evidence.checks.clear()
            with self.subTest(lost=lost), self.assertRaises(BrowserError), tabs.typing_again(case):
                case.browser.lost_addresses.extend(lost)
                raise BrowserError("The check comes also when the scenario stops")
            self.assertEqual(self.statuses(case), [status])
            self.assertIsNone(case.browser.lost_addresses)

    def test_a_page_with_kept_data_reports_a_lost_address_too(self):
        case = make_case(self.directory, **{"windows.return_value": [], "tree.return_value": {}})
        case.site = mock.Mock(**{"wait.return_value": {"data": {"file": 6}}})
        case.browser.open.side_effect = [None, AddressLost("the field is empty")]
        self.assertEqual(clear_site_data.visit(case, "first", keep="heron"), {"file": 6})
        self.assertEqual(clear_site_data.visit(case, "second"), {"file": 6})
        case.browser.open_after_lost_address.assert_called_once_with("/kept.html?name=second", "second")
        self.assertEqual([(item.name, item.status) for item in case.evidence.checks],
                         [("the address panel takes every typed address", status)
                          for status in (evidence.PASS, evidence.FAIL)])


class ReduceMotionTests(unittest.TestCase):
    def setUp(self):
        self.stored, self.takes_effect, self.commands = "1", True, []
        self.desktop = mock.Mock(reduces_motion=lambda: self.stored == "1")
        patches = (mock.patch.object(reduce_motion, "defaults", self.defaults),
                   mock.patch.object(reduce_motion, "wait_until", lambda condition, *_: condition()),
                   mock.patch.dict(os.environ, GITHUB_ACTIONS="true"))
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)

    def defaults(self, action, *values):
        self.commands.append((action, *values))
        if action == "delete":
            self.stored = None
        if action == "write" and self.takes_effect:
            self.stored = {"true": "1", "false": "0"}[values[-1]]
        return mock.Mock(returncode=int(self.stored is None), stdout=f"{self.stored}\n")

    def test_it_refuses_outside_a_hosted_runner(self):
        with mock.patch.dict(os.environ, GITHUB_ACTIONS=""), self.assertRaises(reduce_motion.DesktopError):
            with reduce_motion.reduce_motion(self.desktop, False):
                self.fail("the setting was changed")
        self.assertEqual(self.commands, [])

    def test_it_is_off_inside_the_block_and_on_again_after_an_error(self):
        with self.assertRaises(ValueError), reduce_motion.reduce_motion(self.desktop, False) as changed:
            self.assertTrue(changed)
            self.assertEqual(self.stored, "0")
            raise ValueError
        self.assertEqual(self.stored, "1")

    def test_a_setting_that_was_never_stored_is_removed_again(self):
        self.stored = None
        with reduce_motion.reduce_motion(self.desktop, True) as changed:
            self.assertTrue(changed)
        self.assertEqual(self.commands[-1], ("delete",))

    def test_it_says_when_macos_keeps_the_old_value(self):
        self.takes_effect = False
        with reduce_motion.reduce_motion(self.desktop, False) as changed:
            self.assertFalse(changed)


class EngineCheckTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = directory.name

    def results(self, titles):
        case = make_case(self.directory)
        page_menu.check_menu(case, titles, "View Frame Source", ("Back", "Reload Frame"))
        return [item.status for item in case.evidence.checks]

    def test_the_menu_needs_its_source_command_once(self):
        usual = ["Back", "Reload", "Reload Frame", "Inspect"]
        for more, result in (((), "fail"), (("View Page Source",), "fail"), (("View Frame Source",), "pass"),
                             (("View Page Source", "View Frame Source"), "pass"), (("View Frame Source",) * 2, "fail")):
            with self.subTest(more=more):
                self.assertEqual(self.results([*usual, *more]), [result, "pass"])

    def test_the_inspector_command_is_not_a_page_source_command(self):
        self.assertEqual(page_menu.source_commands(["Open source", "View Page Source"]), ["View Page Source"])

    def test_a_menu_without_its_usual_commands_is_no_proof(self):
        self.assertEqual(self.results(["Back", "View Frame Source"]), ["pass", "fail"])

    def test_the_bluetooth_answer_is_forgotten_on_hosted_runners_only(self):
        with mock.patch.dict(os.environ, GITHUB_ACTIONS=""), mock.patch.object(
                bluetooth_question.subprocess, "run") as command:
            with self.assertRaises(reduce_motion.DesktopError):
                bluetooth_question.forget_the_answer(mock.Mock())
        command.assert_not_called()

    def bluetooth_results(self, question, forgotten=True):
        app = mock.Mock()
        app.site.wait.return_value = {"data": [{"status": "fulfilled", "value": True}]}
        record = evidence.Evidence(Path(self.directory))
        case = bluetooth_question.PromptCase(app, record, "bluetooth")
        with mock.patch.object(bluetooth_question, "forget_the_answer", return_value=forgotten), \
                mock.patch.object(bluetooth_question, "visible_prompt_texts", return_value=question), \
                mock.patch.object(bluetooth_question, "wait_until", lambda condition, *_: condition()), \
                mock.patch.object(case, "open"), mock.patch.object(case, "refuse_system_prompts"):
            bluetooth_question.page_that_asks("bluetooth")(case)
        return [item.status for item in record.checks]

    def test_a_question_fails_and_a_kept_answer_is_not_tested(self):
        self.assertEqual(self.bluetooth_results(["\u201cShaar\u201d would like to use Bluetooth."]), ["fail", "pass"])
        self.assertEqual(self.bluetooth_results([]), ["pass", "pass"])
        self.assertEqual(self.bluetooth_results([], forgotten=False), ["not tested"])


class QuestionTests(unittest.TestCase):
    """Questions of macOS and panels that are in the way of the next keys."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.case = make_case(directory.name)
        self.waiting = ["one", "two"]
        self.case.desktop.tree.return_value = {}
        self.case.desktop.windows.side_effect = lambda *_: [{"owner": "UserNotificationCenter"} for _ in self.waiting]
        self.case.desktop.dismiss_system_prompt.side_effect = lambda: self.waiting.pop()

    def test_every_waiting_question_is_answered(self):
        steps.clear_system_prompt(self.case)
        self.assertEqual((self.waiting, self.case.prompts), ([], ["two", "one"]))

    def test_a_question_without_a_button_does_not_hold_the_case(self):
        self.case.desktop.dismiss_system_prompt.side_effect = lambda: None
        steps.clear_system_prompt(self.case)
        self.assertEqual(self.case.prompts, [""])

    def test_a_case_can_put_a_step_before_each_key(self):
        with mock.patch.object(Desktop, "__init__", return_value=None), mock.patch.object(Desktop, "call") as call:
            call.return_value = {"letters": 3, "down": 3, "up": 3, "ms": 0}
            desktop = Desktop()
            desktop.before_key = lambda: call("answer")
            desktop.key("p", "cmd")
            desktop.type("abc")
        self.assertEqual([item.args[0] for item in call.call_args_list], ["answer", "key", "answer", "type"])

    def test_a_panel_left_open_is_closed_after_a_case_that_stops(self):
        def stops(case):
            raise private_output.BrowserError("stopped")

        with mock.patch.object(private_output, "a_panel_is_open", return_value=True), \
                mock.patch.object(private_output, "close_panel") as close, \
                self.assertRaises(private_output.BrowserError):
            private_output.on_its_own(stops)(self.case)
        close.assert_called_once_with(self.case)


class PaneTests(unittest.TestCase):
    def test_legacy_split_buttons_use_the_browser_process_tree(self):
        button = {"role": "AXButton", "label": "Page kestrel, left pane"}
        browser = mock.Mock(spec_set=["desktop", "pid", "elements"], pid=7)
        browser.elements.return_value = []
        browser.desktop.tree.return_value = {"children": [button]}

        self.assertEqual(tabs.split_buttons(browser, "kestrel"), {"kestrel": button})
        browser.desktop.tree.assert_called_once_with(7)

    def clicks(self, lost_first):
        """The checks when the first click in another pane is lost, or not."""
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        case, selected = make_case(directory.name), ["pane-two"]

        def click(_, page, place):
            lost, selected[0] = lost_first and page != selected[0], page
            return {"mousedown": ["press"], "mouseup": ["press"], "pressed": [] if lost else [None]}

        with mock.patch.multiple(command_panel_clicks, click_in_pane=click, button_in_pane=mock.Mock(),
                                 close_panel=mock.Mock(), address_in_panel=lambda _: selected[0]), \
                mock.patch.object(case, "look"):
            command_panel_clicks.click_other_panes(case, "without the panel", mock.Mock())
        return [item.status for item in case.evidence.checks]

    def test_a_lost_first_click_is_told_from_a_lost_second_one(self):
        self.assertEqual(self.clicks(lost_first=False), ["pass", "pass", "pass"])
        self.assertEqual(self.clicks(lost_first=True), ["fail", "pass", "pass"])


class BothPanesTests(unittest.TestCase):
    """What the cases for the other pane record when a page misses part of a press."""

    def both(self, works, selects=True):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        case, used, clicks = make_case(directory.name), ["pane-two"], {"pane-one": 1, "pane-two": 2}
        box = lambda _, page, name: {"x": clicks[page], "y": 0, "width": 0, "height": 0}

        def act(page):
            in_use, used[0] = used[0] == page, page if selects else used[0]
            return {"started": True, "ended": works(page, in_use)}

        with mock.patch.multiple(command_panel_clicks, box_in_pane=box, address_in_panel=lambda _: used[0]), \
                mock.patch.object(command_panel_clicks.time, "sleep"), mock.patch.object(case, "look"):
            command_panel_clicks.in_both_panes(case, "a press", act)
        return [item.status for item in case.evidence.checks]

    def test_each_pane_is_the_other_one_once_and_in_use_once(self):
        seen = []
        self.both(lambda page, in_use: seen.append((page, in_use)) or True)
        self.assertEqual(seen, [("pane-one", False), ("pane-one", True), ("pane-two", False), ("pane-two", True)])

    def test_a_fault_in_one_direction_fails_and_leaves_the_control_alone(self):
        self.assertEqual(self.both(lambda page, in_use: True), ["pass", "pass", "pass"])
        self.assertEqual(self.both(lambda page, in_use: in_use or page == "pane-one"), ["fail", "pass", "pass"])

    def test_a_pane_that_is_not_selected_fails(self):
        self.assertEqual(self.both(lambda *_: True, selects=False), ["pass", "fail", "pass"])


class PressTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.case = make_case(directory.name)
        self.case.browser.site = self.case.site = mock.Mock()
        self.enterContext(mock.patch.multiple(command_panel_clicks, open_split_view=mock.DEFAULT,
                                              box_in_pane=lambda *_: dict(x=0, y=0, width=100, height=20)))
        self.enterContext(mock.patch.object(command_panel_clicks.time, "sleep"))

    def result(self, scenario, reports):
        """What the case says about a page that sends these reports."""
        self.case.site.events = lambda page, event=None, since=0: [
            {"data": data} for sender, kind, data in reports if sender == page and event in (None, kind)]
        with mock.patch.object(command_panel_clicks, "in_both_panes") as both:
            scenario(self.case)
        return both.call_args.args[2]("pane-one")

    def test_letters_in_the_page_left_behind_are_noticed(self):
        typed = [("pane-one", "typed", {"value": "heron"[:count]}) for count in range(1, 6)]
        click = ("pane-one", "click", {"target": "field"})
        good = self.result(command_panel_clicks.type_in_other_pane, [click, *typed])
        self.assertTrue(all(good.values()), good)
        bad = self.result(command_panel_clicks.type_in_other_pane,
                          [click, click, *typed[1:], ("pane-two", "keydown", {"key": "h"})])
        self.assertFalse(any(bad.values()), bad)

    def test_only_the_whole_sentence_counts_as_selected(self):
        sentence = command_panel_clicks.SENTENCE
        for texts, whole in (((sentence[:5], sentence), True), ((sentence, sentence[:5]), False), ((), False)):
            with self.subTest(texts=texts):
                reports = [("pane-one", "selection", {"text": text}) for text in texts]
                self.assertEqual(self.result(command_panel_clicks.select_in_other_pane, reports),
                                 {"whole sentence": whole})

    def drag(self, reports):
        self.case.desktop.drag.return_value = {"down": 1, "up": 1}
        with mock.patch.object(self.case, "look"):
            return self.result(command_panel_clicks.drag_in_other_pane, reports)

    def test_a_drag_that_ends_early_is_noticed(self):
        self.assertEqual(self.drag([("pane-one", "dragstart", {})]), {"started once": True, "dropped once": False})

    def test_a_lost_drag_keeps_what_macos_and_both_pages_noticed(self):
        self.drag([("pane-one", "mousedown", {}), ("pane-two", "mouseup", {})])
        kept = json.loads(self.case.path("00-pane-one-lost-drag.json").read_text(encoding="utf-8"))
        self.assertEqual(kept["macOS"], {"down": 1, "up": 1})
        self.assertEqual({page: len(reports) for page, reports in kept["pages"].items()},
                         {"pane-one": 1, "pane-two": 1})

    def test_a_whole_drag_keeps_nothing(self):
        self.drag([("pane-one", "dragstart", {}), ("pane-one", "dropped", {})])
        self.assertFalse(self.case.path("00-pane-one-lost-drag.json").exists())


class WindowDragTests(unittest.TestCase):
    START = {"x": 0, "y": 31, "width": 1024, "height": 677}

    def drag(self, moves):
        with tempfile.TemporaryDirectory() as directory:
            case, frame = make_case(directory), dict(self.START)
            case.browser.window.side_effect = lambda: {"frame": dict(frame)}
            if moves:
                case.desktop.drag.side_effect = lambda start, end: frame.update(
                    x=frame["x"] + end[0] - start[0], y=frame["y"] + end[1] - start[1])
            case.desktop.place_window.side_effect = lambda pid, now, target: frame.update(target)
            with mock.patch.object(case, "look"), mock.patch.object(panel_return, "wait_until", lambda test, _: test()):
                moved, _ = panel_return.drag_moves_window(case, (300, 47))
            return moved, frame

    def test_a_window_that_follows_the_drag_is_told_from_one_that_stays(self):
        self.assertEqual(self.drag(moves=True), (True, self.START))
        self.assertEqual(self.drag(moves=False), (False, self.START))

    def _toolbar_nodes(self, address_x, address_width, dev_x):
        return [
            {"role": "AXButton", "identifier": "browser.chrome.reload",
             "frame": {"x": 180, "y": 33, "width": 28, "height": 28}},
            {"role": "AXButton", "identifier": "browser.chrome.address",
             "frame": {"x": address_x, "y": 34, "width": address_width, "height": 26}},
            {"role": "AXButton", "identifier": "browser.developmentMode",
             "frame": {"x": dev_x, "y": 33, "width": 146, "height": 28}},
        ]

    def test_moving_the_window_accepts_99pt_gaps_and_rejects_cramped_sides(self):
        with tempfile.TemporaryDirectory() as directory:
            case = make_case(directory)
            # 1024pt window with Share (#4613) + Dev Mode (#4614): 99pt left gap, 98pt right gap.
            with (
                mock.patch.object(panel_return, "open_page"),
                mock.patch.object(panel_return, "window_nodes",
                                  return_value=self._toolbar_nodes(307, 371, 776)),
                mock.patch.object(panel_return, "drag_moves_window", return_value=(True, {})) as drag,
            ):
                panel_return.moving_the_window(case)
            self.assertEqual([call.args[1][0] for call in drag.call_args_list], [228, 287, 698])

            # Left gap < 3 * BESIDE (59pt < 60pt) raises.
            with (
                mock.patch.object(panel_return, "open_page"),
                mock.patch.object(panel_return, "window_nodes",
                                  return_value=self._toolbar_nodes(267, 371, 776)),
            ):
                with self.assertRaisesRegex(panel_return.BrowserError, "address is too long"):
                    panel_return.moving_the_window(case)

            # Right gap < 2 * BESIDE (39pt < 40pt) raises.
            with (
                mock.patch.object(panel_return, "open_page"),
                mock.patch.object(panel_return, "window_nodes",
                                  return_value=self._toolbar_nodes(307, 371, 717)),
            ):
                with self.assertRaisesRegex(panel_return.BrowserError, "right side of the address"):
                    panel_return.moving_the_window(case)


class SessionRecoveryScenarioTests(unittest.TestCase):
    def test_banner_matches_count_accepts_plain_and_timestamped_banners(self):
        self.assertTrue(session.banner_matches_count("Previous session available (4 tabs)", 4))
        self.assertTrue(session.banner_matches_count("Previous session available (4 tabs) — from 3:48 AM", 4))
        self.assertTrue(
            session.banner_matches_count("Previous session available (1 tab) — from 12/31/26, 3:48 AM", 1)
        )
        self.assertFalse(session.banner_matches_count("Previous session available (4 tabs) — from 3:48 AM", 3))
        self.assertFalse(session.banner_matches_count(None, 4))

    def test_offer_after_closed_window_expects_auto_restore_without_banner(self):
        with tempfile.TemporaryDirectory() as directory:
            case = make_case(directory)
            case.shoot = mock.Mock()
            case.browser.element.return_value = None
            full = ["Page first, Pinned", "Account", "Page second", "Page third", "Page fourth"]
            with (
                mock.patch.object(session, "open_more", return_value=full),
                mock.patch.object(session, "kill") as kill_mock,
                mock.patch.object(session, "tabs", return_value=list(full)),
                mock.patch.object(session.time, "sleep"),
            ):
                session.offer_after_closed_window(case)
            kill_mock.assert_called_once_with(case.browser)
            case.browser.launch.assert_called_once_with()
            self.assertEqual([c.status for c in case.evidence.checks], ["pass", "pass"])

class NewWindowTests(unittest.TestCase):
    FRAMES = ({"x": 0, "y": 31, "width": 1024, "height": 677}, {"x": 40, "y": 80, "width": 420, "height": 300})
    ADDRESS = {"role": "AXButton", "identifier": "browser.chrome.address"}

    def described(self, controls):
        """What is recorded about Shaar's window and a second one with these controls."""
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        shown = [{"role": "AXWindow", "title": "", "frame": frame, "children": children}
                 for frame, children in zip(self.FRAMES, ([self.ADDRESS], controls))]
        self.case = make_case(directory.name, **{"tree.return_value": {"children": shown}})
        self.case.browser.windows.return_value = [
            {"id": number, "title": "", "owner": "Shaar", "layer": 0, "frame": frame}
            for number, frame in enumerate(self.FRAMES)]
        self.case.browser.elements.return_value = []
        return new_window_links.described(self.case)[1:]

    def kind(self, opened):
        new_window_links.check_kind(self.case, True, opened)
        return self.case.evidence.checks[-1].status

    def test_only_a_window_with_shaar_controls_is_one_of_shaars(self):
        self.assertEqual(self.kind(self.described([self.ADDRESS])), "pass")
        self.assertEqual(self.kind(self.described([{"role": "AXTabGroup"}])), "fail")

    def test_a_page_that_nobody_can_see_passes_nothing(self):
        self.described([])
        self.case.site = mock.Mock()
        self.assertEqual(self.kind([]), "fail")
        new_window_links.check_close(self.case, [])
        self.assertEqual(self.case.evidence.checks[-1].status, "fail")
        new_window_links.check_new_tab(self.case, [])
        self.assertEqual(self.case.evidence.checks[-1].status, "not tested")
        self.case.desktop.key.assert_not_called()


class AimTests(unittest.TestCase):
    """Where a scenario clicks and what it reads there."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = directory.name

    def test_settings_in_the_launcher_is_the_action_and_not_the_web_search(self):
        frame = {"x": 0, "y": 0, "width": 9, "height": 9}
        rows = [{"role": "AXButton", "label": label, "frame": frame}
                for label in ("Settings, Open in Private, Search Web", "Settings, Shaar · ⌘,")]
        case = make_case(self.directory, **{"tree.return_value": {"children": rows}})
        self.assertEqual(private_settings.settings_action(case), rows[1])

    def test_only_mini_windows_are_closed_before_the_dock_icon_case(self):
        button = {"role": "AXButton", "subrole": "AXCloseButton", "frame": {"x": 0, "y": 0, "width": 9, "height": 9}}
        mini = [{"id": number, "title": "Mini window"} for number in (1, 2)]
        shown = [*mini, {"id": 3, "title": "Page gull"}]
        case = make_case(self.directory)
        case.desktop.tree.side_effect = lambda _: {
            "children": [{"title": item["title"], "children": [button]} for item in shown]}
        case.desktop.click.side_effect = lambda *_: shown.pop(0)
        case.browser.ordinary_windows.side_effect = lambda: list(shown)
        open_from_other_apps.close_mini_windows(case)
        self.assertEqual([item["id"] for item in shown], [3])


class LaunchTests(unittest.TestCase):
    """What was on the screen and to hear until the browser window came."""

    def start(self, floating, heard, old=False):
        with tempfile.TemporaryDirectory() as directory, \
                mock.patch.object(launch_shortcuts.subprocess, "run"), \
                mock.patch.object(launch_shortcuts, "wait_until", lambda probe, *_: next(filter(None, map(
                    lambda _: probe(), range(9))), None)):
            case = make_case(directory)
            case.browser.has_old_setup = old
            case.browser.floating_windows.side_effect = [*floating, *[[]] * 9]
            case.browser.is_heard.side_effect = [*heard, *[False] * 9]
            launch_shortcuts.check_start(case, launch_shortcuts.start(case))
            return [item.status for item in case.evidence.checks]

    def test_a_start_that_shows_the_window_at_once_passes(self):
        self.assertEqual(self.start([], []), [evidence.PASS, evidence.PASS])

    def test_an_animation_or_a_sound_before_the_window_fails(self):
        self.assertEqual(self.start([["splash"], []], [False, True]), [evidence.FAIL, evidence.FAIL])

    def test_the_animation_of_the_last_release_is_not_held_against_it(self):
        self.assertEqual(self.start([["splash"]], [True], old=True), [evidence.NOT_TESTED, evidence.NOT_TESTED])


class SetupTests(unittest.TestCase):
    def test_what_the_last_release_cannot_do_is_not_tested(self):
        for action, count in ((setup_clicks.profile_step_while_inactive, 2), (setup_clicks.close_with_the_keyboard, 3)):
            with self.subTest(action=action.__name__), tempfile.TemporaryDirectory() as directory:
                case = make_case(directory)
                case.browser.has_old_setup = True
                action(case)
                self.assertEqual([item.status for item in case.evidence.checks], [evidence.NOT_TESTED] * count)

    def test_the_first_profile_is_read_from_the_saved_windows(self):
        with tempfile.TemporaryDirectory() as directory:
            case = make_case(directory)
            case.browser.data_directories.return_value = [Path(directory)]
            self.assertEqual(setup_clicks.saved_profile(case), {})
            (Path(directory) / "workspace.json").write_text(json.dumps(
                {"catalog": {"profiles": [{"name": "Harbour", "tint": "rose"}, {"name": "Work"}]}}))
            self.assertEqual(setup_clicks.saved_profile(case), {"name": "Harbour", "tint": "rose"})


class ScenarioTests(unittest.TestCase):
    def test_every_scenario_can_be_imported(self):
        for name in runner.available_scenarios():
            with self.subTest(scenario=name):
                self.assertTrue(callable(importlib.import_module(f"scenarios.{name}").run))

    def test_control_is_held_around_all_keys(self):
        desktop = Desktop.__new__(Desktop)
        desktop.call = mock.Mock()
        desktop.hold_control("tab", "escape")
        desktop.call.assert_called_once_with("hold-control", 48, 53)
        desktop.hold_command("tab")
        desktop.call.assert_called_with("hold-command", 48)



class SleepablePageTests(unittest.TestCase):
    def test_write_sleepable_page_plain(self):
        with tempfile.TemporaryDirectory() as directory:
            case = make_case(directory)
            case.site.origin = "http://127.0.0.1:49168"
            file = tabs.write_sleepable_page(case, "sleeper")
            self.assertEqual(file, case.path("sleeper.html").resolve())
            self.assertFalse((file.parent / "audible-clip.webm").exists())
            html = file.read_text(encoding="utf-8")
            self.assertIn("<title>Page sleeper</title>", html)
            self.assertIn("http://127.0.0.1:49168/report", html)
            self.assertIn("navigator.sendBeacon", html)
            self.assertIn("hidden: document.hidden", html)
            self.assertIn("mousemove", html)
            self.assertIn("state.boxes", html)
            self.assertNotIn("<video", html)

            custom = tabs.write_sleepable_page(case, "sleeper", filename="custom.html")
            self.assertEqual(custom, case.path("custom.html").resolve())

    def test_write_sleepable_page_with_tune(self):
        with tempfile.TemporaryDirectory() as directory:
            case = make_case(directory)
            case.site.origin = "http://127.0.0.1:49168"
            file = tabs.write_sleepable_page(case, "tune", with_tune=True)
            clip = file.parent / "audible-clip.webm"
            self.assertTrue(clip.is_file())
            self.assertEqual(clip.read_bytes(), (ROOT / "Tests/RealWindowTests/pages/audible-clip.webm").read_bytes())
            html = file.read_text(encoding="utf-8")
            self.assertIn("<title>Page tune</title>", html)
            self.assertIn('<video id="clip" src="audible-clip.webm" loop playsinline disablepictureinpicture></video>', html)
            self.assertIn("clip.addEventListener('click', () => clip.paused ? clip.play() : clip.pause());", html)
            self.assertIn("audioBytes: video.webkitAudioDecodedByteCount", html)
            self.assertIn("mousemove", html)

    def test_open_sleepable_page(self):
        with tempfile.TemporaryDirectory() as directory:
            case = make_case(directory)
            case.site.origin = "http://127.0.0.1:49168"
            case.browser.app = Path("/Applications/Shaar.app")
            case.browser.loaded_state.return_value = {"hidden": False}
            with mock.patch("tabs.subprocess.run") as run_open:
                state = tabs.open_sleepable_page(case, "tune", with_tune=True)
            self.assertEqual(state, {"hidden": False})
            expected_file = case.path("tune.html").resolve()
            run_open.assert_called_once_with(["open", "-a", case.browser.app, expected_file], check=True)
            case.browser.enter_address.assert_not_called()
            case.browser.loaded_state.assert_called_once()
            self.assertEqual(case.browser.loaded_state.call_args.args[0], "tune")

    def test_agent_tool_tab_matches_sleepable_file_url_by_title(self):
        from agent_tool import AgentTool

        app = mock.Mock(app=Path("/Applications/Shaar.app"))
        tool = AgentTool(app)
        listed = [
            {"id": "t-behind", "url": "file:///tmp/behind.html", "title": "Page behind"},
            {"id": "t-front", "url": "http://127.0.0.1:9/titled.html?name=front", "title": "Page front"},
        ]
        with mock.patch.object(tool, "ask", return_value=listed):
            self.assertEqual(tool.tab("behind"), "t-behind")
            self.assertEqual(tool.tab("front"), "t-front")

if __name__ == "__main__":
    unittest.main()
