# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import importlib.util
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import Mock, call, patch


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "engine_fixture", ROOT / "scripts/engine_fixture.py")
FIXTURE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(FIXTURE)


class EngineFixtureSelectionTests(unittest.TestCase):
    def test_library_and_store_probes_have_independent_modes(self):
        library = FIXTURE.argument_parser().parse_args(["--library-only"])
        bitwarden = FIXTURE.argument_parser().parse_args(["--bitwarden-only"])
        self.assertTrue(library.library_only)
        self.assertTrue(bitwarden.bitwarden_only)

    def test_selected_modes_reach_the_matching_verification_entrypoint(self):
        shared = dict(
            onboarding_control=False, abrupt=False, saved_tab_capacity=False)
        library = FIXTURE.build_engine_probe_arguments(
            Path("/tmp/ShaarVerification"), Path("/tmp/probe"), "http://127.0.0.1:1234/account",
            "initial", include_bitwarden=False, library_only=True, **shared)
        self.assertIn("--probe-library-only", library)
        self.assertNotIn("--bitwarden", library)

        store = FIXTURE.build_engine_probe_arguments(
            Path("/tmp/ShaarVerification"), Path("/tmp/probe"), "http://127.0.0.1:1234/account",
            "initial", include_bitwarden=True, bitwarden_only=True, **shared)
        self.assertIn("--probe-bitwarden-only", store)
        self.assertNotIn("--bitwarden", store)


class SessionHelperTests(unittest.TestCase):
    def setUp(self):
        self.process = Mock(pid=100)
        self.process.poll.return_value = None
        self.clock = self.enterContext(patch.object(FIXTURE, "time"))
        self.now = 0
        self.clock.monotonic.side_effect = lambda: self.now
        self.clock.sleep.side_effect = self.advance
        self.enterContext(patch.object(FIXTURE.random, "uniform", return_value=1.25))
        self.inventory = self.enterContext(patch.object(FIXTURE.subprocess, "run"))

    def advance(self, seconds):
        self.now += seconds

    def test_a_new_renderer_gets_a_full_interval_even_when_the_child_count_is_unchanged(self):
        self.inventory.side_effect = [
            Mock(stdout="100 1\n101 100\n"),
            Mock(stdout="100 1\n102 100\n"),
            Mock(stdout="100 1\n102 100\n103 999\n"),
        ]
        self.assertEqual(FIXTURE.wait_for_session_helpers(self.process, deadline=5), 2.5)
        self.assertEqual(self.clock.sleep.call_args_list, [call(1.25), call(1.25)])

    def test_a_stream_of_new_helpers_cannot_extend_the_deadline(self):
        self.inventory.side_effect = [Mock(stdout="100 1\n"), Mock(stdout="100 1\n101 100\n")]
        with self.assertRaisesRegex(RuntimeError, "Timed out.*helpers"):
            FIXTURE.wait_for_session_helpers(self.process, deadline=2)
        self.clock.sleep.assert_called_once_with(1.25)

    def test_a_missing_probe_is_not_mistaken_for_a_quiet_one(self):
        self.inventory.return_value.stdout = "101 1\n"
        with self.assertRaisesRegex(RuntimeError, "missing from process inventory"):
            FIXTURE.wait_for_session_helpers(self.process, deadline=5)


class LibraryImportFixtureTests(unittest.TestCase):
    def test_import_visits_move_inside_chromium_history_retention(self):
        now = 1_800_000_000.0
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            fixtures = ROOT / "Tests/BrowserCoreTests/Fixtures/BrowserImport"
            chrome, safari = root / "History", root / "History.db"
            for sql, path in (("ChromiumHistory.sql", chrome), ("SafariHistory.sql", safari)):
                with sqlite3.connect(path) as database:
                    database.executescript((fixtures / sql).read_text())
            FIXTURE.move_import_visits_into_retention(chrome, safari, now)
            day = FIXTURE.ONE_DAY_SECONDS
            with sqlite3.connect(chrome) as database:
                visits = [row[0] for row in database.execute("SELECT visit_time FROM visits ORDER BY id")]
                last = database.execute("SELECT last_visit_time FROM urls").fetchone()[0]
            newest = int((now - day + FIXTURE.CHROMIUM_EPOCH_OFFSET_SECONDS) * 1_000_000)
            self.assertEqual(visits, [newest - 1_000_000, newest, 0])
            self.assertEqual(last, newest)
            with sqlite3.connect(safari) as database:
                safari_visits = [row[0] for row in database.execute(
                    "SELECT visit_time FROM history_visits ORDER BY id")]
            self.assertEqual(safari_visits, [now - day - FIXTURE.SAFARI_EPOCH_OFFSET_SECONDS, -1.0])


if __name__ == "__main__":
    unittest.main()

