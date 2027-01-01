# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The harness of the real-window tests: verdicts, the choice of scenarios, installing and reporting."""

import ast
import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import re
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
sys.path.insert(0, str(Path(__file__).resolve().parent))
import browser
from desktop import Desktop, DesktopError
import evidence
from fake_desktop import fake_desktop
import install_build
import run as runner
import select_runs
import site_server
import steps
import toolchain
import verify_shards


class SourceTests(unittest.TestCase):
    @staticmethod
    def hidden_imports(source: str) -> set[str]:
        """Imported names that a function also uses for a value of its own. A call to the import then fails."""
        tree = ast.parse(source)
        imported = {name.asname or name.name for node in tree.body if isinstance(node, (ast.Import, ast.ImportFrom))
                    for name in node.names}
        stored = {node.id for function in ast.walk(tree) if isinstance(function, ast.FunctionDef)
                  for node in ast.walk(function) if isinstance(node, ast.Name) and isinstance(node.ctx, ast.Store)}
        return imported & stored

    def test_no_function_hides_an_import(self):
        for path in sorted(SCRIPTS.rglob("*.py")):
            with self.subTest(path=path.name):
                self.assertEqual(self.hidden_imports(path.read_text()), set())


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

    def test_an_intermittent_failure_can_name_any_round(self):
        self.evidence.check("return", "closes (round 51)", False)
        self.evidence.check("return", "opens (round 51)", False)
        checks = evidence.apply_known_failures(self.evidence.checks, {}, {"return / closes (round n)": "#4039"})
        self.assertEqual(evidence.problems(checks, {}), ["return / opens (round 51): fail"])

    def test_a_known_failure_in_any_round_must_happen_in_every_round(self):
        known = {"away / drawn (round n)": "#4111"}
        self.evidence.check("away", "drawn (round 1)", False)
        self.assertEqual(self.verdict(known), [])
        self.evidence.check("away", "drawn (round 2)", True)
        self.evidence.not_tested("away", "drawn (round 3)", "skipped")
        self.assertEqual(self.verdict(known),
                         ["away / drawn (round 2): unexpected pass",
                          "away / drawn (round 3): listed as a known failure but not tested"])
        self.evidence.checks.clear()
        self.evidence.check("away", "opens (round 1)", True)
        self.assertEqual(self.verdict(known),
                         ["away / drawn (round n): listed as a known failure but never checked"])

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


class ShortReportTests(unittest.TestCase):
    """What the page of the run shows."""

    def test_it_counts_everything_and_names_only_what_failed_or_was_not_tested(self):
        Check = evidence.Check
        text = evidence.short_report("Merged", {
            "core": [Check("launch", "opens", evidence.PASS), Check("popup", "size", evidence.KNOWN_FAILURE),
                     Check("video", "plays", evidence.NOT_TESTED, "no sound"), Check("tab", "closes", evidence.PASS)],
            "files": [Check("drop", "arrives", evidence.FAIL), Check("print", "works", evidence.UNEXPECTED_PASS)]})
        self.assertIn("| core | 0 | 0 | 1 | 1 | 2 |", text)
        self.assertIn("| files | 1 | 1 | 0 | 0 | 0 |", text)
        order = [text.index(row) for row in ("| drop | arrives |", "| print | works |", "| video | plays |")]
        self.assertEqual(order, sorted(order))
        for shown_elsewhere in ("opens", "size", "closes"):
            self.assertNotIn(shown_elsewhere, text)

    def test_github_can_show_it_also_when_everything_fails(self):
        checks = [evidence.Check("a case with a long name " * 4, f"a check with a long name (round {number})" * 2,
                                 evidence.FAIL, "x" * 1000) for number in range(6000)]
        text = evidence.short_report("Merged", {"core": checks})
        self.assertLess(len(text.encode()), 1024 * 1024 / 2)
        self.assertIn("| core | 6000 | 0 | 0 | 0 | 0 |", text)
        self.assertIn("5500 more failed or were not tested.", text)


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

    def test_reports_that_arrive_the_other_way_round_keep_the_order_of_the_page(self):
        for at, fullscreen in ((20.066, None), (20.0, "player")):
            self.site.receive({"page": "player", "event": "fullscreenchange", "at": at,
                               "state": {"fullscreen": fullscreen}})
        self.assertEqual(self.site.wait("player", "fullscreenchange")["state"]["fullscreen"], "player")
        self.assertEqual([item["at"] for item in self.site.events("player")], [20.0, 20.066])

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
        with urlopen(self.site.origin + "/download?name=harbour%20notes.txt&text=tide") as response:
            self.assertEqual(response.headers["Content-Disposition"], 'attachment; filename="harbour notes.txt"')
            self.assertEqual(response.read(), site_server.named_download("tide"))

    def test_an_unfinished_download_sends_only_its_first_half(self):
        half = len(site_server.DOWNLOAD)
        with urlopen(self.site.origin + "/unfinished-download", timeout=2) as response:
            self.assertEqual(int(response.headers["Content-Length"]), 2 * half)
            self.assertEqual(response.read(half), site_server.DOWNLOAD)
            with self.assertRaises(TimeoutError):
                response.read(1)

    def test_every_page_reports(self):
        pages = sorted((ROOT / "Tests/RealWindowTests/pages").glob("*.html"))
        self.assertTrue(pages)
        for page in pages:
            with self.subTest(page=page.name):
                self.assertIn('src="/report.js"', page.read_text(encoding="utf-8"))


class PageNameTests(unittest.TestCase):
    """Two scripts of a page share their names. A page that declares one of report.js again does not run at all."""

    PAGES = ROOT / "Tests/RealWindowTests/pages"
    # The names between the keyword and the value: one, or several in brackets.
    DECLARED = re.compile(r"\b(?:const|let|var|class|function)\s+(\w+|[{\[][^=]*[}\]])")

    def names(self, script):
        code = re.sub(r"(?m)^\s*//.*$", "", script)
        return {name for found in self.DECLARED.findall(code) for name in re.findall(r"\w+", found)}

    def shared_names(self, report):
        """What report.js declares for the whole page. In a block, a function or a loop the line starts otherwise."""
        return self.names("\n".join(line for line in report.splitlines() if self.DECLARED.match(line)))

    def test_no_page_declares_a_name_of_the_report_script(self):
        shared = self.shared_names((self.PAGES / "report.js").read_text(encoding="utf-8"))
        self.assertEqual(shared, {"pageName", "box", "pageState", "report"})
        scripts = [path for path in self.PAGES.iterdir() if path.suffix in (".html", ".js")]
        # A worker has its own names.
        for path in sorted(set(scripts) - {self.PAGES / "report.js", self.PAGES / "notifications-worker.js"}):
            with self.subTest(page=path.name):
                self.assertEqual(self.names(path.read_text(encoding="utf-8")) & shared, set())

    def test_no_function_stands_in_a_block_of_the_report_script(self):
        """The whole page would know its name, unlike that of a const."""
        report = (self.PAGES / "report.js").read_text(encoding="utf-8")
        self.assertNotRegex(report, r"(?m)^[ \t]+(?:async )?function\b")

    def test_every_way_to_declare_a_name_is_found(self):
        for script in ("const count = 1;", "let count;", "function count() {}", "class count {}",
                       "const { other, count } = page;", "var [count] = list;"):
            with self.subTest(script=script):
                self.assertIn("count", self.names(script))
        self.assertEqual(self.names("// const count\ncount(); report.count = 1; for (const type of []) {}"), {"type"})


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

    def test_a_unit_test_beside_a_scenario_adds_no_run(self):
        paths = [self.SCENARIOS + "downloads.py", "Tests/RealWindowTests/test_downloads.py"]
        self.assertEqual(select_runs.scenarios_for(paths, {"downloads", "launch"}), ["downloads"])
        for shared in ("fake_desktop.py", "builds.json"):
            with self.subTest(shared):
                self.assertEqual(select_runs.scenarios_for([*paths, f"Tests/RealWindowTests/{shared}"], {"downloads"}), [])

    def test_only_manual_and_nightly_runs_start_the_window_workflow(self):
        workflow = (ROOT / ".github/workflows/real-window.yml").read_text(encoding="utf-8")
        triggers = workflow.split("\non:\n", 1)[1].split("\npermissions:", 1)[0]
        self.assertEqual([line for line in triggers.splitlines() if line.startswith("  ") and line[2:3].isalpha()],
                         ["  workflow_dispatch:", "  workflow_call:"])
        self.assertNotIn("pull_request", workflow)

    def test_a_change_to_shared_code_runs_everything(self):
        paths = [self.SCENARIOS + "downloads.py", "scripts/real_window/browser.py"]
        self.assertEqual(select_runs.scenarios_for(paths, {"downloads", "launch"}), [])

    def repository(self):
        """A pull request that changes one scenario, merged after production got a change of shared code."""
        folder = Path(self.enterContext(tempfile.TemporaryDirectory()))
        person = {f"GIT_{role}_{key}": value for role in ("AUTHOR", "COMMITTER")
                  for key, value in (("NAME", "Test"), ("EMAIL", "test@example.com"))}
        environment = {"PATH": os.environ["PATH"], "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"} | person

        def git(*arguments):
            subprocess.run(["git", *arguments], cwd=folder, env=environment, check=True, capture_output=True)

        def commit(path):
            file = folder / path
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(path, encoding="utf-8")
            git("add", ".")
            git("commit", "-m", path)

        git("init", "-b", "production")
        commit("README.md")
        git("switch", "-c", "pull-request")
        commit(self.SCENARIOS + "downloads.py")
        git("switch", "production")
        commit("scripts/real_window/browser.py")
        return folder, git

    def test_only_the_changes_of_the_pull_request_count(self):
        folder, git = self.repository()
        git("merge", "--no-ff", "pull-request")
        with patch.object(select_runs, "ROOT", folder):
            self.assertEqual(select_runs.changed_paths(), [self.SCENARIOS + "downloads.py"])

    def test_everything_runs_when_the_changes_cannot_be_told(self):
        folder, git = self.repository()
        with patch.object(select_runs, "ROOT", folder), contextlib.redirect_stdout(io.StringIO()) as output:
            self.assertEqual(select_runs.changed_paths(), [])
            git("merge", "--no-ff", "pull-request")
            (folder / ".git/shallow").write_bytes(subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=folder))
            self.assertEqual(select_runs.changed_paths(), [])
        self.assertEqual(output.getvalue().count("::warning::"), 2)
        self.assertEqual(select_runs.scenarios_for([], {"downloads", "launch"}), [])

    def test_an_unknown_scenario_is_an_error(self):
        self.assertEqual(runner.selected_scenarios("", ["a", "b"]), ["a", "b"])
        self.assertEqual(runner.selected_scenarios("b", ["a", "b"]), ["b"])
        with self.assertRaises(ValueError):
            runner.selected_scenarios("b,typo", ["a", "b"])

    def test_runner_defaults_to_macos_26_and_validates_choices(self):
        self.assertEqual(select_runs.runner_for(""), "macos-26")
        self.assertEqual(select_runs.runner_for("  "), "macos-26")
        self.assertEqual(select_runs.runner_for("macos-26"), "macos-26")
        self.assertEqual(select_runs.runner_for("xcode-27"), "xcode-27")
        with self.assertRaises(ValueError):
            select_runs.runner_for("macos-15")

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

    def test_a_failure_that_waits_for_an_engine_is_known_only_before_it(self):
        record = {"known_failures": {"pane / press": "#4127"}, "before_engine": {"71": {
            "known_failures": {"link / opens": "#4113"}, "intermittent_failures": {"popup / drawn": "#4093"}}}}
        always, sometimes = {"pane / press": "#4127", "link / opens": "#4113"}, {"popup / drawn": "#4093"}
        self.assertEqual(evidence.expected_failures(record, 70), (always, sometimes))
        for engine in (71, 72, None):
            self.assertEqual(evidence.expected_failures(record, engine), ({"pane / press": "#4127"}, {}))
        self.assertEqual(evidence.expected_failures(record, 70, release=True), ({"pane / press": "#4127"}, {}))

    def verdict_of_a_full_run(self, scenarios, checks):
        """The verify job for a 0.3.4 with one failure that belongs to the scenario "muted"."""
        record = {"known_failures": {"popup / size": "#3949"},
                  "only_with_scenario": {"muted": {"known_failures": {"slept / silent": "#4155"}}}}
        with tempfile.TemporaryDirectory() as directory:
            shard = Path(directory) / "real-window-baseline-core-10-1"
            shard.mkdir()
            (shard / "results.json").write_text(json.dumps({"checks": [
                {"case": "popup", "name": "size", "status": evidence.KNOWN_FAILURE}, *checks]}), encoding="utf-8")
            return verify_shards.verify_build(Path(directory), "baseline", ["core"], record, full_run=True,
                                              scenarios=scenarios)[1]

    def test_a_failure_of_a_scenario_that_did_not_run_is_not_missed(self):
        self.assertEqual(self.verdict_of_a_full_run({"windows"}, []), [])

    def test_a_failure_of_a_scenario_that_ran_must_be_checked(self):
        never = ["slept / silent: listed as a known failure but never checked"]
        failed = {"case": "slept", "name": "silent", "status": evidence.KNOWN_FAILURE}
        self.assertEqual(self.verdict_of_a_full_run({"windows", "muted"}, []), never)
        self.assertEqual(self.verdict_of_a_full_run({"windows", "muted"}, [failed]), [])

    def test_only_scenarios_that_a_full_run_can_leave_out_have_failures_of_their_own(self):
        for build, record in json.loads(verify_shards.BUILDS.read_text(encoding="utf-8")).items():
            for scenario, failures in record.get("only_with_scenario", {}).items():
                self.assertIn(scenario, {*select_runs.NEEDS_ENGINE, *select_runs.ONLY_BY_NAME})
                source = (runner.SCENARIOS / f"{scenario}.py").read_text(encoding="utf-8")
                for key in failures["known_failures"]:
                    with self.subTest(build=build, check=key):
                        self.assertIn(f'"{key.split(" / ")[0]}"', source)
                        self.assertIn(key, evidence.expected_failures(record, None)[0])

    def test_the_engine_comes_from_the_tested_app(self):
        for tag, number in (("engine-157.0.8103.51-shaar.70", 70), ("engine-157.0.8103.51-shaar.7150", 71),
                            ("engine-157.0.8103.51-shaar.110", 110), (toolchain.UNKNOWN, None), ("", None)):
            self.assertEqual(toolchain.engine_number(tag), number, tag)
        self.assertEqual(toolchain.tested_engine({"toolchain": {"engine": "engine-1.2.3-shaar.70"}}), 70)
        self.assertIsNone(toolchain.tested_engine({"version": "0.3.4"}))
        self.assertIsNone(toolchain.tested_engine(None))
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory)
            self.assertEqual(toolchain.inspect_bundle(app)["engine"], toolchain.UNKNOWN)
            pin = app / "Contents/Resources/ChromiumEngine/pin.json"
            pin.parent.mkdir(parents=True)
            pin.write_text('{"releaseTag": "engine-1.2.3-shaar.71"}', encoding="utf-8")
            self.assertEqual(toolchain.inspect_bundle(app)["engine"], "engine-1.2.3-shaar.71")

    def verdict(self, record, engine, *failing):
        """This record, with an app that fails exactly these checks and passes the rest."""
        everything = {key for item in (record, *record.get("before_engine", {}).values())
                      for name in ("known_failures", "intermittent_failures") for key in item.get(name, {})}
        checks = [evidence.Check(*key.split(" / ", 1), evidence.FAIL if key in failing else evidence.PASS)
                  for key in sorted(everything)]
        known, intermittent = evidence.expected_failures(record, engine)
        return evidence.problems(evidence.apply_known_failures(checks, known, intermittent), known), known, intermittent

    def test_a_record_turns_red_with_the_engine_that_repairs(self):
        record = {"known_failures": {"pane / press": "#4127"}, "before_engine": {"71": {
            "known_failures": {"link / opens": "#4113"}, "intermittent_failures": {"popup / drawn": "#4093"}}}}
        known, sometimes = ("pane / press", "link / opens"), "popup / drawn"
        self.assertEqual(self.verdict(record, 70, *known, sometimes)[0], [])
        self.assertEqual(self.verdict(record, 70, *known)[0], [])
        self.assertEqual(self.verdict(record, 71, "pane / press")[0], [])
        self.assertEqual(self.verdict(record, 71, *known, sometimes)[0], ["link / opens: fail", "popup / drawn: fail"])

    def test_before_engine_only_on_runner_scopes_to_runner_before_engine(self):
        key = "second persistent alert / the second alert stays on screen until clicked"
        record = {"known_failures": {}, "before_engine": {"83": {"only_on_runner": {"xcode-27": {
            "known_failures": {key: "#4627"}}}}}}
        self.assertEqual(evidence.expected_failures(record, 82, runner="xcode-27"), ({key: "#4627"}, {}))
        self.assertEqual(evidence.expected_failures(record, 82, runner="macos-26"), ({}, {}))
        self.assertEqual(evidence.expected_failures(record, 82, runner=None), ({}, {}))
        self.assertEqual(evidence.expected_failures(record, 83, runner="xcode-27"), ({}, {}))
        self.assertEqual(evidence.expected_failures(record, 82, release=True, runner="xcode-27"), ({}, {}))
        failing = [evidence.Check(*key.split(" / ", 1), evidence.FAIL)]
        for engine, runner_name, expect_problems in (
            (82, "xcode-27", []),
            (82, "macos-26", [f"{key}: fail"]),
            (83, "xcode-27", [f"{key}: fail"]),
        ):
            known, intermittent = evidence.expected_failures(record, engine, runner=runner_name)
            self.assertEqual(
                evidence.problems(evidence.apply_known_failures(failing, known, intermittent), known),
                expect_problems,
                (engine, runner_name),
            )

    def test_the_candidate_may_fail_nothing(self):
        record = json.loads(verify_shards.BUILDS.read_text(encoding="utf-8"))["candidate"]
        self.assertNotIn("before_engine", record)
        self.assertNotIn("only_on_runner", record)
        for engine in (None, 82, 83):
            for runner_name in (None, "macos-26", "xcode-27"):
                for release in (False, True):
                    self.assertEqual(
                        evidence.expected_failures(record, engine, release=release, runner=runner_name),
                        ({}, {}),
                        (engine, runner_name, release),
                    )

    def test_refused_alert_variants_only_apply_to_baseline(self):
        builds = json.loads(Path(__file__).with_name("builds.json").read_text())
        prefix = "refused site sending alerts does not open System Settings / second refused alert "
        for ending in ("asks macOS no more", "does not tell the site it was shown"):
            key = prefix + ending
            self.assertEqual(builds["baseline"]["intermittent_failures"].get(key), "#4622")
            self.assertNotIn(key, builds["baseline"]["known_failures"])
            for field in ("known_failures", "intermittent_failures"):
                self.assertNotIn(key, builds["candidate"][field])

    def test_builds_json_has_no_tbd_placeholders(self):
        raw = verify_shards.BUILDS.read_text(encoding="utf-8")
        self.assertNotIn("#TBD", raw)
        records = json.loads(raw)

        def collect_values(node):
            values = []
            if isinstance(node, dict):
                for key, value in node.items():
                    if key in ("known_failures", "intermittent_failures") and isinstance(value, dict):
                        values.extend(value.values())
                    else:
                        values.extend(collect_values(value))
            return values

        for value in collect_values(records):
            self.assertIsInstance(value, str)
            self.assertTrue(value.strip())
            self.assertNotIn("TBD", value.upper())

    def test_every_builds_json_check_matches_real_scenario_definitions(self):
        from scenarios import close_window_time, departures, jumping_clip, notifications, own_fullscreen_window

        records = json.loads(verify_shards.BUILDS.read_text(encoding="utf-8"))

        def collect_keys(node):
            keys = set()
            if not isinstance(node, dict):
                return keys
            for field in ("known_failures", "intermittent_failures"):
                keys.update(node.get(field, {}))
            for nested in ("only_on_runner", "before_engine", "only_with_scenario"):
                for child in node.get(nested, {}).values():
                    keys.update(collect_keys(child))
            return keys

        all_keys = {key for build in records.values() for key in collect_keys(build)}
        self.assertTrue(all_keys)

        jumping_source = Path(jumping_clip.__file__).read_text(encoding="utf-8")
        notifications_source = Path(notifications.__file__).read_text(encoding="utf-8")
        departures_source = Path(departures.__file__).read_text(encoding="utf-8")
        own_window_source = Path(own_fullscreen_window.__file__).read_text(encoding="utf-8")
        self.assertIn("departure another app, while the clip jumps", jumping_source)
        self.assertIn("first persistent alert", notifications_source)
        self.assertIn("the banner is on screen", notifications_source)
        self.assertIn("second persistent alert", notifications_source)
        self.assertIn("the second alert stays on screen until clicked", notifications_source)
        self.assertIn("opens picture-in-picture", departures_source)
        self.assertIn("the video floats once", own_window_source)

        real_checks = {
            *(f"{count} open pages / the window is gone in {close_window_time.LIMIT_MS} ms"
              for count in close_window_time.MANY),
            *(f"departure setting off, {name} / {own_fullscreen_window.GOES_ON} (round n)"
              for name in own_fullscreen_window.OFF),
            *(f"departure own window, {name} / {check} (round n)"
              for name in own_fullscreen_window.ON
              for check in ("leaving opens picture-in-picture", departures.STAYS_OPEN, departures.DRAWN,
                            "the video floats once")),
            f"departure another app, while the clip jumps / {departures.DRAWN} (round n)",
            "first persistent alert / the banner is on screen",
            "first persistent alert / the case runs to its end",
            "second persistent alert / the second alert stays on screen until clicked",
        }
        # The 0.3.7 comparison also uses literal case and check names, with a few
        # labels formatted by the scenarios. Require both names in the same module.
        from scenarios import update

        sources = [path.read_text(encoding="utf-8") for path in (SCRIPTS / "scenarios").glob("*.py")]

        def defined_together(key):
            case, check = key.split(" / ", 1)
            case = case.replace(f"update {update.OLD}", "update {OLD}")
            check = re.sub(r"^hebrew (light|dark) ", "hebrew {appearance} ", check)
            check = check.replace("split-right: ", "{label}: ")
            return any(case in source and check in source for source in sources)

        unknown = sorted(key for key in all_keys if evidence.round_n(key) not in real_checks
                         and not defined_together(key))
        self.assertEqual(unknown, [])

    def test_round_n_entries_in_builds_json_match_concrete_rounds(self):
        records = json.loads(verify_shards.BUILDS.read_text(encoding="utf-8"))
        for build_name, runner_name in (("baseline", None), ("candidate", None), ("candidate", "xcode-27")):
            known, intermittent = evidence.expected_failures(records[build_name], None, release=True, runner=runner_name)
            for key in intermittent:
                case, name = key.split(" / ", 1)
                if "(round n)" in name:
                    for number in (1, 2, 3):
                        concrete = name.replace("(round n)", f"(round {number})")
                        for status in (evidence.FAIL, evidence.PASS):
                            judged = evidence.apply_known_failures([evidence.Check(case, concrete, status)],
                                                                   known, intermittent)
                            expected_status = evidence.KNOWN_FAILURE if status == evidence.FAIL else evidence.PASS
                            self.assertEqual(judged[0].status, expected_status, (build_name, runner_name, key, number))
                            self.assertEqual(evidence.problems(judged, {}), [])
                elif "(round 1)" in name:
                    round1_judged = evidence.apply_known_failures([evidence.Check(case, name, evidence.FAIL)],
                                                                  known, intermittent)
                    self.assertEqual(round1_judged[0].status, evidence.KNOWN_FAILURE, (build_name, key))
                    round2_name = name.replace("(round 1)", "(round 2)")
                    round2_judged = evidence.apply_known_failures([evidence.Check(case, round2_name, evidence.FAIL)],
                                                                  known, intermittent)
                    self.assertEqual(round2_judged[0].status, evidence.FAIL, (build_name, key))

    def test_verify_uses_the_engine_of_the_tested_app(self):
        record = {"known_failures": {}, "before_engine": {"71": {"known_failures": {"link / opens": "#4113"}}}}
        with tempfile.TemporaryDirectory() as directory:
            shard = Path(directory) / "real-window-candidate-core-10-1"
            shard.mkdir()
            (shard / "results.json").write_text(json.dumps({
                "checks": [{"case": "launch", "name": "opens", "status": evidence.PASS}]}), encoding="utf-8")
            for engine, missing in ((70, 1), (71, 0)):
                _, issues = verify_shards.verify_build(Path(directory), "candidate", ["core"], record, full_run=True,
                                                       engine=engine)
                self.assertEqual(len(issues), missing, issues)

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
        app.desktop, app.pid = desktop, 7
        app.ignored_clicks, app.setup_clicks, app.counted_clicks = [], [], []
        desktop.counted_click = lambda control, x, y: desktop.click(x, y) and {"control": control}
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

    def test_every_first_click_is_kept_with_its_result(self):
        self.assertEqual([item["worked"] for item in self.skip(1).counted_clicks], [True])
        self.assertEqual([item["worked"] for item in self.skip(2).counted_clicks], [False, True])

    def judged(self, *clicks):
        """What the report says about first clicks, each given as (counted by macOS, worked)."""
        app = mock.Mock(setup_clicks=[{"received": received, "worked": worked} for received, worked in clicks])
        with tempfile.TemporaryDirectory() as directory:
            noted = evidence.Evidence(Path(directory))
            runner.judge_setup_clicks("launch", app, noted)
        return [item.status for item in noted.checks]

    def test_only_a_click_that_macos_counted_is_held_against_the_app(self):
        self.assertEqual(self.judged((True, True)), [evidence.PASS])
        self.assertEqual(self.judged((False, False), (True, True)), [evidence.PASS])
        self.assertEqual(self.judged((True, False), (True, True)), [evidence.FAIL])
        self.assertEqual(self.judged((False, False), (True, False)), [evidence.FAIL])

    def test_without_a_click_that_arrived_nothing_is_claimed(self):
        self.assertEqual(self.judged(), [])
        self.assertEqual(self.judged((False, False), (False, False)), [])

    def test_a_click_arrives_only_when_press_and_release_are_counted(self):
        desktop = Desktop.__new__(Desktop)
        click = {"before": {"hid": {"down": 1, "up": 1}}}
        for down, up, expected in ((1, 1, False), (2, 1, False), (1, 2, False), (2, 2, True)):
            counts = {"hid": {"down": down, "up": up}}
            with self.subTest(down=down, up=up), mock.patch.object(desktop, "call", return_value=counts, create=True):
                self.assertEqual(desktop.received(click), expected)

    def test_the_click_is_judged_before_the_button_is_let_go(self):
        order = [name for name, *_ in self.skip(2).desktop.mock_calls if name in ("received", "release")]
        self.assertEqual(order, ["received", "release"])

    def test_the_counts_are_taken_around_the_click(self):
        desktop, log = Desktop.__new__(Desktop), []
        with mock.patch.object(desktop, "call", lambda name, *_: log.append(name) or {"down": len(log)}, create=True):
            noted = desktop.counted_click("Skip Setup", 1, 2)
        self.assertEqual(log, ["click-counts", "click", "click-counts", "button"])
        self.assertEqual((noted["before"], noted["after"]), ({"down": 1}, {"down": 3}))

    def test_half_of_the_jobs_of_each_build_click_the_desktop_first(self):
        shards = [members[0] for _, members in select_runs.SHARDS]
        for run_number in (7, 8):
            jobs = {build: [select_runs.clicks_desktop_first(build, name, run_number) for name in shards]
                    for build in ("baseline", "candidate")}
            for chosen in jobs.values():
                self.assertLessEqual(abs(2 * sum(chosen) - len(shards)), 1)
            self.assertTrue(all(one != other for one, other in zip(*jobs.values())))
        self.assertNotEqual(*(select_runs.clicks_desktop_first("baseline", shards[0], number) for number in (7, 8)))

    def test_a_window_that_ignores_both_clicks_fails(self):
        with self.assertRaises(browser.BrowserError):
            self.skip(3)


class LaunchRetryTests(unittest.TestCase):
    def test_launch_retries_only_a_window_timeout_and_never_runs_a_scenario_twice(self):
        timeout = browser.WindowLaunchTimeout("no first-run window")
        for failures, count in (([timeout, None], 2), ([timeout, timeout], 2),
                                ([browser.BrowserError("private state leaked")], 1)):
            with (self.subTest(failures=failures), tempfile.TemporaryDirectory() as tmp,
                  patch.dict(os.environ, GITHUB_STEP_SUMMARY=str(Path(tmp) / "summary"))):
                app = mock.Mock()
                app.launch.side_effect = failures
                if failures[-1] is None:
                    runner.launch_for_scenario("launch", app, evidence.Evidence(Path(tmp)))
                else:
                    with self.assertRaises(browser.BrowserError):
                        runner.launch_for_scenario("launch", app, evidence.Evidence(Path(tmp)))
                self.assertEqual(app.launch.call_count, count)
                self.assertEqual(app.stop.call_count, count - 1)
                self.assertEqual(app.reset_profile.call_count, count - 1)
                report = Path(tmp) / "retries.json"
                self.assertEqual(report.exists(), count == 2)
                if count == 2:
                    outcome = "failed twice" if failures[-1] else "flaky"
                    self.assertEqual(json.loads(report.read_text())[0]["outcome"], outcome)
                    self.assertIn(outcome, (Path(tmp) / "summary").read_text())


class UpdateCheckTests(unittest.TestCase):
    def test_only_the_scenarios_about_updates_look_for_one(self):
        self.assertLessEqual(set(runner.LOOK_FOR_UPDATES), set(runner.available_scenarios()))
        for scenario, expected in (("update", True), ("public_update", True), ("signed_update", True),
                                   ("upgrade_retention", False), ("downloads", False)):
            app, seen = mock.MagicMock(setup_clicks=[]), []
            app.desktop = mock.MagicMock(unsafe=True)
            app.running.return_value = 0
            app.reset_profile.side_effect = lambda: seen.append(app.looks_for_updates)
            with self.subTest(scenario=scenario), patch.object(runner.importlib, "import_module"):
                runner.run_scenario(scenario, app, mock.MagicMock())
                self.assertEqual(seen, [expected])

    def test_every_other_new_profile_gets_the_setting(self):
        app = browser.Browser.__new__(browser.Browser)
        app.info, app.hidden_settings = {"CFBundleIdentifier": "org.example.app"}, ()
        delete = ["defaults", "delete", "org.example.app"]
        switch_off = ["defaults", "write", "org.example.app", "SUEnableAutomaticChecks", "-bool", "NO"]
        for app.looks_for_updates, expected in ((False, [delete, switch_off]), (True, [delete])):
            with (self.subTest(expected=expected), patch.dict("os.environ", GITHUB_ACTIONS="true"),
                  patch.object(app, "running", return_value=0),
                  patch.object(app, "data_directories", return_value=[]), patch("subprocess.run") as command):
                app.reset_profile()
                self.assertEqual([call.args[0] for call in command.call_args_list], expected)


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
            desktop.tree.return_value = {"role": "AXApplication", "children": [
                {"role": "AXWindow", "title": "Page heron", "focused": True, "children": [
                    {"role": "AXWebArea", "title": "Page heron", "focused": True}, {**truncated, "focused": False}]}]}
            with self.assertRaisesRegex(browser.AddressLost, "command-search has .*AXWebArea Page heron"):
                app.enter_address("http://127.0.0.1/Save-Page-cancelled")
        desktop.key.assert_called_once_with("t", "cmd")

    def typed_twice(self, second):
        app = browser.Browser.__new__(browser.Browser)
        app.desktop, app.lost_addresses, app.pid = mock.Mock(), [], 7
        app.desktop.tree.return_value = {}
        lost = "http://a/?name=t"
        values = iter([*[lost] * 4, *[second] * 4])
        with mock.patch.object(app, "element", lambda *_: {"value": next(values)}), \
                mock.patch.object(app, "click_control"), mock.patch.object(app, "keyboard_path"), \
                mock.patch("browser.wait_until", lambda condition, timeout: condition()):
            try:
                app.type_address("http://a/?name=two")
            finally:
                self.assertEqual(app.lost_addresses, [{"typed": "http://a/?name=two", "in the field": lost}])
        return [call.args[0] for call in app.desktop.key.call_args_list]

    def test_an_address_is_typed_once_more_only_when_the_scenario_allows_it(self):
        self.assertEqual(self.typed_twice("http://a/?name=two"), ["a", "return"])
        with self.assertRaises(browser.AddressLost):
            self.typed_twice("http://a/?name=tw")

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

    def test_address_field_opens_retries_escape_and_clicks_outside_to_close(self):
        desktop = mock.Mock()
        app = browser.Browser.__new__(browser.Browser)
        app.desktop, app.pid = desktop, 7
        state = {"open": False, "escapes": 0, "clicked_outside": False}

        def fake_element(identifier):
            if identifier != "command-search":
                return None
            return {"identifier": "command-search", "value": "http://127.0.0.1/sharing.html"} if state["open"] else None

        def fake_key(key, *modifiers):
            if (key, modifiers) == ("l", ("cmd",)):
                state["open"] = True
            elif key == "escape":
                state["escapes"] += 1

        def fake_give_keyboard_back():
            state["clicked_outside"] = True
            state["open"] = False

        desktop.key.side_effect = fake_key
        with mock.patch.object(app, "element", side_effect=fake_element), \
                mock.patch.object(app, "give_keyboard_back", side_effect=fake_give_keyboard_back), \
                mock.patch("browser.wait_until", lambda condition, timeout: condition()):
            self.assertTrue(app.address_field_opens())
        self.assertEqual(state["escapes"], 2)
        self.assertTrue(state["clicked_outside"])
        self.assertFalse(state["open"])

    def test_address_field_opens_dismisses_stale_overlay_before_testing_shortcut(self):
        desktop = mock.Mock()
        app = browser.Browser.__new__(browser.Browser)
        app.desktop, app.pid = desktop, 7
        state = {"open": True, "reopen_on_cmd_l": False}

        def fake_element(identifier):
            if identifier != "command-search":
                return None
            return {"identifier": "command-search", "value": "stale"} if state["open"] else None

        def fake_key(key, *modifiers):
            if key == "escape":
                state["open"] = False
            elif (key, modifiers) == ("l", ("cmd",)):
                state["open"] = state["reopen_on_cmd_l"]

        desktop.key.side_effect = fake_key
        with mock.patch.object(app, "element", side_effect=fake_element), \
                mock.patch("browser.wait_until", lambda condition, timeout: condition()):
            self.assertFalse(app.address_field_opens())
            self.assertEqual(desktop.key.call_args_list, [mock.call("escape"), mock.call("l", "cmd")])

            desktop.key.reset_mock()
            state["open"] = True
            with mock.patch.object(app, "close_address_field", return_value=False):
                with self.assertRaisesRegex(browser.BrowserError, "already open"):
                    app.address_field_opens()


@unittest.skipUnless(shutil.which("swiftc"), "needs the Swift compiler")
class HelperTests(unittest.TestCase):
    def test_numbers_that_json_cannot_hold_do_not_end_the_helper(self):
        with tempfile.TemporaryDirectory() as directory:
            result = Desktop(Path(directory)).call("json-check")
        self.assertEqual(result["list"], ["inf", "-inf", "nan", 1.5])
        self.assertIs(result["nested"][0]["flag"], True)

    def test_parts_of_a_large_tree_are_read_with_few_questions(self):
        """20 Spaces with 200 tabs each and a page with 5,000 words, all made up in memory."""
        with tempfile.TemporaryDirectory() as directory:
            desktop = Desktop(Path(directory))
            some = desktop.call("parts-check", 20, 200, 100000, "header", "Page 0-")
            stuck = desktop.call("parts-check", 20, 200, 100, "")
        found = some["children"][0]["children"]
        self.assertEqual([node["identifier"] for node in found[:3]], ["header", "row-0-0", "row-0-1"])
        self.assertTrue(all(node["frame"]["y"] < 31 + 677 for node in found))
        self.assertTrue(some["whole"])
        self.assertLess(some["asked"], 1300, "The lists beside the window, the menu bar and the web page cost nothing")
        self.assertFalse(stuck["whole"])
        self.assertEqual((stuck["asked"], stuck["unanswered"]), (103, 3))

    def reading(self, *answers, patience=0.0):
        """What the helper says one after the other. The last answer repeats."""
        desktop = mock.Mock(spec=Desktop, patience={7: patience})
        said = iter(answers)
        last = answers[-1]
        desktop.call.side_effect = lambda *arguments, **_: next(said, last)
        return desktop, lambda: Desktop._read(desktop, 7, "parts", 7, "")

    def test_an_app_with_patience_is_read_again_until_it_answered_everything(self):
        whole = {"whole": True, "children": [1]}
        desktop, read = self.reading({"answers": False}, {"answers": True}, {"whole": False}, {"answers": True}, whole,
                                     patience=5)
        self.assertEqual(read(), whole)
        self.assertEqual([call.args[0] for call in desktop.call.call_args_list],
                         ["answers", "answers", "parts", "answers", "parts"])

    def test_half_a_reading_is_never_taken_for_the_whole(self):
        for patience, answers in ((0, [{"whole": False}]), (0.2, [{"answers": False}]),
                                  (0.2, [{"answers": True}, {"unanswered": 2}, {"answers": False}])):
            _, read = self.reading(*answers, patience=patience)
            with self.assertRaises(DesktopError):
                read()

    def test_modifiers_command_returns_hid_and_combined_lists(self):
        with tempfile.TemporaryDirectory() as directory:
            result = Desktop(Path(directory)).modifiers()
        self.assertEqual(set(result), {"hid", "combined"})
        valid = {"alt", "cmd", "ctrl", "shift"}
        for source in ("hid", "combined"):
            self.assertIsInstance(result[source], list)
            self.assertTrue(set(result[source]).issubset(valid))
            self.assertEqual(result[source], sorted(result[source]))

    def test_the_list_of_all_windows_says_which_are_on_the_screen(self):
        with tempfile.TemporaryDirectory() as directory:
            windows = Desktop(Path(directory)).call("windows", "everywhere")
        self.assertIsInstance(windows, list)
        self.assertTrue(all({"id", "pid", "frame", "onScreen"} <= set(item) for item in windows))

    def test_the_watcher_starts_with_the_spaces(self):
        with tempfile.TemporaryDirectory() as directory:
            helper, log = Desktop(Path(directory)), Path(directory) / "log.jsonl"
            with_session = bool(helper.call("spaces"))
            with helper.watch(os.getpid(), log, everywhere=True):
                first = json.loads(log.read_text(encoding="utf-8").splitlines()[0])
        self.assertEqual(first["event"], "Spaces" if with_session else "watching")
        for space in first.get("spaces", []):
            self.assertEqual(set(space), {"id", "fullscreen", "inFront"})
            self.assertGreater(space["id"], 0)

    def test_the_commands_for_the_other_app_and_the_watcher(self):
        helper = Desktop.__new__(Desktop)
        helper.helper = Path("desktop")
        with tempfile.TemporaryDirectory() as directory, mock.patch("subprocess.Popen") as start, \
                mock.patch("time.sleep"), mock.patch("desktop.wait_until"):
            for options in ((), (0,), (300,)):
                with helper.other_app("space", *options):
                    pass
            for options in ({}, {"everywhere": True}):
                with helper.watch(5, Path(directory) / "log.jsonl", **options):
                    pass
        self.assertEqual([call.args[0][1:] for call in start.call_args_list], [
            ["other-app", "space"], ["other-app", "space", "0"], ["other-app", "space", "300"],
            ["watch", "5"], ["watch", "5", "everywhere"]])


class AnotherAppTests(unittest.TestCase):
    def test_a_case_gets_the_app_that_is_active(self):
        other = mock.Mock(pid=5)
        desktop = fake_desktop(mock.MagicMock)
        desktop.other_app.return_value.__enter__.return_value = other
        desktop.windows.return_value = [{"frame": {"x": 0, "y": 0, "width": 10, "height": 10}}]
        desktop.session.return_value = {"frontmostPID": other.pid}
        with steps.another_app_active(mock.Mock(desktop=desktop), "corner") as active:
            self.assertIs(active, other)


class ModifierGuardTests(unittest.TestCase):
    def make_desktop(self, responses):
        desktop = Desktop.__new__(Desktop)
        if isinstance(responses, list):
            desktop.call = mock.Mock(side_effect=responses)
        else:
            desktop.call = mock.Mock(return_value=responses)
        return desktop

    def test_assert_no_modifiers_passes_when_both_sources_are_empty(self):
        desktop = self.make_desktop({"hid": [], "combined": []})
        desktop.assert_no_modifiers("at start")
        desktop.call.assert_called_once_with("modifiers")

    def test_assert_no_modifiers_fails_loudly_on_stuck_hid_or_combined(self):
        hid_only = self.make_desktop({"hid": ["shift", "cmd"], "combined": []})
        with self.assertRaises(DesktopError) as caught:
            hid_only.assert_no_modifiers("before step")
        self.assertIn("before step", str(caught.exception))
        self.assertIn("'hid': ['cmd', 'shift']", str(caught.exception))
        self.assertNotIn("combined", str(caught.exception))

        combined_only = self.make_desktop({"hid": [], "combined": ["ctrl"]})
        with self.assertRaises(DesktopError) as caught:
            combined_only.assert_no_modifiers("after step")
        self.assertIn("after step", str(caught.exception))
        self.assertIn("'combined': ['ctrl']", str(caught.exception))
        self.assertNotIn("hid", str(caught.exception))

        both = self.make_desktop({"hid": ["alt"], "combined": ["cmd"]})
        with self.assertRaises(DesktopError) as caught:
            both.assert_no_modifiers("between steps")
        self.assertIn("'hid': ['alt']", str(caught.exception))
        self.assertIn("'combined': ['cmd']", str(caught.exception))

        malformed = self.make_desktop({"hid": []})
        with self.assertRaisesRegex(DesktopError, "Unexpected modifier state"):
            malformed.assert_no_modifiers("at start")

    def test_run_cases_reports_stuck_modifiers_without_masking_case_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            ev = evidence.Evidence(Path(directory))
            desktop = fake_desktop()
            desktop.windows.return_value = []
            desktop.tree.return_value = {}
            app = mock.Mock(desktop=desktop, pid=7)
            desktop.assert_no_modifiers.side_effect = [
                None,
                DesktopError("Modifier keys still held at the end of broken: {'hid': ['cmd']}"),
                DesktopError("Modifier keys still held at the start of blocked: {'combined': ['ctrl']}"),
                None,
            ]

            def failing_case(case):
                raise browser.BrowserError("real app failure")

            ran_blocked = []
            with mock.patch("steps.time.sleep"):
                steps.run_cases(app, ev, {
                    "broken": failing_case,
                    "blocked": lambda case: ran_blocked.append(True),
                })

            self.assertEqual(ran_blocked, [])
            recorded = [(c.case, c.name, c.status, c.detail) for c in ev.checks]
            self.assertIn(("broken", "the case runs to its end", evidence.FAIL, "real app failure"), recorded)
            self.assertTrue(any(
                (case_name, check_name, status) == ("broken", "no modifier keys are held afterwards", evidence.FAIL)
                and "cmd" in detail
                for case_name, check_name, status, detail in recorded
            ))
            self.assertTrue(any(
                (case_name, check_name, status) == ("blocked", "the case runs to its end", evidence.FAIL)
                and "ctrl" in detail
                for case_name, check_name, status, detail in recorded
            ))

    def test_run_scenario_reports_stuck_modifiers_at_start_and_end_without_masking_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            ev = evidence.Evidence(Path(directory))
            desktop = fake_desktop()
            desktop.tree.return_value = {}
            app = mock.Mock(desktop=desktop, pid=7, ignored_clicks=[])
            app.running.return_value = False
            desktop.assert_no_modifiers.side_effect = [
                None,
                DesktopError("Modifier keys still held at the end of demo: {'combined': ['shift']}"),
                DesktopError("Modifier keys still held at the start of blocked: {'hid': ['cmd']}"),
                None,
                None,
            ]
            fake_module = mock.Mock()
            fake_module.run.side_effect = browser.BrowserError("scenario boom")
            with mock.patch.object(runner.importlib, "import_module", return_value=fake_module):
                runner.run_scenario("demo", app, ev)
                runner.run_scenario("blocked", app, ev)

            recorded = [(c.case, c.name, c.status, c.detail) for c in ev.checks]
            self.assertTrue(any(
                (case_name, check_name, status) == ("demo", "the scenario runs to its end", evidence.FAIL)
                and "scenario boom" in detail
                for case_name, check_name, status, detail in recorded
            ))
            self.assertTrue(any(
                (case_name, check_name, status) == ("demo", "no modifier keys are held afterwards", evidence.FAIL)
                and "shift" in detail
                for case_name, check_name, status, detail in recorded
            ))
            self.assertTrue(any(
                (case_name, check_name, status) == ("blocked", "the scenario runs to its end", evidence.FAIL)
                and "cmd" in detail
                for case_name, check_name, status, detail in recorded
            ))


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

    def test_the_recorded_requirement_must_be_that_of_the_release(self):
        recorded = install_build.REQUIREMENT.read_text().strip()
        with patch.object(install_build.subprocess, "run") as codesign:
            codesign.return_value.stdout = f"# designated => {recorded}\n"
            install_build.require_recorded_requirement(Path("Shaar.app"))
            codesign.return_value.stdout = '# designated => cdhash H"00"\n'
            with self.assertRaisesRegex(SystemExit, "the release has cdhash"):
                install_build.require_recorded_requirement(Path("Shaar.app"))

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

    def test_the_candidate_is_the_requested_run_or_the_recorded_one_or_the_newest(self):
        with patch.object(install_build, "newest_production_run", return_value=199) as newest:
            self.assertEqual(install_build.candidate_run("owner/repo", {"run": 42}, "7"), 7)
            self.assertEqual(install_build.candidate_run("owner/repo", {"run": 42}, ""), 42)
            newest.assert_not_called()
            self.assertEqual(install_build.candidate_run("owner/repo", {"run": None}, ""), 199)

    def test_a_job_never_chooses_the_candidate_by_itself(self):
        environment = {**os.environ, "GITHUB_ACTIONS": "true", "GITHUB_REPOSITORY": "owner/repo"}
        done = subprocess.run([sys.executable, SCRIPTS / "install_build.py", "--build", "candidate", "--run", ""],
                              env=environment, capture_output=True, text=True)
        self.assertEqual(done.returncode, 2)
        self.assertIn("a candidate needs --run", done.stderr)


class ToolchainReportingTests(unittest.TestCase):
    RELEASE_VTOOL = """
Load command 11
      cmd LC_BUILD_VERSION
  cmdsize 32
 platform MACOS
    minos 26.0
      sdk 26.0
   ntools 1
     tool LD
  version 27200.0
"""
    CI_OTOOL_BUILD = """
Load command 11
      cmd LC_BUILD_VERSION
  cmdsize 32
 platform 1
    minos 26.0
      sdk 26.5
   ntools 1
     tool 3
  version 1267.0
"""
    RELEASE_OTOOL_LIBS = """
\t/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit (compatibility version 45.0.0, current version 2775.30.113)
\t/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation (compatibility version 150.0.0, current version 5027.2.9)
\t/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation (compatibility version 300.0.0, current version 5027.2.9)
\t/System/Library/Frameworks/FoundationModels.framework/Versions/A/FoundationModels (compatibility version 1.0.0, current version 2.2.12)
\t/System/Library/Frameworks/_QuickLook_SwiftUI.framework/Versions/A/_QuickLook_SwiftUI (compatibility version 1.0.0, current version 1034.2.6)
\t/System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI (compatibility version 1.0.0, current version 8.2.11)
\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1359.40.3)
"""
    CI_OTOOL_LIBS = """
\t/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit (compatibility version 45.0.0, current version 2685.60.104)
\t/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation (compatibility version 300.0.0, current version 5026.5.4)
\t/System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI (compatibility version 1.0.0, current version 7.5.3)
\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1356.0.0)
"""
    RELEASE_CODESIGN = """
Identifier=com.arcusis.browser
Format=app bundle with Mach-O thin (arm64)
Authority=Developer ID Application: Arcusis LTD (F9Z784RA6D)
Authority=Developer ID Certification Authority
TeamIdentifier=F9Z784RA6D
"""
    CI_CODESIGN = """
Identifier=com.arcusis.browser
Format=app bundle with Mach-O thin (arm64)
Signature=adhoc
TeamIdentifier=not set
"""

    def sample_build(self, name: str, source: str, sdk: str, ld: str, signing: str,
                     metadata: dict | None = None) -> dict:
        install: dict = {"build": name, "source": source}
        if metadata is not None:
            install["metadata"] = metadata
        return {
            "name": name,
            "version": "0.3.4",
            "number": "11",
            "install": install,
            "toolchain": {
                "minos": "26.0",
                "sdk": sdk,
                "linker": ld,
                "libs": {
                    "AppKit": "2775.30.113" if sdk == "26.0" else "2685.60.104",
                    "SwiftUI": "8.2.11" if sdk == "26.0" else "7.5.3",
                    "Foundation": "5027.2.9" if sdk == "26.0" else "5026.5.4",
                    "libSystem": "1359.40.3" if sdk == "26.0" else "1356.0.0",
                },
                "dt_xcode_build": "27C47",
                "dt_sdk_build": "26C57",
                "signing": signing,
                "runner_macos": "26.2",
                "runner_macos_build": "25C56",
            },
        }

    def test_parses_release_dmg_and_ci_xcode_formats(self):
        self.assertEqual(toolchain.parse_vtool(self.RELEASE_VTOOL),
                         {"minos": "26.0", "sdk": "26.0", "linker": "27200.0"})
        self.assertEqual(toolchain.parse_otool_build(self.CI_OTOOL_BUILD),
                         {"minos": "26.0", "sdk": "26.5", "linker": "1267.0"})
        self.assertEqual(toolchain.parse_otool_libs(self.RELEASE_OTOOL_LIBS), {
            "AppKit": "2775.30.113",
            "SwiftUI": "8.2.11",
            "Foundation": "5027.2.9",
            "libSystem": "1359.40.3",
        })
        self.assertEqual(toolchain.parse_otool_libs(self.CI_OTOOL_LIBS), {
            "AppKit": "2685.60.104",
            "SwiftUI": "7.5.3",
            "Foundation": "5026.5.4",
            "libSystem": "1356.0.0",
        })
        self.assertEqual(toolchain.parse_codesign(self.RELEASE_CODESIGN),
                         "Developer ID Application: Arcusis LTD (F9Z784RA6D)")
        self.assertEqual(toolchain.parse_codesign(self.CI_CODESIGN), "adhoc")
        self.assertEqual(toolchain.parse_codesign(""), "unknown")

    def test_the_engine_is_known_by_the_uuid_of_the_linker(self):
        output = "Load command 9\n     cmd LC_UUID\n cmdsize 24\n    uuid 4C4C4400-5555-3144-A1DE-2E0DEEDF8A3B\n"
        self.assertEqual(toolchain.parse_uuid(output), "4C4C4400-5555-3144-A1DE-2E0DEEDF8A3B")
        self.assertEqual(toolchain.parse_uuid("Load command 9\n"), "unknown")

    @unittest.skipUnless(shutil.which("otool"), "needs the tools of macOS")
    def test_brackets_in_the_name_of_a_program_do_not_hide_its_uuid(self):
        with tempfile.TemporaryDirectory() as folder:
            helper = Path(folder) / "Helper (GPU)"
            shutil.copyfile("/usr/bin/true", helper)
            self.assertRegex(toolchain.binary_uuid(helper), "^[0-9A-F-]{36}$")
            self.assertEqual(toolchain.binary_uuid(Path(folder) / "missing"), "unknown")

    def test_inspect_helper_plists_and_missing_tools_fallback(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Shaar.app"
            plist = app / "Contents/Frameworks/Chromium Framework.framework/Versions/Current/Resources/Info.plist"
            plist.parent.mkdir(parents=True)
            plist.write_bytes(plistlib.dumps({"DTXcodeBuild": "27C47", "DTSDKBuild": "26C57"}))
            self.assertEqual(toolchain.inspect_helper_plists(app),
                             {"dt_xcode_build": "27C47", "dt_sdk_build": "26C57"})
            with patch.object(toolchain, "_run", return_value=(1, "", "")):
                info = toolchain.inspect_bundle(app)
            self.assertEqual(info["minos"], "unknown")
            self.assertEqual(info["signing"], "unknown")
            self.assertEqual(info["dt_xcode_build"], "27C47")

    def test_markdown_renders_toolchain_above_checks_and_supports_none(self):
        checks = [evidence.Check("launch", "opens", evidence.PASS, "")]
        plain = evidence.markdown("Real window: baseline", checks)
        self.assertNotIn("### Build and toolchain", plain)
        self.assertIn("| launch | opens | pass |", plain)

        build = self.sample_build(
            "candidate", "Source checks run 42", "26.5", "1267.0", "adhoc",
            metadata={"xcode": "Xcode 26.6 (17F113)", "swift": "6.3.3"},
        )
        rendered = evidence.markdown("Real window: candidate", checks, build=build)
        self.assertIn("### Build and toolchain", rendered)
        self.assertLess(rendered.index("### Build and toolchain"), rendered.index("| Case | Check | Result |"))
        self.assertIn("minos 26.0, sdk 26.5, ld 1267.0", rendered)
        self.assertIn("AppKit 2685.60.104", rendered)
        self.assertIn("DTXcodeBuild 27C47, DTSDKBuild 26C57", rendered)
        self.assertIn("xcode=Xcode 26.6 (17F113)", rendered)
        self.assertIn("| Signing | adhoc |", rendered)

    def test_install_build_writes_meta_with_and_without_artifact_metadata(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            archive = root / "ci-shipping-42-1" / install_build.CANDIDATE
            archive.parent.mkdir(parents=True)
            archive.write_bytes(b"zip")
            self.assertEqual(install_build.read_artifact_metadata(archive), {})

            (archive.parent / "metadata.json").write_text(json.dumps({
                "revision": "abc123",
                "xcode": "Xcode 26.6 (17F113)",
                "swift": "6.3.3",
                "nested": {"ignored": True},
            }), encoding="utf-8")
            self.assertEqual(install_build.read_artifact_metadata(archive), {
                "revision": "abc123",
                "xcode": "Xcode 26.6 (17F113)",
                "swift": "6.3.3",
            })

            meta_path = root / "nested/dir/install-meta.json"
            payload = {"build": "candidate", "source": "Source checks run 42", "run": 42}
            install_build.write_install_meta(meta_path, payload)
            self.assertEqual(json.loads(meta_path.read_text(encoding="utf-8")), payload)

    def test_verify_shards_renders_merged_toolchain_comparison_safely(self):
        baseline = self.sample_build(
            "baseline", "release v0.3.4", "26.0", "27200.0",
            "Developer ID Application: Arcusis LTD (F9Z784RA6D)",
        )
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "real-window-baseline-core-10-1").mkdir()
            (root / "real-window-baseline-core-10-1/results.json").write_text(json.dumps({
                "build": baseline,
                "checks": [{"case": "launch", "name": "opens", "status": evidence.PASS, "detail": ""}],
            }), encoding="utf-8")
            (root / "real-window-candidate-core-10-1").mkdir()
            (root / "real-window-candidate-core-10-1/results.json").write_text(json.dumps({
                "checks": [{"case": "launch", "name": "opens", "status": evidence.PASS, "detail": ""}],
            }), encoding="utf-8")

            info = {
                "baseline": next(iter(verify_shards.build_infos(root, "baseline", ["core"])), None),
                "candidate": next(iter(verify_shards.build_infos(root, "candidate", ["core"])), None),
            }
            self.assertIsNotNone(info["baseline"])
            self.assertIsNone(info["candidate"])
            table = verify_shards.toolchain_comparison(info)
            self.assertIn("## Builds and toolchains", table)
            self.assertIn("| Field | baseline | candidate |", table)
            self.assertIn("minos 26.0, sdk 26.0, ld 27200.0", table)
            self.assertIn("| Signing | Developer ID Application: Arcusis LTD (F9Z784RA6D) | unknown |", table)

    def verify_candidate(self, tested: str, pinned: str, *arguments: str) -> tuple[int, str, str, dict]:
        """The verify job for a candidate with one engine on a branch that pins another one."""
        with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(io.StringIO()) as said:
            root = Path(directory)
            shard = root / "artifacts/real-window-candidate-core-10-1"
            shard.mkdir(parents=True)
            build = self.sample_build("candidate", "Source checks run 42", "26.5", "1267.0", "adhoc")
            build["toolchain"] = {**build["toolchain"], "engine": tested}
            (shard / "results.json").write_text(json.dumps({"build": build, "checks": [
                {"case": "launch", "name": "opens", "status": evidence.PASS}]}), encoding="utf-8")
            pin, summary, output = root / "pin.json", root / "summary.md", root / "result.json"
            pin.write_text(json.dumps({"releaseTag": pinned}), encoding="utf-8")
            command = ["verify_shards.py", "--artifacts", str(root / "artifacts"), "--builds", '["candidate"]',
                       "--shards", '[{"name": "core", "scenarios": "launch"}]', "--output", str(output), *arguments]
            environment = {"GITHUB_SHA": "abc", "GITHUB_RUN_ID": "10", "GITHUB_RUN_ATTEMPT": "1",
                           "GITHUB_STEP_SUMMARY": str(summary)}
            with (patch.object(sys, "argv", command), patch.dict(os.environ, environment),
                  patch.object(verify_shards, "ENGINE_PIN", pin)):
                code = verify_shards.main()
            return code, said.getvalue(), summary.read_text(), json.loads(output.read_text())["builds"]["candidate"]

    def test_a_candidate_with_another_engine_is_no_test_of_the_branch(self):
        old, new = "engine-1.2.3-shaar.70", "engine-1.2.3-shaar.71"
        code, said, summary, result = self.verify_candidate(old, new)
        self.assertEqual(code, 1)
        self.assertIn("::error title=Another engine was tested::", said)
        self.assertTrue(summary.startswith("> [!CAUTION]\n> This run does not test the engine of this branch."),
                        summary)
        for text in (old, new, "with the Source checks run of this branch as candidate_run"):
            self.assertIn(text, summary.splitlines()[1])
            self.assertIn(text, result["problems"][0])
        self.assertEqual(self.verify_candidate(toolchain.UNKNOWN, new)[0], 1)

    def test_a_chosen_candidate_with_another_engine_only_warns(self):
        code, said, summary, result = self.verify_candidate(
            "engine-1.2.3-shaar.7112", "engine-1.2.3-shaar.71", "--candidate-run", "42")
        self.assertEqual((code, result["problems"]), (0, []))
        self.assertIn("::warning title=Another engine was tested::", said)
        self.assertTrue(summary.startswith("> [!CAUTION]"), summary)

    def test_a_candidate_with_the_engine_of_the_branch_says_nothing(self):
        code, said, summary, result = self.verify_candidate("engine-1.2.3-shaar.71", "engine-1.2.3-shaar.71")
        self.assertEqual((code, result["problems"]), (0, []))
        self.assertNotIn("Another engine", said + summary)
        self.assertNotIn("CAUTION", summary)

    def test_verify_shards_single_artifact_flat_fallback(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "results.json").write_text(json.dumps({
                "build": {"name": "candidate", "version": "0.3.5", "number": "12"},
                "checks": [{"case": "launch", "name": "opens", "status": evidence.PASS, "detail": ""}],
            }), encoding="utf-8")
            self.assertIsNone(verify_shards.find_shard_result(root, "candidate", "core", single_artifact=False))
            self.assertEqual(verify_shards.find_shard_result(root, "candidate", "core", single_artifact=True),
                             root / "results.json")
            self.assertIsNone(verify_shards.find_shard_result(root, "baseline", "core", single_artifact=True))
            jobs, issues = verify_shards.verify_build(
                root, "candidate", ["core"], {"known_failures": {}}, full_run=False, single_artifact=True)
            self.assertEqual(len(jobs["core"]), 1)
            self.assertEqual(issues, [])


if __name__ == "__main__":
    unittest.main()
