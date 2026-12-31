# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the scenario measures and when it counts a window as closed. The app itself runs only in CI."""

from pathlib import Path
import re
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from browser import BrowserError
import evidence
from fake_desktop import fake_desktop
from scenarios import close_window_time as scenario
from site_server import Site
from steps import Case

WINDOW, OTHER = 7, 8
PAGES = Path(__file__).parent / "pages"
PAGE = (PAGES / "many.html").read_text(encoding="utf-8")


class CloseWindowTimeTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.site = Site()
        self.addCleanup(self.site.server_close)
        self.addCleanup(self.site.shutdown)
        self.browser = mock.Mock(desktop=fake_desktop(), site=self.site)
        self.browser.window.return_value = {"id": WINDOW}
        self.browser.box.return_value = {"x": 0, "y": 0}
        self.case = Case(self.browser, evidence.Evidence(Path(directory.name)), "case")
        self.case.look, self.case.check = mock.Mock(), mock.Mock()
        self.lost = []
        self.browser.desktop.command_click.side_effect = self.follow_link

    def report(self, page, event):
        self.site.receive({"page": page, "event": event})

    def follow_link(self, x, y):
        number = int(y // scenario.CELL * scenario.COLUMNS + x // scenario.CELL)
        if number in self.lost:
            self.lost.remove(number)
        else:
            self.report(f"open-{number}", "load")

    def open_many(self, count):
        with mock.patch.object(scenario, "open_page", side_effect=lambda *_: self.report(scenario.LINKS, "load")), \
                mock.patch.object(scenario, "wait_until", side_effect=lambda condition, *_: condition()):
            scenario.open_many(self.case, count)

    def test_each_link_is_clicked_once_and_a_lost_click_again(self):
        self.lost = [3, 27]
        self.open_many(60)
        self.assertEqual(scenario.open_pages(self.site), {scenario.LINKS, *(f"open-{number}" for number in range(59))})
        self.assertEqual(self.browser.desktop.command_click.call_count, 59 + 2)

    def test_pages_that_do_not_open_stop_the_case(self):
        self.lost = [3] * scenario.TRIES
        with self.assertRaisesRegex(BrowserError, "9 of 10"):
            self.open_many(10)

    def test_a_page_that_ended_is_not_open(self):
        for page in ("first", "second"):
            self.report(page, "load")
        time.sleep(0.001)
        self.report("first", "pagehide")
        self.assertEqual(scenario.open_pages(self.site), {"second"})

    def test_the_page_has_its_links_where_they_are_clicked(self):
        self.assertIn(f"repeat({scenario.COLUMNS}, {scenario.CELL}px); grid-auto-rows: {scenario.CELL}px", PAGE)
        self.assertIn(f"wishes.get('link') || '{scenario.TITLED}'", PAGE)
        self.assertIn("link.href = `${target}name=open-${number}`", PAGE)

    def test_the_time_ends_when_this_window_is_gone(self):
        def measure(*args, **kwargs):
            started = time.monotonic()
            self.report("first", "pagehide")
            return {"started": started, "window": 49}

        self.browser.desktop.call.side_effect = measure
        for page in ("older", "first"):
            self.report(page, "load")
        self.report("older", "pagehide")
        taken = scenario.closing_time(self.case)
        self.assertEqual(taken["window"], 49)
        self.assertEqual(taken["pages"], 1)
        self.assertLess(taken["last page"], taken["window"])
        self.browser.desktop.call.assert_called_once_with("time-window-close", WINDOW, 13, "cmd+shift", timeout=65)

    def test_close_phases_use_this_window_and_keep_overlap_with_order_out(self):
        timing = {"started": 100, "gone": 100.375}
        lines = """Hide window 7 uptime 99 99 99
Hide window 8 uptime 100 100 100
Hide window 7 uptime 100.125 100.25 100.5"""
        phases = scenario.close_phases(WINDOW, timing, lines)
        keys = ("shortcut to entry", "entry to orderOut end", "orderOut end to gone")
        self.assertEqual([phases[key] for key in keys], [125, 375, -125])
        self.assertIn("error", scenario.close_phases(9, timing, lines))

    def test_order_to_gone_includes_the_second_flush(self):
        timing = {"started": 10, "gone": 10.875}
        phases = scenario.close_phases(WINDOW, timing, "Hide window 7 uptime 10.125 10.25 10.5 10.75")
        self.assertEqual(phases["orderOut end to gone"], 375)
        self.assertEqual(phases["flush"], 250)
        self.assertEqual(phases["flush to gone"], 125)
        self.assertEqual(phases["shortcut to entry"] + phases["entry to flush"] + phases["flush to gone"], 875)

    def test_a_window_that_stays_has_no_time(self):
        self.browser.desktop.call.return_value = {"started": time.monotonic(), "window": None}
        self.assertEqual(scenario.closing_time(self.case),
                         {"window": None, "pages": 0, "first page": None, "last page": None})

    def passes(self, action, *times):
        with mock.patch.multiple(scenario, open_page=mock.Mock(), open_many=mock.Mock(),
                                 closing_time=mock.Mock(side_effect=[{"window": taken} for taken in times])):
            action(self.case)
        return self.case.check.call_args_list[-2].args[1]

    def test_only_a_page_that_still_reports_runs_on(self):
        self.report("first", "load")
        with mock.patch.object(scenario, "LONGEST_SILENCE", 0):
            scenario.check_pages_end(self.case)  # Its end got lost.
            self.assertTrue(self.case.check.call_args.args[1])
            with mock.patch.object(scenario.time, "monotonic", return_value=0):
                self.report("first", "state")
                scenario.check_pages_end(self.case)
            self.assertFalse(self.case.check.call_args.args[1])

    def test_every_window_has_to_be_gone_in_time(self):
        times = [40] * scenario.SHORT_ROUNDS
        self.assertTrue(self.passes(scenario.one_page, *times))
        self.assertEqual(self.browser.open_window.call_count, scenario.SHORT_ROUNDS - 1)
        self.assertFalse(self.passes(scenario.one_page, *times[1:], None))
        self.assertTrue(self.passes(scenario.many_pages(100), 499))
        self.assertFalse(self.passes(scenario.many_pages(100), None))
        self.assertFalse(self.passes(scenario.many_pages(300), scenario.LIMIT_MS))


class QuitTests(unittest.TestCase):
    """An app with a page that asks, and what it does after Command-Q and after Cancel."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.site = Site()
        self.addCleanup(self.site.server_close)
        self.addCleanup(self.site.shutdown)
        self.browser = mock.Mock(desktop=fake_desktop(), site=self.site)
        self.browser.running.return_value = 1
        self.shown = [{"id": WINDOW, "layer": 0}]
        self.browser.windows.side_effect = lambda: list(self.shown)
        self.case = scenario.PromptCase(self.browser, evidence.Evidence(Path(directory.name)), "case")
        self.case.look = self.case.save = mock.Mock()
        self.results = {}
        self.case.check = lambda name, passed, detail="": self.results.setdefault(name, bool(passed))
        self.case.wait_sheet = mock.Mock(return_value={"role": "AXSheet"})
        self.case.press = mock.Mock(side_effect=lambda _: time.monotonic())

    def report(self, page, event, **state):
        self.site.receive({"page": page, "event": event, "state": state})

    def after_command_q(self, action):
        known = self.browser.desktop.key.side_effect

        def key(name, modifiers=""):
            known(name, modifiers)
            if (name, modifiers) == ("q", "cmd"):
                action()
        self.browser.desktop.key.side_effect = key

    def ask(self):
        self.report("open-0", "beforeunload")
        self.report(scenario.ASKS, "beforeunload")
        self.shown.append({"id": OTHER, "layer": 0})

    def end(self):
        self.shown.clear()
        self.browser.running.return_value = 0

    def test_the_time_ends_with_the_sheet(self):
        self.after_command_q(self.ask)
        taken = scenario.question_time(self.case)
        self.assertEqual((taken["app"], taken["ended after"], taken["pages told"]), ("asks", None, 2))
        self.assertGreaterEqual(taken["question"], taken["page with the text"])

    def test_an_app_that_ends_has_not_asked(self):
        self.after_command_q(self.end)
        taken = scenario.question_time(self.case)
        self.assertEqual((taken["app"], taken["question"], taken["pages told"]), ("ended", None, 0))
        self.assertIsNotNone(taken["ended after"])

    def test_a_tooltip_is_no_question(self):
        self.after_command_q(lambda: self.shown.append({"id": OTHER, "layer": 101}))
        with mock.patch.object(scenario, "wait_until", side_effect=lambda condition, *_: condition()):
            self.assertEqual(scenario.question_time(self.case)["app"], "does nothing")

    def failed(self, after_quit, count=2, after_cancel=lambda: None, text=scenario.TEXT, in_front=True):
        self.after_command_q(after_quit)

        def open_many(case, others, kind):
            self.assertEqual((others, kind), (count - 1, "/leave.html?wait=20&"))
            for number in range(others):
                self.report(f"open-{number}", "load")

        def press(_):
            pressed = time.monotonic()
            after_cancel()
            return pressed

        self.case.press.side_effect = press
        with mock.patch.multiple(scenario, open_many=open_many, comes_on_screen=lambda *_: in_front,
                                 open_page_that_asks=lambda case: self.report(scenario.ASKS, "load"),
                                 has_text=lambda *_, **__: text, AFTER_CANCEL=0), \
                mock.patch.object(scenario.time, "sleep"):
            scenario.quit_and_cancel(count, 20)(self.case)
        self.browser.stop.assert_called_once_with()
        return [name for name, passed in self.results.items() if not passed]

    def test_a_quit_that_asks_and_is_cancelled_passes(self):
        self.assertEqual(self.failed(self.ask), [])
        self.case.press.assert_called_once_with(scenario.STAY)
        self.assertEqual(len(self.results), 6)

    def test_one_page_is_the_control(self):
        self.assertEqual(self.failed(self.ask, count=1), [])

    def test_an_app_that_is_gone_without_a_question_fails(self):
        self.assertEqual(self.failed(self.end), ["the question comes before the app ends"])
        self.case.press.assert_not_called()

    def test_an_app_that_ends_after_cancel_fails(self):
        self.assertEqual(self.failed(self.ask, after_cancel=self.end), ["the app still runs after Cancel"])

    def test_a_page_that_ends_after_cancel_fails(self):
        self.assertEqual(self.failed(self.ask, after_cancel=lambda: self.report("open-0", "pagehide")),
                         ["no page ends after Cancel"])

    def test_lost_text_fails(self):
        self.assertEqual(self.failed(self.ask, text=""), ["the page that asks has its text"])

    def test_a_page_that_asks_from_behind_fails_and_its_text_is_still_looked_for(self):
        self.assertEqual(self.failed(self.ask, in_front=False), ["the page that asks is in front"])
        self.assertIn("the page that asks has its text", self.results)

    def test_a_sheet_without_the_question_fails(self):
        self.case.wait_sheet.return_value = None
        self.assertEqual(self.failed(self.ask), ["the page with the text asks whether to leave"])

    def test_the_page_that_asks_is_the_last_one_and_in_the_other_space(self):
        def steps(hidden):
            order = mock.Mock()
            order.attach_mock(self.browser.desktop.key, "key")
            self.site.state = lambda page: {"hidden": hidden}
            with mock.patch.multiple(scenario, open_page=order.open_page, write=order.write), \
                    mock.patch.object(scenario.time, "sleep"), \
                    mock.patch.object(scenario, "wait_until", side_effect=lambda condition, *_: condition()):
                scenario.open_page_that_asks(self.case)
            return [call[0] if call[0] != "key" else call.args[0] for call in order.mock_calls]
        self.assertEqual(steps(True), ["[", "open_page", "write", "["])
        with self.assertRaises(BrowserError):
            steps(False)

    def test_pages_that_are_missing_stop_the_case(self):
        with mock.patch.multiple(scenario, open_many=mock.Mock(), open_page_that_asks=mock.Mock()), \
                self.assertRaisesRegex(BrowserError, "0 of 100"):
            scenario.quit_and_cancel(100, 1)(self.case)

    def test_a_question_that_did_not_wait_for_the_other_pages_stops_the_case(self):
        with self.assertRaisesRegex(BrowserError, "only 2 of 300 pages"):
            self.failed(self.ask, count=300)
        self.assertEqual(self.results, {})

    def test_the_other_pages_hear_that_they_are_to_end_and_ask_only_with_text(self):
        page = (PAGES / "leave.html").read_text(encoding="utf-8")
        self.assertIn("const wait = Number(wishes.get('wait'));", page)
        self.assertIn("if (wait) addEventListener('beforeunload', ask);", page)
        self.assertIn("if (draft.value) event.preventDefault();", page)

    def test_the_old_app_is_too_late_with_300_pages(self):
        """0.3.4 ends itself 3.5 seconds after Command-Q. The case needs more than half of its pages to be told."""
        self.assertGreater(300 // 2 * scenario.QUITS[300], 3_500)
        self.assertLess(300 * scenario.QUITS[300], 30_000)  # The most that the new app gives its pages.



class MemoryProbeTests(unittest.TestCase):
    def test_parse_size_mb(self):
        self.assertAlmostEqual(scenario.parse_size_mb("132M"), 132.0)
        self.assertAlmostEqual(scenario.parse_size_mb("45M+"), 45.0)
        self.assertAlmostEqual(scenario.parse_size_mb("2048K-"), 2.0)
        self.assertAlmostEqual(scenario.parse_size_mb("1.5G"), 1536.0)
        self.assertIsNone(scenario.parse_size_mb("N/A"))

    def test_parse_ps_and_classify_processes(self):
        ps_out = """  100     1  51200 102400 /Applications/Shaar.app/Contents/MacOS/Shaar
  101   100  20480  40960 /Applications/Shaar.app/Contents/Frameworks/Shaar Helper (GPU).app/Contents/MacOS/Shaar Helper (GPU) --type=gpu-process
  102   100  10240  20480 /Applications/Shaar.app/Contents/Frameworks/Shaar Helper.app/Contents/MacOS/Shaar Helper --type=utility --utility-sub-type=network.mojom.NetworkService
  103   100  30720  61440 /Applications/Shaar.app/Contents/Frameworks/Shaar Helper (Renderer).app/Contents/MacOS/Shaar Helper (Renderer) --type=renderer
  104     1  15360  30720 /Applications/Shaar.app/Contents/Frameworks/Shaar Helper (Renderer).app/Contents/MacOS/Shaar Helper (Renderer) --type=renderer
  200     1  99999  99999 /usr/sbin/unrelated
"""
        procs = scenario.parse_ps_processes(ps_out, 100)
        self.assertEqual([(p["pid"], p["kind"]) for p in procs], [
            (100, "main"),
            (101, "gpu"),
            (102, "network"),
            (103, "renderer"),
            (104, "renderer"),
        ])

    def test_parse_top_vm_stat_and_swap(self):
        top_out = """PhysMem: 14G used (3372M wired, 770M compressor), 9622M unused.

PID    MEM   CMPRS
100    132M  97M
101    10M+  5120K-
"""
        per_pid, phys = scenario.parse_top_memory(top_out)
        self.assertEqual(phys, "14G used (3372M wired, 770M compressor), 9622M unused.")
        self.assertEqual(per_pid[100], (132.0, 97.0))
        self.assertEqual(per_pid[101], (10.0, 5.0))

        vm_out = """Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                                   64.
Pages wired down:                             128.
Pages stored in compressor:                   256.
Pages occupied by compressor:                 64.
Pageouts:                                     1234.
Swapouts:                                     5678.
"""
        vm = scenario.parse_vm_stat(vm_out)
        self.assertEqual(vm["free_mb"], 1.0)
        self.assertEqual(vm["wired_mb"], 2.0)
        self.assertEqual(vm["stored_in_compressor_mb"], 4.0)
        self.assertEqual(vm["occupied_by_compressor_mb"], 1.0)
        self.assertEqual(vm["pageouts"], 1234)
        self.assertEqual(vm["swapouts"], 5678)

        swap = scenario.parse_swapusage("vm.swapusage: total = 5120.00M  used = 3446.31M  free = 1673.69M  (encrypted)")
        self.assertEqual(swap, {"total_mb": 5120.0, "used_mb": 3446.3, "free_mb": 1673.7})

if __name__ == "__main__":
    unittest.main()
