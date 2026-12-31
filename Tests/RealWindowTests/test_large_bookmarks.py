# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Unit tests for the 50,000 bookmarks real-window scenario (#4347, #4509)."""

from __future__ import annotations

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
import evidence
from scenarios import large_bookmarks as scenario
from scenarios.save_and_open import BookmarksReader, bookmarks_html
import steps


class LargeBookmarksGenerationTests(unittest.TestCase):
    def test_generates_exactly_fifty_thousand_bookmarks_in_nested_folders(self):
        entries = scenario.generate_bookmarks()
        self.assertEqual(scenario.count_bookmarks(entries), 50_000)
        folders = [entry for entry in entries if entry[2] is None]
        self.assertEqual(len(folders), 550)
        self.assertEqual(entries[0][:3], (0, "Folder 01", None))
        self.assertEqual(entries[1][:3], (1, "Sub 01-01", None))
        self.assertEqual(entries[2][:3], (2, "Bookmark 00001", "https://b.example/00001"))
        self.assertEqual(entries[-1][:3], (2, "Bookmark 50000", "https://b.example/50000"))

    def test_fifty_thousand_bookmarks_round_trip_through_netscape_html(self):
        entries = scenario.generate_bookmarks()
        html = bookmarks_html(entries)
        parsed = BookmarksReader(html).entries
        self.assertEqual(len(parsed), len(entries))
        self.assertEqual(scenario.count_bookmarks(parsed), 50_000)
        self.assertEqual(parsed, entries)

    def test_edited_bookmark_replaces_only_target_and_preserves_order(self):
        entries = scenario.generate_bookmarks(top_folders=2, subfolders=2, per_folder=3)
        edited = scenario.with_edited_bookmark(entries, old_title="Bookmark 00007", new_title="Bookmark 00007 Edited")
        self.assertEqual(scenario.count_bookmarks(edited), scenario.count_bookmarks(entries))
        diffs = [(a, b) for a, b in zip(entries, edited) if a != b]
        self.assertEqual(len(diffs), 1)
        self.assertEqual(diffs[0][0][1], "Bookmark 00007")
        self.assertEqual(diffs[0][1][1], "Bookmark 00007 Edited")
        # Structural comparison catches missing or reordered entries.
        self.assertNotEqual(scenario.structural_entries(edited), scenario.structural_entries(entries))
        swapped = list(edited)
        swapped[2], swapped[3] = swapped[3], swapped[2]
        self.assertNotEqual(scenario.structural_entries(swapped), scenario.structural_entries(edited))

    def test_rows_in_order_and_count_phrases(self):
        self.assertEqual(scenario.bookmark_count_phrases(50_000), ("50,000 bookmarks", "50000 bookmarks"))
        self.assertTrue(scenario.rows_in_order(
            ["Done", "Bookmarks Bar", "Other Bookmarks", "Folder 01", "Sub 01-01", "Bookmark 00001, https://b.example/00001"],
            ["Folder 01", "Sub 01-01", "Bookmark 00001"],
        ))
        self.assertFalse(scenario.rows_in_order(
            ["Folder 01", "Bookmark 00001", "Sub 01-01"],
            ["Folder 01", "Sub 01-01", "Bookmark 00001"],
        ))


class LargeBookmarksInteractionTests(unittest.TestCase):
    def make_case(self, desktop: mock.MagicMock) -> tuple[steps.Case, evidence.Evidence]:
        tmpdir = tempfile.TemporaryDirectory()
        self.addCleanup(tmpdir.cleanup)
        ev = evidence.Evidence(Path(tmpdir.name) / "evidence")
        browser = mock.MagicMock(pid=202, desktop=desktop)
        browser.running.return_value = 202
        return steps.Case(browser, ev, "fifty thousand bookmarks in nested folders"), ev

    def test_search_passes_when_results_stay_visible_while_typing(self):
        # First poll after prefix -> 10 matching rows; next poll after suffix -> still has rows, then narrows.
        snapshots = [
            {"role": "AXSheet", "children": [
                {"role": "AXButton", "label": f"Bookmark 3742{i}"},
                {"role": "AXButton", "label": scenario.TARGET_TITLE},
            ]} for i in (0, 1)
        ] + [
            {"role": "AXSheet", "children": [
                {"role": "AXButton", "label": scenario.TARGET_TITLE},
            ]}
        ]
        index = {"n": 0}

        def sheet(_pid):
            current = snapshots[min(index["n"], len(snapshots) - 1)]
            index["n"] += 1
            return current

        desktop = mock.MagicMock()
        desktop.windows.return_value = []
        desktop.sheet.side_effect = sheet
        desktop.tree.return_value = {"children": []}
        case, _ = self.make_case(desktop)

        with mock.patch.object(scenario, "press", return_value=None), \
                mock.patch.object(scenario.time, "sleep", return_value=None):
            elapsed, ok, matched = scenario.search_while_keeping_results(case)

        self.assertGreaterEqual(elapsed, 0.0)
        self.assertTrue(ok)
        self.assertEqual(matched, [scenario.TARGET_TITLE])

    def test_search_fails_when_results_flash_empty_while_typing(self):
        snapshots = [
            {"role": "AXSheet", "children": [{"role": "AXButton", "label": scenario.TARGET_TITLE}]},
            {"role": "AXSheet", "children": [{"role": "AXStaticText", "value": "No matches"}]},
            {"role": "AXSheet", "children": [{"role": "AXButton", "label": scenario.TARGET_TITLE}]},
        ]
        index = {"n": 0}

        def sheet(_pid):
            current = snapshots[min(index["n"], len(snapshots) - 1)]
            index["n"] += 1
            return current

        desktop = mock.MagicMock()
        desktop.windows.return_value = []
        desktop.sheet.side_effect = sheet
        desktop.tree.return_value = {"children": []}
        case, _ = self.make_case(desktop)

        with mock.patch.object(scenario, "press", return_value=None), \
                mock.patch.object(scenario.time, "sleep", return_value=None):
            _, ok, _ = scenario.search_while_keeping_results(case)

        self.assertFalse(ok)

    def test_edit_target_bookmark_updates_title_and_records_time(self):
        state = {"menu": False, "editor": False, "title": scenario.TARGET_TITLE}
        frame = {"x": 20, "y": 20, "width": 160, "height": 24}

        def sheet(_pid):
            return {"role": "AXSheet", "children": [{"role": "AXButton", "label": state["title"], "frame": frame}]}

        def tree(_pid):
            children = []
            if state["menu"]:
                children.append({"role": "AXMenuItem", "title": "Edit\u2026", "frame": frame})
            if state["editor"]:
                children.append({"role": "AXTextField", "label": "Name", "frame": frame})
            return {"children": [{"role": "AXWindow", "children": children}]}

        desktop = mock.MagicMock()
        desktop.windows.return_value = []
        desktop.sheet.side_effect = sheet
        desktop.tree.side_effect = tree
        desktop.right_click.side_effect = lambda _x, _y: state.update(menu=True)
        desktop.click.side_effect = lambda _x, _y: state.update(menu=False, editor=True) if state["menu"] else None
        desktop.type.side_effect = lambda text: state.update(title=text) or text
        case, _ = self.make_case(desktop)

        with mock.patch.object(scenario, "press", return_value=None), \
                mock.patch.object(scenario.time, "sleep", return_value=None):
            elapsed, updated = scenario.edit_target_bookmark(case)

        self.assertGreaterEqual(elapsed, 0.0)
        self.assertTrue(updated)
        self.assertEqual(state["title"], scenario.EDITED_TITLE)


if __name__ == "__main__":
    unittest.main()
