# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Unit checks for the floating Find capsule mouse-click scenario."""

from pathlib import Path
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import floating_find_mouse


class FloatingFindMouseTests(unittest.TestCase):
    def test_visible_button_matches_only_visible_ax_buttons(self):
        nodes = [
            {"role": "AXStaticText", "label": "Next match", "frame": {"x": 10, "y": 10, "width": 20, "height": 20}},
            {"role": "AXButton", "label": "Next match", "frame": {"x": 10, "y": 10, "width": 0, "height": 20}},
            {"role": "AXButton", "label": "Next match", "frame": {"x": 100, "y": 20, "width": 26, "height": 26}},
        ]
        with mock.patch.object(floating_find_mouse, "app_nodes", return_value=nodes):
            found = floating_find_mouse.visible_button(mock.Mock(), "Next match")
        self.assertEqual(found, nodes[2])

    def test_match_status_accepts_accessibility_label_or_compact_slash_text(self):
        case = mock.Mock()
        case.browser.element.side_effect = lambda text: {"value": text} if text == "2 / 3" else None
        self.assertEqual(floating_find_mouse.match_status(case, 2, 3), {"value": "2 / 3"})

    def test_page_clicks_filters_only_pointer_and_trap_events_across_pages(self):
        case = mock.Mock()
        case.site.events.side_effect = lambda page, since=0: (
            [{"event": "state", "data": {}}, {"event": "mousedown", "data": {"target": "underneath"}}]
            if page == "pane-one" else [{"event": "underneath", "data": {}}]
        )
        leaked = floating_find_mouse.page_clicks(case, 1.0, ("pane-one", "pane-two"))
        self.assertEqual([(item["page"], item["event"]) for item in leaked],
                         [("pane-one", "mousedown"), ("pane-two", "underneath")])

    def test_latest_selected_paragraph_returns_last_non_empty_match(self):
        case = mock.Mock()
        case.site.events.return_value = [
            {"event": "selection", "data": {"paragraph": "match-1"}},
            {"event": "selection", "data": {"paragraph": ""}},
            {"event": "selection", "data": {"paragraph": "match-2"}},
        ]
        self.assertEqual(floating_find_mouse.latest_selected_paragraph(case, "find-mouse", 1.0), "match-2")

    def test_counted_find_clicks_drive_next_previous_and_close_with_mouse_only(self):
        case = mock.Mock()
        case.site.events.return_value = []
        state = {"open": True, "active": 1}

        buttons = {
            "Next match": {"role": "AXButton", "label": "Next match", "frame": {"x": 200, "y": 20, "width": 26, "height": 26}},
            "Previous match": {"role": "AXButton", "label": "Previous match", "frame": {"x": 170, "y": 20, "width": 26, "height": 26}},
            "Done": {"role": "AXButton", "label": "Done", "frame": {"x": 230, "y": 20, "width": 26, "height": 26}},
        }

        def fake_element(text):
            if text == floating_find_mouse.QUERY_FIELD:
                return {"identifier": text} if state["open"] else None
            if state["open"] and text == f"{state['active']} of 3":
                return {"label": text}
            return None

        def fake_click(x, y):
            if x == 213.0:
                state["active"] = 2
            elif x == 183.0:
                state["active"] = 1
            elif x == 243.0:
                state["open"] = False

        case.browser.element.side_effect = fake_element
        case.desktop.click.side_effect = fake_click
        with (mock.patch.object(floating_find_mouse, "app_nodes", return_value=list(buttons.values())),
              mock.patch.object(floating_find_mouse.time, "sleep")):
            floating_find_mouse.exercise_counted_find_clicks(
                case, "split-left", pane_frame={"x": 0, "y": 0, "width": 400, "height": 600}
            )

        self.assertEqual(case.desktop.click.call_args_list, [
            mock.call(213.0, 33.0),
            mock.call(183.0, 33.0),
            mock.call(243.0, 33.0),
        ])
        self.assertEqual(case.check.call_count, 8)
        self.assertTrue(all(call.args[1] for call in case.check.call_args_list))


if __name__ == "__main__":
    unittest.main()
