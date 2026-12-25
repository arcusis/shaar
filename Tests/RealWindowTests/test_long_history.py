# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the real-window tests write a long history and read the closed tabs. The app itself runs only in CI."""

from contextlib import closing
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from browser import BrowserError
import history_view
from scenarios import long_history


# The fields that matter here, as the engine creates them.
TABLES = """
CREATE TABLE urls(id INTEGER PRIMARY KEY AUTOINCREMENT, url LONGVARCHAR, title LONGVARCHAR,
  visit_count INTEGER DEFAULT 0 NOT NULL, typed_count INTEGER DEFAULT 0 NOT NULL, last_visit_time INTEGER NOT NULL,
  hidden INTEGER DEFAULT 0 NOT NULL);
CREATE TABLE visits(id INTEGER PRIMARY KEY AUTOINCREMENT, url INTEGER NOT NULL, visit_time INTEGER NOT NULL,
  from_visit INTEGER, transition INTEGER DEFAULT 0 NOT NULL, visit_duration INTEGER DEFAULT 0 NOT NULL, app_id TEXT);
"""
TYPED = 0x30000001


class LongHistoryTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)

    def profile(self, name, *pages):
        path = self.folder / "Chromium" / name / "History"
        path.parent.mkdir(parents=True)
        with closing(sqlite3.connect(path)) as database, database:
            database.executescript(TABLES)
            for number, page in enumerate(pages, 1):
                database.execute("INSERT INTO urls VALUES (?, ?, ?, 1, 1, 9, 0)",
                                 (number, f"http://127.0.0.1/titled.html?name={page}", f"Page {page}"))
                database.execute("INSERT INTO visits VALUES (?, ?, 9, 4, ?, 7, NULL)", (number, number, TYPED))
        return path

    def test_the_visits_go_to_the_profile_that_opened_the_page(self):
        self.profile("Profile a", "ibis")
        used = self.profile("Profile b", "heron")
        self.assertEqual(long_history.history_database(self.folder, "heron"), used)
        with self.assertRaises(BrowserError):
            long_history.history_database(self.folder, "kite")

    def test_the_old_page_is_the_oldest_of_more_pages_than_the_library_loads(self):
        path, now = self.profile("Profile a", "heron"), 1_800_000_000
        long_history.add_visits(path, "heron", long_history.long_history("http://127.0.0.1", now))
        with closing(sqlite3.connect(path)) as database:
            rows = database.execute(
                "SELECT urls.title, visit_time, last_visit_time, transition, from_visit FROM urls "
                "JOIN visits ON visits.url = urls.id WHERE urls.id > 1 ORDER BY visit_time").fetchall()
        self.assertEqual(len(rows), long_history.FILLERS + 1)
        self.assertGreater(len(rows), long_history.EVERY_LOAD[-1])
        self.assertEqual(rows[0][0], "Page bittern")
        self.assertTrue(all(row[1] == row[2] and row[3:] == (TYPED, 0) for row in rows))
        oldest = long_history.chromium_time(now - 90 * long_history.DAY)
        self.assertGreater(rows[0][1], oldest)  # The engine deletes what is older.

    def test_the_count_can_have_a_separator(self):
        for text, count in (("History 500 recent pages", 500), ("5,000 recent pages Refresh", 5000),
                            ("No matches", None)):
            with self.subTest(text=text):
                self.assertEqual(long_history.page_count(text), count)

    def test_the_kept_tabs_are_read_by_name(self):
        browser = mock.Mock()
        browser.data_directories.return_value = [self.folder]
        self.assertIsNone(long_history.kept_tabs(browser))
        with closing(sqlite3.connect(self.folder / "closed-tabs.sqlite")) as database, database:
            database.execute("CREATE TABLE closed_tabs (id TEXT PRIMARY KEY, content BLOB NOT NULL)")
            self.assertEqual(long_history.kept_tabs(browser), [])
            for number, address in enumerate(("http://127.0.0.1/titled.html?name=ibis", "about:blank")):
                content = json.dumps({"tab": {"url": address}}).encode()
                database.execute("INSERT INTO closed_tabs VALUES (?, ?)", (str(number), content))
        self.assertEqual(long_history.kept_tabs(browser), ["about:blank", "ibis"])

    def test_loading_stops_at_an_error(self):
        said = iter(["500 recent pages", "1000 recent pages", "1000 recent pages",
                     *[f"1000 recent pages {long_history.LOAD_FAILED}"] * 4])
        last = []
        case = mock.MagicMock()
        case.browser.element.return_value = {"frame": {"x": 0, "y": 0, "width": 2, "height": 2}}

        def library(_):
            last[:] = [next(said, last[0] if last else "")]
            return last[0]

        with (mock.patch.object(long_history, "library", library), mock.patch.object(long_history.time, "sleep"),
              mock.patch.object(long_history, "wait_until", lambda condition, *_: any(condition() for _ in range(3)))):
            self.assertEqual(long_history.load_everything(case)[:2], [500, 1000])
        self.assertLessEqual(case.desktop.click.call_count, 2)

    def test_the_page_is_scrolled_until_nothing_older_comes(self):
        for loads, listed in ((3, [f"Page {long_history.OLD}"]), (9, ["Filler 4"])):
            with self.subTest(scrolls_that_load_something=4, loads_that_it_takes=loads):
                shown = [["Filler 0"]]
                desktop = mock.Mock()

                def scroll(*_):
                    number = desktop.scroll.call_count
                    if number <= 4:
                        shown.append([f"Page {long_history.OLD}" if number == loads else f"Filler {number}"])

                desktop.scroll.side_effect = scroll
                frame = {"frame": {"x": 0, "y": 0, "width": 800, "height": 600}}
                with (mock.patch.object(history_view, "titles", lambda _: shown[-1]),
                      mock.patch.object(history_view, "opened", lambda _: frame),
                      mock.patch.object(history_view, "wait_until", lambda condition, *_: condition())):
                    found = history_view.scroll_to(mock.Mock(desktop=desktop), f"Page {long_history.OLD}")
                self.assertEqual((found, desktop.scroll.call_count), (listed, min(loads, 5)))
                self.assertEqual(desktop.scroll.call_args.args, (400, 450, -20_000))

    def test_the_hebrew_texts_are_those_of_the_app(self):
        def catalog(name):
            path = ROOT / f"Sources/BrowserCore/Resources/{name}.xcstrings"
            return json.loads(path.read_text(encoding="utf-8"))["strings"]

        for name, texts in (("Settings", long_history.SENTENCE), ("Settings", long_history.CLEAR), ("Settings", long_history.EVERYTHING),
                            ("Settings", long_history.CLEARED), ("Panels", long_history.NOTHING_CLOSED)):
            with self.subTest(text=texts["en"]):
                entry = catalog(name)[texts["en"]]["localizations"]["he"]["stringUnit"]
                self.assertEqual(texts["he"], entry["value"])


if __name__ == "__main__":
    unittest.main()
