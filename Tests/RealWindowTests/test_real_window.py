# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The parts of the real-window tests that decide a verdict. The app itself runs only in CI."""

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock
from unittest.mock import patch
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts/real_window"
sys.path.insert(0, str(SCRIPTS))
import browser
from desktop import Desktop
import evidence
import install_build
import run as runner
import select_runs
import site_server
import steps
import verify_shards
from scenarios import save_and_open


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

    def test_a_run_where_every_check_is_not_tested_is_a_problem(self):
        self.evidence.not_tested("video site", "fullscreen", "consent dialog")
        self.assertEqual(self.verdict({}), ["Every check was not tested"])

    def test_a_known_failure_that_degrades_to_not_tested_is_a_problem(self):
        self.evidence.check("popup", "opens", True)
        self.evidence.not_tested("popup", "size", "skipped")
        self.assertEqual(self.verdict({"popup / size": "#3949"}),
                         ["popup / size: listed as a known failure but not tested"])


class SiteTests(unittest.TestCase):
    def setUp(self):
        self.site = site_server.Site()
        self.addCleanup(self.site.server_close)
        self.addCleanup(self.site.shutdown)

    def test_reports_are_found_by_page_event_and_time(self):
        body = json.dumps({"page": "player", "event": "click", "data": {}, "state": {}}).encode()
        urlopen(Request(self.site.origin + "/report", body)).close()
        self.assertTrue(self.site.wait("player", "click", timeout=2))
        self.assertIsNone(self.site.wait("player", "click", since=time.monotonic(), timeout=0.1))
        self.assertEqual(self.site.events("other"), [])

    def test_reset_clears_traffic_and_restores_handler(self):
        body = json.dumps({"page": "player", "event": "click", "data": {}, "state": {}}).encode()
        urlopen(Request(self.site.origin + "/report", body)).close()
        urlopen(Request(self.site.origin + "/upload?batch=b&name=f.bin", b"abc")).close()
        class CustomHandler(site_server.Handler):
            pass
        self.site.RequestHandlerClass = CustomHandler
        self.site.reset()
        self.assertEqual(self.site.reports, [])
        self.assertEqual(self.site.uploads, [])
        self.assertIs(self.site.RequestHandlerClass, site_server.Handler)

    def test_video_is_served_in_ranges(self):
        request = Request(self.site.origin + "/audible-clip.webm", headers={"Range": "bytes=4-7"})
        with urlopen(request) as response:
            self.assertEqual((response.status, len(response.read())), (206, 4))

    def test_an_upload_is_kept_by_its_digest(self):
        content = bytes(range(256))
        urlopen(Request(self.site.origin + "/upload?batch=one&name=a.bin", content)).close()
        self.assertEqual([(item["batch"], item["name"], item["size"], item["sha256"]) for item in self.site.uploads],
                         [("one", "a.bin", 256, hashlib.sha256(content).hexdigest())])

    def test_a_named_download_has_its_own_content(self):
        with urlopen(self.site.origin + "/download?name=a%20b.txt&text=tide") as response:
            self.assertEqual(response.headers["Content-Disposition"], 'attachment; filename="a b.txt"')
            self.assertEqual(response.read(), site_server.named_download("tide"))

    def test_every_page_reports(self):
        pages = sorted((ROOT / "Tests/RealWindowTests/pages").glob("*.html"))
        self.assertTrue(pages)
        for page in pages:
            with self.subTest(page=page.name):
                self.assertIn('src="/report.js"', page.read_text(encoding="utf-8"))


class OpenPanelChromeTests(unittest.TestCase):
    def panel_tree(self, title="Open File", ok_title="Open", prompt=None):
        children = [
            {
                "role": "AXBrowser",
                "children": [{"role": "AXTextField", "value": "Shaar upload files"}],
            },
            {
                "role": "AXOutline",
                "children": [{"role": "AXStaticText", "value": "Upload folder"}],
            },
            {"role": "AXButton", "identifier": "CancelButton", "title": "Cancel"},
            {"role": "AXButton", "identifier": "OKButton", "title": ok_title},
        ]
        if prompt is not None:
            children.insert(0, {"role": "AXStaticText", "value": prompt})
        return {
            "role": "AXApplication",
            "children": [
                {
                    "role": "AXWindow",
                    "subrole": "AXDialog",
                    "identifier": "open-panel",
                    "title": title,
                    "children": [{"role": "AXSplitGroup", "children": children}],
                },
                {
                    "role": "AXWindow",
                    "subrole": "AXStandardWindow",
                    "title": "Upload",
                    "children": [],
                },
            ],
        }

    def test_ignores_file_browser_and_sidebar_entries(self):
        buttons, upload = save_and_open.open_panel_chrome(self.panel_tree())
        self.assertEqual(buttons, ["Cancel", "Open"])
        self.assertEqual(upload, [])

    def test_catches_upload_in_button_title_or_prompt(self):
        buttons, upload = save_and_open.open_panel_chrome(self.panel_tree(ok_title="Upload"))
        self.assertEqual(buttons, ["Cancel", "Upload"])
        self.assertEqual(upload, ["Upload"])

        _, title_upload = save_and_open.open_panel_chrome(self.panel_tree(title="Upload File"))
        self.assertEqual(title_upload, ["Upload File"])

        _, prompt_upload = save_and_open.open_panel_chrome(
            self.panel_tree(prompt="Choose files to upload"))
        self.assertEqual(prompt_upload, ["Choose files to upload"])


class PrintedPageTests(unittest.TestCase):
    def test_a_missing_page_or_line_is_noticed(self):
        sheets = [["first line"], ["second line"]]
        self.assertTrue(steps.has_lines(["first\nline", "a second line"], sheets))
        self.assertFalse(steps.has_lines(["first line"], sheets))
        self.assertFalse(steps.has_lines(["first line", "other"], sheets))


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

    def test_full_run_splits_into_five_ordered_shards(self):
        available = set(runner.available_scenarios())
        shards = select_runs.shards_for([], available)
        names = [item["name"] for item in shards]
        self.assertEqual(names, ["core", "prompts", "state", "updates", "files"])
        prompts = next(item["scenarios"].split(",") for item in shards if item["name"] == "prompts")
        self.assertLess(prompts.index("notifications"), prompts.index("permissions"))
        self.assertEqual(prompts[-1], "screen_sharing")
        files = next(item["scenarios"].split(",") for item in shards if item["name"] == "files")
        self.assertLess(files.index("pdf_viewer"), files.index("printing"))
        covered = {name for item in shards for name in item["scenarios"].split(",")}
        self.assertEqual(covered, available)

    def test_subset_selects_only_needed_shards(self):
        available = set(runner.available_scenarios())
        shards = select_runs.shards_for(["downloads", "launch"], available)
        self.assertEqual(shards, [
            {"name": "core", "scenarios": "launch"},
            {"name": "files", "scenarios": "downloads"},
        ])

    def test_merged_shard_verification_enforces_completeness(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "real-window-baseline-core-10-1").mkdir()
            (root / "real-window-baseline-core-10-1/results.json").write_text(json.dumps({
                "checks": [
                    {"case": "launch", "name": "opens", "status": evidence.PASS, "detail": ""},
                    {"case": "popup", "name": "size", "status": evidence.KNOWN_FAILURE, "detail": "(#3949)"},
                ],
            }), encoding="utf-8")
            record = {"known_failures": {"popup / size": "#3949", "missing / check": "#3999"}}
            _, issues = verify_shards.verify_build(root, "baseline", ["core", "files"], record, full_run=True)
            self.assertIn("shard files: missing results.json", issues)
            self.assertIn("missing / check: listed as a known failure but never checked", issues)

    def test_verify_handles_absent_artifacts_directory(self):
        with tempfile.TemporaryDirectory() as directory:
            absent = Path(directory) / "does-not-exist"
            _, issues = verify_shards.verify_build(absent, "baseline", ["core"], {"known_failures": {}}, full_run=False)
            self.assertIn("shard core: missing results.json", issues)


class FirstRunTests(unittest.TestCase):
    """The first click is sometimes lost. The report must show that, and a dead window must still fail."""

    def skip(self, clicks_needed):
        desktop = mock.Mock(**{"button_down.return_value": True, "stacks.return_value": "main thread"})
        app = browser.Browser.__new__(browser.Browser)
        app.desktop, app.pid, app.ignored_clicks = desktop, 7, []
        still_open = lambda text: {"frame": dict(x=0, y=0, width=2, height=2)} if (
            desktop.click.call_count < clicks_needed) else None
        with mock.patch.object(app, "element", still_open), mock.patch("browser.time.sleep"), \
                mock.patch("browser.wait_until", lambda condition, timeout: condition()):
            app.skip_first_run()
        return app

    def test_a_first_click_that_works_leaves_no_note(self):
        self.assertEqual(self.skip(1).ignored_clicks, [])

    def test_a_lost_first_click_is_repeated_and_noted(self):
        self.assertEqual(self.skip(2).ignored_clicks,
                         [{"control": "Skip Setup", "buttonDown": True, "stacks": ["main thread"]}])

    def test_a_window_that_ignores_both_clicks_fails(self):
        with self.assertRaises(browser.BrowserError):
            self.skip(3)


class BrowserHelperTests(unittest.TestCase):
    def test_element_excludes_menu_bar_and_zero_size_nodes(self):
        tree = {
            "role": "AXApplication",
            "children": [
                {"role": "AXMenuBar", "children": [
                    {"role": "AXMenuItem", "title": "Target", "frame": {"x": 0, "y": 0, "width": 50, "height": 20}},
                ]},
                {"role": "AXWindow", "children": [
                    {"role": "AXButton", "title": "Target", "frame": {"x": 10, "y": 10, "width": 0, "height": 20}},
                    {"role": "AXButton", "title": "Target", "frame": {"x": 20, "y": 20, "width": 80, "height": 24}},
                ]},
            ],
        }
        desktop = mock.Mock(**{"tree.return_value": tree})
        app = browser.Browser.__new__(browser.Browser)
        app.desktop, app.pid = desktop, 7
        found = app.element("Target")
        self.assertIsNotNone(found)
        self.assertEqual(found["frame"]["x"], 20)

    def test_enter_address_fails_loudly_on_truncated_text(self):
        desktop = mock.Mock()
        app = browser.Browser.__new__(browser.Browser)
        app.desktop, app.pid = desktop, 7
        truncated = {"identifier": "command-search", "value": "http://127.0.0.1/Save-Page-cance",
                     "frame": {"x": 10, "y": 10, "width": 200, "height": 24}}
        with mock.patch.object(app, "element", return_value=truncated), \
                mock.patch("browser.wait_until", lambda condition, timeout: condition()):
            with self.assertRaisesRegex(browser.BrowserError, "command-search has"):
                app.enter_address("http://127.0.0.1/Save-Page-cancelled")
        desktop.key.assert_called_once_with("t", "cmd")

    def test_enter_address_without_verify_allows_empty_field_for_dialog_check(self):
        desktop = mock.Mock()
        app = browser.Browser.__new__(browser.Browser)
        app.desktop, app.pid = desktop, 7
        empty = {"identifier": "command-search", "value": "",
                 "frame": {"x": 10, "y": 10, "width": 200, "height": 24}}
        with mock.patch.object(app, "element", return_value=empty), \
                mock.patch("browser.wait_until", lambda condition, timeout: condition()), \
                mock.patch("browser.time.sleep"):
            app.enter_address("http://127.0.0.1/dialogs.html", verify=False)
        self.assertEqual(desktop.key.call_args_list, [mock.call("t", "cmd"), mock.call("return")])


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

    def test_attempt_directories_sort_numerically(self):
        paths = [Path(f"ci-shipping-7-{n}/{install_build.CANDIDATE}") for n in (1, 10, 2, 9)]
        ordered = [path.parent.name for path in sorted(paths, key=install_build.attempt_number)]
        self.assertEqual(ordered, ["ci-shipping-7-1", "ci-shipping-7-2", "ci-shipping-7-9", "ci-shipping-7-10"])

    def test_newest_production_run_skips_runs_without_shipping_artifact(self):
        responses = {
            ("run", "list"): json.dumps([{"databaseId": 200}, {"databaseId": 199}]),
            ("api", "repos/owner/repo/actions/runs/200/artifacts"): json.dumps({"artifacts": []}),
            ("api", "repos/owner/repo/actions/runs/199/artifacts"): json.dumps({
                "artifacts": [{"name": "ci-shipping-199-1", "expired": False}],
            }),
        }

        def fake_gh(*arguments):
            return responses[(arguments[0], arguments[1])]

        with patch.object(install_build, "gh", fake_gh):
            self.assertEqual(install_build.newest_production_run("owner/repo"), 199)


if __name__ == "__main__":
    unittest.main()
