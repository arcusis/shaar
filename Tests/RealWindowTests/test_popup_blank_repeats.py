# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The repeated popup check, driven against a faked screen. The app itself runs only in CI."""

import contextlib
import io
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[2] / "scripts/real_window"
sys.path.insert(0, str(SCRIPTS))
import browser
import desktop
import evidence
from scenarios import popup_blank_repeats as repeats


PID = 7
OPENER_FRAME = {"x": 0, "y": 31, "width": 1024, "height": 677}
POPUP_FRAME = {"x": 140, "y": 160, "width": 376, "height": 448}
ORANGE, BLUE, WHITE = [224, 96, 16], [16, 96, 224], [255, 255, 255]


class Clock:
    """Time that passes only when the code under test sleeps."""

    def __init__(self):
        self.now = 100.0

    def monotonic(self):
        self.now += 0.001
        return self.now

    def sleep(self, seconds):
        self.now += seconds


class FakeMac:
    """A desktop and a test site in one: windows front to back, each with its tabs, the last one selected."""

    def __init__(self, clock):
        self.clock, self.stack, self.reports, self.closed = clock, [], [], []
        self.origin = "http://127.0.0.1:9999"
        self.next_id = 10
        self.blank_pages = set()
        self.window_delay = 0
        self.can_raise = True

    def add_window(self, page, frame):
        self.next_id += 1
        self.stack.insert(0, {"id": self.next_id, "pid": PID, "layer": 0, "alpha": 1, "frame": dict(frame),
                              "tabs": [page], "address_panel": False,
                              "shown_at": self.clock.now + (self.window_delay if frame == POPUP_FRAME else 0)})
        self.report(page, "load")

    # Desktop

    def windows(self, pid):
        return [item for item in self.stack if self.clock.now >= item["shown_at"]]

    def call(self, name, pid):
        assert name == "keyboard-window"
        return {"frame": self.stack[0]["frame"]} if self.stack else {}

    def session(self):
        return {"frontmostPID": PID}

    def screen(self):
        return {"width": 1024, "height": 768}

    def assert_no_modifiers(self, when):
        pass

    def screenshot(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"png")

    def pixels(self, image, points):
        return [WHITE, WHITE] if self.stack[0]["tabs"][-1] in self.blank_pages else [BLUE, ORANGE]

    def raise_window(self, pid, frame):
        found = next((item for item in reversed(self.stack) if item["frame"] == frame), None)
        if found and self.can_raise:
            self.to_front(found)
        return bool(found and self.can_raise)

    def to_front(self, window):
        self.stack.remove(window)
        self.stack.insert(0, window)

    def press(self, x, y):
        """A press reaches the topmost window there. On a small title bar it opens the address panel."""
        hit = next((item for item in self.stack if self.contains(item["frame"], x, y)), None)
        if hit:
            self.to_front(hit)
            frame = hit["frame"]
            if frame["width"] < 600 and y < frame["y"] + 40 and x > frame["x"] + 84:
                hit["address_panel"] = True
        return hit

    @staticmethod
    def contains(frame, x, y):
        return frame["x"] <= x < frame["x"] + frame["width"] and frame["y"] <= y < frame["y"] + frame["height"]

    def click(self, x, y, count=1):
        self.press(x, y)

    def drag(self, start, target):
        hit = self.press(*start)
        hit["frame"]["x"] += target[0] - start[0]
        hit["frame"]["y"] += target[1] - start[1]

    def key(self, name, modifiers=""):
        """Command-W closes the selected tab of the front window. The app ignores it under an address panel."""
        assert (name, modifiers) == ("w", "cmd")
        if not self.stack or self.stack[0]["address_panel"]:
            return
        page = self.stack[0]["tabs"][-1]
        self.report(page, "pagehide")
        self.closed.append(self.stack[0]["tabs"].pop())
        if not self.stack[0]["tabs"]:
            self.stack.pop(0)

    # Site

    def hidden(self, page):
        for item in self.stack:
            if item["tabs"][-1] == page:
                return page in self.blank_pages
            if item["frame"] == OPENER_FRAME:
                return True
        return True

    def report(self, page, event):
        now = self.clock.monotonic()
        hidden = event != "load" and self.hidden(page)
        self.reports.append({"page": page, "event": event, "state": {"hidden": hidden}, "at": now, "received": now})

    def state(self, page, timeout=5):
        if not any(page in item["tabs"] for item in self.stack):
            self.clock.sleep(timeout)
            return None
        self.report(page, "state")
        return self.reports[-1]["state"]

    def events(self, page, event=None, since=0):
        if event is None:
            self.state(page, 0)
        return [item for item in self.reports if item["page"] == page and item["received"] >= since
                and event in (None, item["event"])]

    def wait(self, page, event, since=0, timeout=10):
        found = self.events(page, event, since)
        if not found:
            self.clock.sleep(timeout)
        return found[0] if found else None


class FakeApp(browser.Browser):
    """The real window handling over the faked desktop. Only starting, typing and page clicks are replaced."""

    def __init__(self, mac):
        self.desktop = self.site = self.mac = mac
        self.pid, self.window_id, self.ignored_clicks = PID, None, []
        self.starts, self.clicks = 0, 0
        self.before_click = lambda number: None

    def running(self):
        return PID

    def quit(self, require_frontmost=True):
        self.mac.stack.clear()
        return True

    def reset_profile(self):
        self.starts += 1

    def launch(self):
        pass

    def skip_first_run(self):
        pass

    def open(self, path, page, shortcut="t"):
        self.mac.add_window(page, OPENER_FRAME)

    def enter_address(self, url, shortcut="t", verify=True):
        page = url.split("name=")[1]
        self.mac.stack[0]["tabs"].append(page)
        self.mac.report(page, "load")

    def click_page(self, page, name, host=None):
        self.clicks += 1
        self.before_click(self.clicks)
        opener = next((item for item in self.mac.stack if item["tabs"][-1] == page), None)
        if not opener:
            raise browser.BrowserError(f"{page} does not show {name} under the mouse")
        self.mac.to_front(opener)
        started = self.mac.clock.monotonic()
        self.mac.add_window(f"{name}-popup", POPUP_FRAME)
        return started


class PopupRoundsTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.evidence = evidence.Evidence(Path(directory.name))
        clock = Clock()
        self.mac = FakeMac(clock)
        self.app = FakeApp(self.mac)
        for name, replacement in (("time.sleep", clock.sleep), ("time.monotonic", clock.monotonic)):
            patcher = mock.patch(name, replacement)
            patcher.start()
            self.addCleanup(patcher.stop)

    def run_mode(self, rounds=5):
        with contextlib.redirect_stdout(io.StringIO()):
            return repeats.run_mode(self.app, self.evidence, "placed", "placed", "placed-popup", rounds, False)

    def statuses(self):
        return [item.status for item in self.evidence.checks]

    def test_good_popups_pass_and_only_popups_are_closed(self):
        summary = self.run_mode()
        self.assertEqual(summary["passed"], 5)
        self.assertEqual(self.mac.closed, ["placed-popup"] * 5)
        self.assertEqual(self.app.starts, 1)
        self.assertEqual(self.statuses(), [evidence.PASS, evidence.PASS])

    def test_a_window_that_comes_after_its_page_is_measured_and_passes(self):
        self.mac.window_delay = 0.8
        summary = self.run_mode()
        self.assertEqual((summary["passed"], summary["late_window_rounds"]), (5, 0))
        self.assertAlmostEqual(summary["window_after_click_s"]["max"], 0.8, delta=0.15)

    def test_a_window_that_comes_too_late_fails_although_it_is_drawn_in_the_end(self):
        self.mac.window_delay = repeats.WINDOW_LIMIT + 0.5
        summary = self.run_mode(rounds=1)
        self.assertIn("window late", summary["failures"][0]["failed_because"])
        self.assertTrue(summary["failures"][0]["samples"][-1]["drawn"])
        self.assertEqual(self.statuses(), [evidence.PASS, evidence.FAIL])

    def test_a_late_window_that_is_blank_still_fails(self):
        self.mac.window_delay = 0.8
        self.mac.blank_pages.add("placed-popup")
        summary = self.run_mode()
        self.assertEqual((summary["failed"], summary["white_rounds"], summary["late_window_rounds"]), (5, 5, 0))

    def test_a_window_that_goes_away_again_fails(self):
        seen = self.mac.windows

        def gone_after_a_second(pid):
            return [item for item in seen(pid) if item["frame"] != POPUP_FRAME
                    or self.mac.clock.now < item["shown_at"] + 1]

        self.mac.windows = gone_after_a_second
        self.assertIn("not drawn", self.run_mode(rounds=1)["failures"][0]["failed_because"])

    def test_blank_popups_fail_every_round_and_the_probes_leave_the_opener_open(self):
        self.mac.blank_pages.add("placed-popup")
        summary = self.run_mode()
        self.assertEqual((summary["failed"], summary["passed"], summary["not_run"]), (5, 0, 0))
        self.assertEqual((summary["hidden_rounds"], summary["white_rounds"]), (5, 5))
        self.assertNotIn("windows", self.mac.closed)
        self.assertEqual(self.app.starts, 1)
        probes = summary["failures"][0]["recovery"]["probes"]
        self.assertEqual(list(probes), ["click_popup", "move_popup", "switch_opener_tab"])
        self.assertIsNone(summary["failures"][0]["recovery"]["error"])
        self.assertEqual(self.statuses(), [evidence.PASS, evidence.FAIL])

    def test_a_lost_opener_is_opened_again_and_recorded(self):
        self.app.before_click = lambda number: self.mac.stack.clear() if number == 2 else None
        summary = self.run_mode()
        self.assertEqual((summary["passed"], summary["failed"], summary["not_run"]), (4, 0, 1))
        self.assertEqual([item["round"] for item in summary["reopened_details"]], [1, 3])
        self.assertEqual([item["round"] for item in summary["not_run_details"]], [2])
        self.assertEqual(self.statuses(), [evidence.FAIL, evidence.NOT_TESTED])

    def test_an_opener_that_closes_between_rounds_costs_no_round(self):
        real_close = self.app.close_window

        def close_everything_once(window_id):
            closed = real_close(window_id)
            self.app.close_window = real_close
            self.mac.stack.clear()
            return closed

        self.app.close_window = close_everything_once
        summary = self.run_mode()
        self.assertEqual((summary["passed"], summary["not_run"]), (5, 0))
        self.assertEqual([item["reason"] for item in summary["reopened_details"]],
                         ["the mode starts", "the opener window is gone"])

    def test_a_round_that_did_not_run_gives_the_next_one_a_new_start(self):
        def refuse_second_click(number):
            if number == 2:
                raise browser.BrowserError("windows does not show placed under the mouse")

        self.app.before_click = refuse_second_click
        summary = self.run_mode()
        self.assertEqual((summary["passed"], summary["not_run"], self.app.starts), (4, 1, 2))

    def test_a_failure_stays_a_failure_when_another_round_did_not_run(self):
        self.mac.blank_pages.add("placed-popup")
        self.app.before_click = lambda number: self.mac.stack.clear() if number == 2 else None
        self.assertEqual(self.run_mode()["not_run"], 1)
        self.assertEqual(self.statuses(), [evidence.FAIL, evidence.FAIL])

    def test_an_opener_that_never_works_is_not_run_and_never_blank_or_passed(self):
        self.app.before_click = lambda number: self.mac.stack.clear()
        summary = self.run_mode()
        self.assertEqual((summary["passed"], summary["failed"], summary["not_run"]), (0, 0, 5))
        self.assertEqual((summary["white_rounds"], summary["hidden_rounds"]), (0, 0))
        self.assertEqual(self.app.clicks, repeats.MAX_NOT_RUN_IN_A_ROW)

    def test_a_probe_that_breaks_does_not_replace_the_failure(self):
        self.mac.blank_pages.add("placed-popup")
        self.app.enter_address = mock.Mock(side_effect=browser.BrowserError("The address field did not open"))
        summary = self.run_mode(rounds=2)
        self.assertEqual((summary["failed"], summary["not_run"]), (2, 0))
        self.assertIn("address field", summary["failures"][0]["recovery"]["error"])
        self.assertEqual(self.app.starts, 2)

    def test_a_popup_that_stays_open_fails_and_the_next_round_starts_clean(self):
        real_close = self.app.close_window
        self.app.close_window = mock.Mock(side_effect=[False])
        self.app.before_click = lambda number: setattr(self.app, "close_window", real_close) if number == 2 else None
        summary = self.run_mode(rounds=2)
        self.assertEqual(summary["failures"][0]["failed_because"], ["did not close"])
        self.assertEqual((summary["passed"], summary["not_closed_rounds"], self.app.starts), (1, 1, 2))


class WindowTargetTests(unittest.TestCase):
    def setUp(self):
        self.mac = FakeMac(Clock())
        self.app = FakeApp(self.mac)
        self.mac.add_window("placed-popup", POPUP_FRAME)
        self.mac.add_window("windows", OPENER_FRAME)
        self.opener, self.popup = (item["id"] for item in self.mac.stack)
        for name in ("sleep", "monotonic"):
            patcher = mock.patch(f"time.{name}", getattr(self.mac.clock, name))
            patcher.start()
            self.addCleanup(patcher.stop)

    def test_a_covered_popup_is_brought_forward_before_it_is_closed(self):
        self.assertTrue(self.app.close_window(self.popup))
        self.assertEqual(self.mac.closed, ["placed-popup"])

    def test_the_right_one_of_several_windows_of_the_same_size_comes_forward(self):
        self.mac.add_window("second", OPENER_FRAME)
        self.mac.add_window("third", OPENER_FRAME)
        for window in [item["id"] for item in self.mac.stack]:
            with self.subTest(window=window):
                self.assertTrue(self.app.bring_window_forward(window))
                self.assertEqual(self.mac.stack[0]["id"], window)

    def test_no_key_is_pressed_when_the_target_does_not_come_to_the_front(self):
        self.mac.can_raise = False
        self.assertFalse(self.app.close_window(self.popup))
        self.assertEqual(self.mac.closed, [])

    def test_no_key_is_pressed_when_the_keyboard_is_elsewhere(self):
        with mock.patch.object(self.mac, "call", return_value={"frame": POPUP_FRAME}):
            self.assertFalse(self.app.close_window(self.opener))
        self.assertEqual(self.mac.closed, [])

    def test_no_key_is_pressed_without_a_popup(self):
        self.mac.stack.pop()
        self.assertTrue(repeats.close_popup(self.app, "placed-popup", {self.opener}))
        self.assertEqual(self.mac.closed, [])

    def test_a_probe_tab_is_closed_only_while_it_is_the_selected_tab(self):
        self.assertFalse(repeats.close_probe_tab(self.app, self.opener, "opener-probe"))
        self.assertEqual(self.mac.closed, [])


class PopupJudgementTests(unittest.TestCase):
    @staticmethod
    def report(event, hidden, at=0.0):
        return {"event": event, "state": {"hidden": hidden}, "at": at, "received": at}

    def test_a_popup_that_loads_visible_and_then_hides_is_counted(self):
        events = [self.report("load", False, 1), self.report("visibilitychange", True, 2), self.report("state", True, 3)]
        self.assertEqual(repeats.hidden_after_visible(events), [events[1]])

    def test_a_popup_that_loads_hidden_and_then_shows_is_not_counted(self):
        events = [self.report("load", True, 1), self.report("visibilitychange", False, 2), self.report("state", False, 3)]
        self.assertEqual(repeats.hidden_after_visible(events), [])
        self.assertTrue(repeats.ever_visible(events))
        self.assertFalse(repeats.ever_visible(events[:1]))

    def test_reports_that_overtake_each_other_are_read_in_page_order(self):
        events = [self.report("visibilitychange", False, 2), self.report("load", True, 1)]
        self.assertEqual(repeats.hidden_after_visible(events), [])
        self.assertEqual(repeats.latest_visibility(events), "visible")

    def test_a_popup_with_only_its_background_is_not_drawn(self):
        mac = mock.Mock()
        app = mock.Mock(desktop=mac, site=mac)
        app.windows.return_value = [{"id": 20, "layer": 0, "frame": POPUP_FRAME}]
        mac.events.return_value = [self.report("load", False)]
        for pixels, drawn, white in (([BLUE, ORANGE], True, False), ([ORANGE, ORANGE], False, False),
                                     ([WHITE, WHITE], False, True)):
            with self.subTest(pixels=pixels):
                mac.pixels.return_value = pixels
                state = repeats.capture_popup_state(app, "placed-popup", 20, 0.0, Path("shot.png"))
                self.assertEqual((state["drawn"], state["white"]), (drawn, white))

    def test_the_mode_table_and_geometry(self):
        counts = {name: rounds for name, _, _, rounds, _ in repeats.MODE_SPECS}
        self.assertEqual(counts, {"position_over_opener": 25, "position_beside_opener": 25, "size": 50})
        self.assertEqual(repeats.SAMPLE_TIMES, (0.5, 2.0, 4.0))
        self.assertTrue(desktop.overlap(OPENER_FRAME, POPUP_FRAME))
        self.assertFalse(desktop.overlap({**OPENER_FRAME, "width": 130}, POPUP_FRAME))

    def test_the_popup_is_dragged_beside_its_address_field(self):
        x, y = repeats.titlebar_drag_point(POPUP_FRAME)
        self.assertTrue(POPUP_FRAME["x"] + 70 < x < POPUP_FRAME["x"] + 84)
        self.assertLess(y, POPUP_FRAME["y"] + 28)


if __name__ == "__main__":
    unittest.main()
