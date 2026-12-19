# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The parts of the real-window tests that decide a verdict. The app itself runs only in CI."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts/real_window"
sys.path.insert(0, str(SCRIPTS))
from desktop import Desktop
import evidence
import install_build
import run as runner
import select_runs
import site_server


class VerdictTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.evidence = evidence.Evidence(Path(self.directory.name))

    def verdict(self, known):
        checks = evidence.apply_known_failures(self.evidence.checks, known)
        return evidence.problems(checks, known)

    def test_a_run_without_checks_is_a_problem(self):
        self.assertTrue(self.verdict({}))

    def test_a_new_failure_is_a_problem(self):
        self.evidence.check("popup", "size", False)
        self.assertEqual(self.verdict({}), ["popup / size: fail"])

    def test_a_known_failure_is_expected_only_while_it_fails(self):
        self.evidence.check("popup", "size", False)
        self.assertEqual(self.verdict({"popup / size": "#3949"}), [])
        self.evidence.checks.clear()
        self.evidence.check("popup", "size", True)
        self.assertEqual(self.verdict({"popup / size": "#3949"}), ["popup / size: unexpected pass"])

    def test_an_intermittent_failure_may_pass_and_other_checks_may_not_fail(self):
        self.evidence.check("iframe", "stays", False)
        self.evidence.check("iframe", "enters", False)
        checks = evidence.apply_known_failures(self.evidence.checks, {}, {"iframe / stays": "#3955"})
        self.assertEqual(evidence.problems(checks, {}), ["iframe / enters: fail"])
        self.evidence.checks[0].status = evidence.PASS
        checks = evidence.apply_known_failures(self.evidence.checks[:1], {}, {"iframe / stays": "#3955"})
        self.assertEqual(evidence.problems(checks, {}), [])

    def test_a_known_failure_that_was_never_checked_is_a_problem(self):
        self.evidence.check("popup", "opens", True)
        self.assertEqual(len(self.verdict({"popup / size": "#3949"})), 1)

    def test_a_check_that_could_not_run_is_reported_and_is_not_a_pass(self):
        self.evidence.not_tested("video site", "fullscreen", "consent dialog")
        self.assertIn("not tested", evidence.markdown("Build", self.evidence.checks))
        self.assertNotIn("| pass |", evidence.markdown("Build", self.evidence.checks))


class SiteTests(unittest.TestCase):
    def setUp(self):
        self.site = site_server.Site()
        self.addCleanup(self.site.server_close)
        self.addCleanup(self.site.shutdown)

    def test_reports_are_found_by_page_event_and_time(self):
        body = json.dumps({"page": "player", "event": "click", "data": {}, "state": {}}).encode()
        urlopen(Request(self.site.origin + "/report", body)).close()
        self.assertTrue(self.site.wait("player", "click", timeout=2))
        self.assertIsNone(self.site.wait("player", "click", since=time.time(), timeout=0.1))
        self.assertEqual(self.site.events("other"), [])

    def test_video_is_served_in_ranges(self):
        request = Request(self.site.origin + "/audible-clip.webm", headers={"Range": "bytes=4-7"})
        with urlopen(request) as response:
            self.assertEqual((response.status, len(response.read())), (206, 4))

    def test_every_page_reports(self):
        pages = sorted((ROOT / "Tests/RealWindowTests/pages").glob("*.html"))
        self.assertTrue(pages)
        for page in pages:
            with self.subTest(page=page.name):
                self.assertIn('src="/report.js"', page.read_text(encoding="utf-8"))


class SelectionTests(unittest.TestCase):
    SCENARIOS = "scripts/real_window/scenarios/"

    def test_a_change_to_one_scenario_runs_only_that_one(self):
        paths = [self.SCENARIOS + "downloads.py", "Tests/RealWindowTests/pages/a.html", "Notebook/A.md"]
        self.assertEqual(select_runs.scenarios_for(paths, {"downloads", "launch"}), ["downloads"])

    def test_a_change_to_shared_code_runs_everything(self):
        paths = [self.SCENARIOS + "downloads.py", "scripts/real_window/browser.py"]
        self.assertEqual(select_runs.scenarios_for(paths, {"downloads", "launch"}), [])

    def test_an_unknown_scenario_is_an_error(self):
        self.assertEqual(runner.selected_scenarios("", ["a", "b"]), ["a", "b"])
        self.assertEqual(runner.selected_scenarios("b", ["a", "b"]), ["b"])
        with self.assertRaises(ValueError):
            runner.selected_scenarios("b,typo", ["a", "b"])

    def test_every_scenario_file_has_a_run_function(self):
        for name in runner.available_scenarios():
            with self.subTest(scenario=name):
                text = (runner.SCENARIOS / f"{name}.py").read_text(encoding="utf-8")
                self.assertIn("def run(browser: Browser, evidence: Evidence) -> None:", text)


@unittest.skipUnless(shutil.which("swiftc"), "needs the Swift compiler")
class HelperTests(unittest.TestCase):
    def test_numbers_that_json_cannot_hold_do_not_end_the_helper(self):
        with tempfile.TemporaryDirectory() as directory:
            result = Desktop(Path(directory)).call("json-check")
        self.assertEqual(result["list"], ["inf", "-inf", "nan", 1.5])
        self.assertIs(result["nested"][0]["flag"], True)


class SafetyTests(unittest.TestCase):
    def test_scripts_refuse_to_run_outside_a_runner(self):
        environment = {key: value for key, value in os.environ.items() if key != "GITHUB_ACTIONS"}
        for script in ("run.py", "install_build.py"):
            with self.subTest(script=script):
                done = subprocess.run([sys.executable, SCRIPTS / script, "--build", "candidate"],
                                      env=environment, capture_output=True, text=True)
                self.assertEqual(done.returncode, 2)
                self.assertIn("GitHub Actions only", done.stderr)

    def test_a_candidate_with_another_digest_is_refused(self):
        def download(*arguments):
            directory = Path(arguments[-1]) / "ci-shipping-7-1"
            directory.mkdir()
            (directory / install_build.CANDIDATE).write_bytes(b"changed")
            (directory / "candidate.sha256").write_text(f"{'0' * 64}  {install_build.CANDIDATE}\n")
            return ""

        with tempfile.TemporaryDirectory() as directory, patch.object(install_build, "gh", download):
            with self.assertRaises(SystemExit):
                install_build.download_candidate("owner/repository", 7, Path(directory))


if __name__ == "__main__":
    unittest.main()
