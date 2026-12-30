# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import hashlib
import importlib.util
import contextlib
import io
import json
import os
import plistlib
import re
from contextlib import redirect_stdout
from pathlib import Path
import signal
import subprocess
import sys
import tarfile
import tempfile
import time
import tomllib
from types import SimpleNamespace
import unittest
import zipfile
from unittest.mock import MagicMock, Mock, patch
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))


def load_script(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), ROOT / "scripts" / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def process_exits(pid: int, *, seconds: float) -> bool:
    """True once pid is gone; a killed orphan can linger briefly until launchd reaps it."""
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return True
        time.sleep(0.1)
    return False


PLAN = load_script("ci-plan")
GATE = load_script("ci-gate")
NIGHTLY = load_script("ci-nightly")
COVERAGE = load_script("check-coverage")
INSTALL = load_script("install-ci-tools")
PYTHON_INSTALL = load_script("install-ci-python")
EVIDENCE = load_script("ci-evidence")
STAGES = load_script("ci-stage")
PINS = load_script("ci-checks")
PYTHON_TESTS = load_script("test-python")
SBOM = load_script("ci-sbom")
SWIFT_REPORTS = load_script("ci-swift-reports")
EXTRACTION = load_script("check-codeql-extraction")
CODEQL_BUILD = load_script("codeql-build")
RELEASE_CI = load_script("check-release-ci")
SCANNING_ISSUES = load_script("sync-code-scanning-issues")


class PipelineGateTests(unittest.TestCase):
    def test_engine_helpers_have_unique_bundle_identifiers(self):
        rebrand = (ROOT / "scripts/rebrand-engine-framework.py").read_text()
        helper_map = rebrand.split("HELPER_IDS = {", 1)[1].split("\n}", 1)[0]
        identifiers = re.findall(r': "([^"]+)"', helper_map)
        self.assertEqual(len(identifiers), 8)
        self.assertEqual(len(set(identifiers)), 8)

    def test_ci_gate_reports_missing_required_environment_inputs(self):
        required = {
            "CI_NEEDS": "{}",
            "CI_FULL": "false",
            "CI_NIGHTLY": "false",
            "GITHUB_STEP_SUMMARY": "/tmp/ci-summary.md",
        }
        for missing in required:
            for value in (None, ""):
                env = dict(required)
                if value is None:
                    env.pop(missing)
                else:
                    env[missing] = value
                with self.subTest(missing=missing, value=value), \
                        patch.dict(os.environ, env, clear=True), \
                        patch("sys.stderr", new=io.StringIO()) as stderr:
                    self.assertEqual(GATE.main(), 2)
                    self.assertEqual(
                        stderr.getvalue(),
                        f"CI required gate: missing or empty environment variable {missing}\n",
                    )

    def test_ci_gate_rejects_invalid_boolean_environment_inputs(self):
        required = {
            "CI_NEEDS": "{}",
            "CI_FULL": "false",
            "CI_NIGHTLY": "false",
            "CI_WEBSITE": "false",
            "CI_BROWSING": "false",
            "CI_SHIPPING_GUARD": "false",
            "GITHUB_STEP_SUMMARY": "/tmp/ci-summary.md",
        }
        for name in ("CI_FULL", "CI_NIGHTLY", "CI_WEBSITE", "CI_BROWSING", "CI_SHIPPING_GUARD"):
            env = dict(required, **{name: "yes"})
            with self.subTest(name=name), patch.dict(os.environ, env, clear=True), \
                    patch("sys.stderr", new=io.StringIO()) as stderr:
                self.assertEqual(GATE.main(), 2)
                self.assertEqual(stderr.getvalue(), f"CI required gate: {name} must be 'true' or 'false'\n")

    def test_ci_gate_validates_needs_json_and_stage_results(self):
        for raw, message in (
            ("{", "CI_NEEDS is not valid JSON"),
            ("[]", "CI_NEEDS must be a JSON object"),
            ('{"engine": []}', "CI_NEEDS entry 'engine' must contain a string result"),
            ('{"engine": {}}', "CI_NEEDS entry 'engine' must contain a string result"),
            ('{"engine": {"result": 1}}', "CI_NEEDS entry 'engine' must contain a string result"),
        ):
            with self.subTest(raw=raw), self.assertRaisesRegex(ValueError, message):
                GATE.parse_needs(raw)
        self.assertEqual(GATE.parse_needs('{"engine": {"result": "success"}}'),
                         {"engine": {"result": "success"}})

    def test_ci_gate_reports_invalid_needs_without_traceback(self):
        with patch.dict(os.environ, {"CI_NEEDS": "[]"}, clear=True), \
                patch("sys.stderr", new=io.StringIO()) as errors:
            self.assertEqual(GATE.main(), 1)
        self.assertIn("CI gate error:", errors.getvalue())
        self.assertIn("CI_NEEDS must be a JSON object", errors.getvalue())
        self.assertNotIn("Traceback", errors.getvalue())

    def test_ci_checks_rejects_options_ignored_by_pins_only(self):
        for option in ("--snapshot-only", "--docs-only", "--skip-python"):
            with self.subTest(option=option), patch.object(
                sys, "argv", ["ci-checks.py", "--pins-only", option]
            ), self.assertRaises(SystemExit) as caught:
                PINS.main()
            self.assertEqual(caught.exception.code, 2)

    def test_ci_evidence_collection_runs_after_failure_but_not_cancellation(self):
        action = (ROOT / ".github/actions/ci-evidence/action.yml").read_text()
        collector = action.split("    - name: Collect scoped native probe reports\n", 1)[1]
        collector = collector.split("    - name: Upload logs, reports and authored images", 1)[0]
        self.assertIn("if: ${{ !cancelled() }}", collector)
    def test_python_junit_destination_is_validated_before_suite_execution(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            parent_file = directory / "file"
            parent_file.write_text("not a directory")
            self.assertEqual(PYTHON_TESTS.junit_output_path(str(directory / "report.xml")),
                             directory / "report.xml")
            for path in (directory, parent_file / "report.xml"):
                with self.subTest(path=path), self.assertRaises(
                    PYTHON_TESTS.argparse.ArgumentTypeError
                ):
                    PYTHON_TESTS.junit_output_path(str(path))

    def test_ci_plan_decodes_changed_paths_with_filesystem_surrogate_escapes(self):
        raw_path = b"Notebook/odd-\xff.md"
        self.assertEqual(PLAN.decode_changed_paths(raw_path + b"\0"), [os.fsdecode(raw_path)])
    def test_python_junit_destination_rejects_symlinked_parent(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            external = root / "external"
            external.mkdir()
            sentinel = external / "keep.txt"
            sentinel.write_text("leave untouched")
            linked_parent = root / "reports"
            linked_parent.symlink_to(external, target_is_directory=True)

            with self.assertRaisesRegex(
                PYTHON_TESTS.argparse.ArgumentTypeError, "parent must not be a symlink"
            ):
                PYTHON_TESTS.junit_output_path(str(linked_parent / "python.xml"))

            self.assertEqual(sentinel.read_text(), "leave untouched")
            self.assertEqual(list(external.iterdir()), [sentinel])

    def test_evidence_directory_argument_requires_an_existing_directory(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            self.assertEqual(EVIDENCE.existing_directory(str(directory)), directory)
            missing = directory / "missing"
            regular_file = directory / "file"
            symlink = directory / "linked-directory"
            regular_file.write_text("not a directory")
            symlink.symlink_to(directory, target_is_directory=True)
            for path in (missing, regular_file, symlink):
                with self.subTest(path=path), self.assertRaisesRegex(
                    EVIDENCE.argparse.ArgumentTypeError,
                    "does not exist or is not a directory",
                ):
                    EVIDENCE.existing_directory(str(path))

    def test_ci_stage_exceptions_are_recorded_as_junit_failures(self):
        from ci_support import Commands
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            summary = root / "summary.md"
            with (patch("ci_support.ROOT", root),
                  patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary)}),
                  patch("sys.stderr", new=io.StringIO())):
                checks = Commands("stage-error")
                STAGES.record_stage_error(checks, RuntimeError("bundle metadata is invalid"))
                self.assertEqual(checks.finish(), 1)
            report = ET.parse(root / "build/ci/stage-error/commands.xml").getroot()
            self.assertEqual(report.attrib["tests"], "1")
            self.assertEqual(report.attrib["failures"], "1")
            self.assertEqual(report.find("testcase").attrib["name"], "stage-error")
            self.assertEqual((root / "build/ci/stage-error/error.txt").read_text(),
                             "bundle metadata is invalid\n")
            self.assertEqual((root / "build/ci/stage-error/stage-error.log").read_text(),
                             "bundle metadata is invalid\n")

    def test_hosted_visual_shards_run_each_existing_filter_once(self):
        selected = [name for shard in STAGES.VISUAL_SHARDS.values() for name in shard]
        self.assertEqual(sorted(selected), sorted(STAGES.VISUAL_FILTERS))
        self.assertEqual(len(selected), len(set(selected)))

    def test_shipping_probe_guard_runs_for_shipping_sources_on_pull_requests(self):
        self.assertTrue(PLAN.needs_shipping_probe_guard(["Sources/ChromiumBridge/ChromiumPictureInPicture.mm"]))
        self.assertTrue(PLAN.needs_shipping_probe_guard(["Sources/ArcusisBrowser/BrowserEngine.swift"]))
        self.assertTrue(PLAN.needs_shipping_probe_guard(["Sources/ChromiumBridge/PrivateAPI.inc"]))
        self.assertTrue(PLAN.needs_shipping_probe_guard(["Package.swift"]))
        # CodeQL compiles the verification code as well, and the job proves that it still can.
        self.assertTrue(PLAN.needs_shipping_probe_guard(["Sources/ChromiumBridgeVerification/ChromiumBridgeVerification.mm"]))
        self.assertTrue(PLAN.needs_shipping_probe_guard(["Sources/ShaarVerification/main.swift"]))
        self.assertTrue(PLAN.needs_shipping_probe_guard(["scripts/codeql-build.py"]))
        self.assertTrue(PLAN.needs_shipping_probe_guard([".github/workflows/source-checks.yml"]))
        self.assertFalse(PLAN.needs_shipping_probe_guard(["Notebook/Engine/Engine_Layer.md"]))
        workflow = (ROOT / ".github" / "workflows" / "source-checks.yml").read_text()
        guard = workflow.split("\n  shipping-probe-guard:\n", 1)[1].split("\n\n  ", 1)[0]
        self.assertIn("mode: shipping-probe-guard\n", guard)
        self.assertIn("swift build -c release --product ArcusisBrowser --force-resolved-versions", guard)
        self.assertIn('scripts/check-shipping-harness.py --binary "$bin/ArcusisBrowser"', guard)
        self.assertNotIn("bundle-app.sh\n", guard)
        self.assertNotIn("codesign", guard)
        self.assertIn("if: github.event_name != 'pull_request'\n        run: .venv/bin/python scripts/codeql-build.py full", guard)
        self.assertIn("SHAAR_BUNDLE_TOOL=true\n", (ROOT / "scripts/release-config.sh").read_text())
        self.assertIn("CI_SHIPPING_GUARD:", workflow)
        needs = self.results(native="skipped")
        needs["basic-browsing"]["result"] = "skipped"
        needs["shipping-probe-guard"] = {"result": "failure"}
        self.assertIn("shipping-probe-guard: failure",
                      GATE.gate_errors(needs, False, False, shipping_guard=True))

    def test_python_test_job_checks_out_the_history_the_patch_round_trip_needs(self):
        workflow = (ROOT / ".github" / "workflows" / "source-checks.yml").read_text()
        job = workflow.split("  python-tests:\n", 1)[1].split("\n  dependency-review:\n", 1)[0]
        self.assertIn("fetch-depth: 0", job)
        self.assertIn("scripts/test-python.py --jobs 3 --junit build/ci/python/python.xml", job)

    def test_abi_contract_is_selected_for_engine_and_bridge_changes_including_drafts(self):
        self.assertTrue(PLAN.needs_abi_contract(["ThirdParty/ChromiumEngine/pin.json"]))
        self.assertTrue(PLAN.needs_abi_contract(["Sources/ChromiumBridge/ChromiumShaarBackend.mm"]))
        self.assertTrue(PLAN.needs_abi_contract(["scripts/check-engine-abi-contract.py"]))
        self.assertFalse(PLAN.needs_abi_contract(["Sources/ArcusisBrowser/BrowserWindow.swift"]))
        self.assertTrue(PLAN.needs_abi_contract(None))
        self.assertFalse(PLAN.select_stages(["Sources/ChromiumBridge/ChromiumShaarBackend.mm"],
                                            "pull_request", draft=True)[0])
        self.assertTrue(PLAN.needs_abi_contract(["Sources/ChromiumBridge/ChromiumShaarBackend.mm"]))
        workflow = (ROOT / ".github" / "workflows" / "source-checks.yml").read_text()
        self.assertIn("abi_contract: ${{ steps.plan.outputs.abi_contract }}", workflow)
        self.assertIn("scripts/ci-stage.py abi-contract", workflow)
        setup = (ROOT / ".github" / "actions" / "ci-setup" / "action.yml").read_text()
        self.assertIn("inputs.mode == 'fast'", setup)

    def test_codeql_permissions_are_read_only_by_default_and_scoped_to_analysis(self):
        workflow = (ROOT / ".github" / "workflows" / "ci-codeql.yml").read_text()
        defaults = workflow.split("jobs:", 1)[0]
        analyze = workflow.split("  analyze:\n", 1)[1].split("    runs-on:", 1)[0]

        self.assertIn("permissions:\n  contents: read", defaults)
        self.assertNotIn("security-events: write", defaults)
        self.assertIn("permissions:\n      contents: read\n      security-events: write", analyze)

    def test_website_dependency_lock_uses_only_patched_esbuild(self):
        manifest = json.loads((ROOT / "website" / "package.json").read_text())
        lockfile = (ROOT / "website" / "pnpm-lock.yaml").read_text()

        self.assertEqual(manifest["pnpm"]["overrides"]["esbuild"], "0.28.2")
        self.assertIn("esbuild@0.28.2:", lockfile)
        self.assertNotIn("esbuild@0.27.7", lockfile)

    def test_website_readiness_probe_bounds_connection_and_response_time(self):
        workflow = (ROOT / ".github/workflows/website-checks.yml").read_text()
        readiness = workflow.split("      - name: Check Wrangler HTTP serving", 1)[1]
        self.assertIn("curl --connect-timeout 1 --max-time 2 -fsS http://localhost:8787/", readiness)

    def test_inspector_job_caches_playwright_browser_for_locked_version(self):
        workflow = (ROOT / ".github" / "workflows" / "source-checks.yml").read_text()
        inspector = workflow.split("  inspector-contracts:\n", 1)[1].split("  website:\n", 1)[0]

        self.assertIn("Cache Playwright Chromium shell", inspector)
        self.assertIn("path: build/PlaywrightBrowsers", inspector)
        self.assertIn(
            "key: playwright-${{ runner.os }}-${{ runner.arch }}-${{ hashFiles('Tests/InspectorContractTests/pnpm-lock.yaml') }}",
            inspector)
        playwright_cache = inspector.split("      - name: Cache Playwright Chromium shell", 1)[1].split(
            "\n      - name:", 1)[0]
        self.assertIn("restore-keys: |", playwright_cache)
        self.assertIn("playwright-${{ runner.os }}-${{ runner.arch }}-", playwright_cache)
        self.assertIn("pnpm --dir Tests/InspectorContractTests run install-browser --with-deps", inspector)
        installer = (ROOT / "Tests/InspectorContractTests/install-browser.cjs").read_text()
        self.assertIn("'install', 'chromium', '--only-shell'", installer)
        browsers = (ROOT / "Tests/InspectorContractTests/playwright-browsers.cjs").read_text()
        self.assertIn("'../../build/PlaywrightBrowsers'", browsers)

    def test_pnpm_store_caches_fall_back_after_lockfile_changes(self):
        workflows = (
            ROOT / ".github/workflows/source-checks.yml",
            ROOT / ".github/workflows/website-checks.yml",
        )
        for path in workflows:
            with self.subTest(workflow=path.name):
                workflow = path.read_text()
                cache = workflow.split("      - name: Cache pnpm store", 1)[1].split(
                    "\n      - name:", 1)[0]
                self.assertIn("restore-keys: |", cache)
                self.assertIn("pnpm-${{ runner.os }}-${{ runner.arch }}-", cache)

    def test_release_gate_requires_both_exact_production_workflows_and_zero_alerts(self):
        revision = "a" * 40
        valid = {"id": 9, "head_sha": revision, "head_branch": "production", "event": "push",
                 "status": "completed", "conclusion": "success"}
        for change in ({"head_sha": "b" * 40}, {"event": "pull_request"}, {"event": "workflow_dispatch"},
                       {"status": "in_progress"}, {"head_branch": "feature"}):
            self.assertEqual(RELEASE_CI.production_runs({"workflow_runs": [dict(valid, **change)]}, revision), [])
        full_push_jobs = {"jobs": [
            {"name": "CI required", "status": "completed", "conclusion": "success"},
            {"name": "Optional checks", "status": "completed", "conclusion": "success"},
            {"name": RELEASE_CI.FULL_PIPELINE_JOB, "status": "completed", "conclusion": "success"}]}
        for alerts in ([], [{"number": 1, "state": "open"}]):
            responses = [{"workflow_runs": []},
                         {"workflow_runs": [valid]},
                         full_push_jobs,
                         {"workflow_runs": [dict(valid, id=10, event="schedule")]},
                         {"jobs": [{"name": "Swift security required", "status": "completed", "conclusion": "success"}]},
                         alerts]
            with patch.object(RELEASE_CI, "api", side_effect=responses):
                if alerts:
                    with self.assertRaisesRegex(ValueError, "open code-scanning"):
                        RELEASE_CI.require_release_ci("arcusis/shaar", revision)
                else:
                    self.assertEqual(RELEASE_CI.require_release_ci("arcusis/shaar", revision),
                                     {"Source checks": 9, "Swift security": 10})
        with patch.object(RELEASE_CI, "api",
                          side_effect=[{"workflow_runs": []}, {"workflow_runs": [valid]}, {"jobs": []}]):
            with self.assertRaisesRegex(ValueError, "No successful merge-queue or full production"):
                RELEASE_CI.require_release_ci("arcusis/shaar", revision)
        swift_events = RELEASE_CI.SWIFT_SECURITY_EVENTS
        for event in ("schedule", "workflow_dispatch", "push"):
            run = dict(valid, event=event)
            self.assertEqual(RELEASE_CI.production_runs({"workflow_runs": [run]}, revision, swift_events), [run])
        for event in ("pull_request", "merge_group"):
            run = dict(valid, event=event)
            self.assertEqual(RELEASE_CI.production_runs({"workflow_runs": [run]}, revision, swift_events), [])

    def test_release_gate_accepts_failed_run_when_required_job_passed(self):
        revision = "a" * 40
        failed_run = {"id": 9, "head_sha": revision, "head_branch": "production", "event": "push",
                      "status": "completed", "conclusion": "failure"}
        advisory_failure = {"jobs": [
            {"name": "CI required", "status": "completed", "conclusion": "success"},
            {"name": "Engine simulations / Engine shard engine-1", "status": "completed", "conclusion": "failure"}]}
        with patch.object(RELEASE_CI, "api", side_effect=[{"workflow_runs": [failed_run]}, advisory_failure]):
            self.assertEqual(RELEASE_CI.require_workflow("arcusis/shaar", revision, "source-checks.yml",
                                                         {"CI required"}), 9)
        gate_failure = {"jobs": [{"name": "CI required", "status": "completed", "conclusion": "failure"}]}
        with patch.object(RELEASE_CI, "api", side_effect=[{"workflow_runs": [failed_run]}, gate_failure]):
            with self.assertRaisesRegex(ValueError, "No successful production source-checks.yml"):
                RELEASE_CI.require_workflow("arcusis/shaar", revision, "source-checks.yml", {"CI required"})

    def test_release_artifact_downloads_have_connection_and_total_timeouts(self):
        workflow = (ROOT / ".github/workflows/release.yml").read_text()
        validate = workflow.split("      - name: Validate appcast, update signature and public download\n", 1)[1]
        validate = validate.split("      - name: Require a newer build than the live feed", 1)[0]
        curl_commands = [line.strip() for line in validate.splitlines() if line.strip().startswith("curl ")]
        self.assertEqual(len(curl_commands), 2)
        for command in curl_commands:
            with self.subTest(command=command):
                self.assertIn("--connect-timeout 10", command)
                self.assertIn("--max-time 120", command)
                self.assertIn("--retry 3", command)
                self.assertIn("--retry-max-time 90", command)

    def test_release_gate_api_requests_are_bounded_and_report_timeouts(self):
        with patch.object(RELEASE_CI.subprocess, "check_output", return_value="{}") as command:
            self.assertEqual(RELEASE_CI.api("repos/arcusis/shaar/actions"), {})
        self.assertEqual(command.call_args.kwargs["timeout"], 60)
        with patch.object(
            RELEASE_CI.subprocess, "check_output",
            side_effect=RELEASE_CI.subprocess.TimeoutExpired(["gh", "api"], 60),
        ):
            with self.assertRaisesRegex(ValueError, "GitHub API request timed out after 60s"):
                RELEASE_CI.api("repos/arcusis/shaar/actions")

    def test_code_scanning_issue_sync_opens_reopens_and_closes_by_alert_number(self):
        def alert(number):
            return {"number": number, "html_url": f"https://example.invalid/{number}",
                    "rule": {"id": f"swift/rule-{number}", "description": "Rule", "security_severity_level": "high"},
                    "tool": {"name": "CodeQL"},
                    "most_recent_instance": {"location": {"path": "Sources/A.swift", "start_line": 3}}}

        def issue(number, alert_number, state):
            return {"number": number, "state": state, "title": f"[code-scanning #{alert_number}] Rule"}

        alerts = [alert(1), alert(2), alert(3)]
        issues = [issue(10, 1, "open"), issue(11, 2, "closed"), issue(12, 4, "open"), issue(13, 5, "closed"),
                  {"number": 14, "state": "open", "title": "Unrelated"}]
        to_create, to_reopen, to_close = SCANNING_ISSUES.plan(alerts, issues)
        self.assertEqual([a["number"] for a in to_create], [3])
        self.assertEqual([i["number"] for i in to_reopen], [11])
        self.assertEqual([i["number"] for i in to_close], [12])
        self.assertEqual(SCANNING_ISSUES.issue_title(alert(3)), "[code-scanning #3] Rule")
        body = SCANNING_ISSUES.issue_body(alert(3))
        self.assertIn("`swift/rule-3`", body)
        self.assertIn("`Sources/A.swift:3`", body)
        self.assertIn("high", body)

    def test_code_scanning_issue_sync_bounds_github_api_calls(self):
        with patch.object(SCANNING_ISSUES.subprocess, "check_output", return_value="[]") as check_output:
            self.assertEqual(SCANNING_ISSUES.gh("repos/arcusis/shaar/issues"), [])
        self.assertEqual(check_output.call_args.kwargs["timeout"], SCANNING_ISSUES.GH_API_TIMEOUT_SECONDS)
        self.assertGreater(SCANNING_ISSUES.GH_API_TIMEOUT_SECONDS, 0)

    def test_app_icon_changes_skip_website_jobs_but_logo_changes_keep_them(self):
        self.assertEqual(PLAN.select_stages(["Branding/shaar-logo.svg"], "pull_request"),
                         (False, True))
        self.assertEqual(PLAN.select_stages(["Branding/shaar-app-icon.svg"], "pull_request"),
                         (True, False))
        self.assertEqual(PLAN.select_stages([".github/workflows/ci-codeql.yml"], "pull_request"),
                         (True, False))
        self.assertEqual(PLAN.select_stages([".github/workflows/website-checks.yml"], "pull_request"),
                         (False, True))
        self.assertEqual(PLAN.select_stages([".github/workflows/ci-codeql.yml"], "pull_request", draft=True),
                         (False, False))
        self.assertEqual(PLAN.select_stages([".github/workflows/website-deploy.yml"], "pull_request", draft=True),
                         (False, True))
        self.assertFalse((ROOT / ".github/workflows/website-deploy.yml").exists())
        website_readme = (ROOT / "website/README.md").read_text()
        self.assertIn("Website deployment is manual", website_readme)
        self.assertIn("SITE_CHECK_ORIGIN=https://shaar.arcusis.com pnpm check:served", website_readme)

    def test_known_non_native_diffs_and_unknown_changes_select_required_coverage(self):
        for paths in (["Notebook/Note.md"], ["Notebook/probe.py"], ["README.md", "CONTRIBUTING.md"],
                      ["ThirdParty/Foo/README.md"]):
            self.assertEqual(PLAN.select_stages(paths, "pull_request"), (False, False))
        for paths in (["website/src/Page.svelte"], ["website/package.json", "Notebook/Note.md"],
                      [".github/assets/overview.png"], [".github/workflows/website-deploy.yml"]):
            self.assertEqual(PLAN.select_stages(paths, "pull_request"), (False, True))
            self.assertEqual(PLAN.select_stages(paths, "merge_group"), (False, True))
        for paths in (None, [], ["unclassified-input"]):
            self.assertTrue(PLAN.select_stages(paths, "pull_request")[0])
        self.assertEqual(PLAN.select_stages(["Sources/App.swift"], "pull_request"), (True, False))
        self.assertEqual(PLAN.select_stages(["Design/shaar_engine.h"], "pull_request"), (True, False))
        self.assertEqual(PLAN.select_stages(["Sources/X.md"], "pull_request"), (True, False))
        self.assertEqual(PLAN.select_stages(["Design/Mockup.sketch", "Sources/App.swift"], "pull_request"),
                         (True, False))
        self.assertEqual(PLAN.select_stages(["scripts/tool.py"], "pull_request"), (True, False))
        for event in ("push", "schedule", "workflow_dispatch"):
            self.assertEqual(PLAN.select_stages(["Notebook/Note.md"], event), (True, True))

    def test_swift_codeql_is_planned_only_for_production_push_and_schedule(self):
        self.assertTrue(PLAN.runs_swift_codeql("push", "refs/heads/production"))
        self.assertTrue(PLAN.runs_swift_codeql("schedule", "refs/heads/production"))
        self.assertFalse(PLAN.runs_swift_codeql("push", "refs/heads/feat/native-x"))
        for event in ("pull_request", "merge_group", "workflow_dispatch"):
            self.assertFalse(PLAN.runs_swift_codeql(event, "refs/heads/production"))

    def test_only_pull_requests_use_the_fast_lane(self):
        self.assertTrue(PLAN.uses_fast_lane("pull_request"))
        for event in ("merge_group", "push", "schedule", "workflow_dispatch"):
            self.assertFalse(PLAN.uses_fast_lane(event))

    def test_draft_pull_requests_skip_native_stages_and_preserve_website_checks(self):
        for paths in (None, []):
            self.assertEqual(PLAN.select_stages(paths, "pull_request", draft=True), (False, True))
        for paths in (["Sources/App.swift"], ["unclassified-input"]):
            self.assertEqual(PLAN.select_stages(paths, "pull_request", draft=True), (False, False))
        self.assertEqual(PLAN.select_stages(["website/src/Page.svelte"], "pull_request", draft=True),
                         (False, True))
        self.assertEqual(PLAN.select_stages(["Sources/App.swift"], "pull_request"), (True, False))
        self.assertEqual(PLAN.select_stages(["Sources/App.swift"], "merge_group", draft=True),
                         (True, False))
        needs = self.results(native="skipped")
        needs["basic-browsing"]["result"] = "skipped"
        self.assertEqual(GATE.gate_errors(needs, False, False, browsing=False), [])
        self.assertTrue(GATE.gate_errors(needs, True, False, browsing=True))

    def test_draft_pull_request_event_outputs_reduced_plan(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "event.json").write_text(json.dumps({"pull_request": {
                "draft": True, "base": {"sha": "b" * 40},
            }}))
            env = {"GITHUB_EVENT_PATH": str(root / "event.json"), "GITHUB_EVENT_NAME": "pull_request",
                   "GITHUB_SHA": "c" * 40, "GITHUB_OUTPUT": str(root / "output"),
                   "GITHUB_STEP_SUMMARY": str(root / "summary")}
            with patch.dict(os.environ, env), patch.object(PLAN.subprocess, "run") as command:
                command.return_value.returncode = 0
                command.return_value.stdout = b"Sources/App.swift\0"
                PLAN.main()
            self.assertIn("full=false", (root / "output").read_text())
            self.assertIn(f"xcode_runner={PLAN.load_pin().runner}\n", (root / "output").read_text())
            self.assertIn("quick=false", (root / "output").read_text())
            self.assertIn("| Draft pull request | True |", (root / "summary").read_text())

    def test_external_fork_uses_hosted_runner_and_image_xcode_for_abi_checks(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            event = {"pull_request": {"head": {"repo": {"fork": True}}, "base": {"sha": "b" * 40}}}
            (root / "event.json").write_text(json.dumps(event))
            env = {"GITHUB_EVENT_PATH": str(root / "event.json"), "GITHUB_EVENT_NAME": "pull_request",
                   "GITHUB_OUTPUT": str(root / "output"), "GITHUB_STEP_SUMMARY": str(root / "summary")}
            with patch.dict(os.environ, env, clear=True), patch.object(PLAN.subprocess, "run") as command:
                command.return_value.returncode = 0
                command.return_value.stdout = b"Sources/ChromiumBridge/Bridge.mm\0"
                self.assertEqual(PLAN.main(), 0)
            output = (root / "output").read_text()
            self.assertIn("quick=true", output)
            self.assertIn("full=false", output)
            self.assertIn("abi_contract=true", output)
            self.assertIn("xcode_runner=macos-26", output)
            self.assertIn("shipping_guard=true", output)
            setup = (ROOT / ".github/actions/ci-setup/action.yml").read_text()
            self.assertIn("!(github.event_name == 'pull_request' && github.event.pull_request.head.repo.fork)", setup)

    def test_website_gate_rejects_unexpected_skip_or_missing_result(self):
        needs = self.results(native="skipped")
        self.assertTrue(GATE.gate_errors(needs, False, False, True))
        needs["website"] = {"result": "skipped"}
        self.assertTrue(GATE.gate_errors(needs, False, False, True))
        needs["website"] = {"result": "success"}
        self.assertEqual(GATE.gate_errors(needs, False, False, True), [])

    def test_new_branch_push_uses_immutable_production_merge_base(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "event.json").write_text(json.dumps({"before": "0" * 40}))
            env = {"GITHUB_EVENT_PATH": str(root / "event.json"), "GITHUB_EVENT_NAME": "push",
                   "GITHUB_SHA": "c" * 40, "GITHUB_OUTPUT": str(root / "output"),
                   "GITHUB_STEP_SUMMARY": str(root / "summary")}
            with (patch.dict(os.environ, env),
                  patch.object(PLAN.subprocess, "check_output", return_value="b" * 40 + "\n") as baseline,
                  patch.object(PLAN.subprocess, "run") as command):
                command.return_value.returncode = 0
                command.return_value.stdout = b"Sources/ArcusisBrowser/InspectorPanel.swift\0"
                PLAN.main()
            baseline.assert_called_once_with(["git", "merge-base", "origin/production", "HEAD"], text=True)
            self.assertEqual(command.call_args.args[0], ["git", "diff", "--name-only", "-z", "b" * 40, "HEAD"])
            self.assertIn("full=true", (root / "output").read_text())
            self.assertIn("base=" + "b" * 40, (root / "output").read_text())

    def test_ci_git_path_inventories_preserve_non_utf8_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with (patch.object(PINS, "ROOT", root),
                  patch.object(PINS.subprocess, "check_output", return_value=bytes([255]) + b"-script.sh\0")):
                self.assertEqual(PINS.tracked_shell_files(), ["\udcff-script.sh"])
            from ci_support import swift_source_files
            with patch("ci_support.subprocess.check_output", return_value=b"Sources/\xff.swift\0"):
                self.assertEqual(swift_source_files(root), {"Sources/\udcff.swift"})

    def test_non_utf8_diff_paths_select_full_checks_instead_of_crashing_planning(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "event.json").write_text(json.dumps({"merge_group": {"base_sha": "b" * 40}}))
            env = {"GITHUB_EVENT_PATH": str(root / "event.json"), "GITHUB_EVENT_NAME": "merge_group",
                   "GITHUB_SHA": "c" * 40, "GITHUB_OUTPUT": str(root / "output"),
                   "GITHUB_STEP_SUMMARY": str(root / "summary")}
            with (patch.dict(os.environ, env), patch.object(PLAN.subprocess, "run") as command):
                command.return_value.returncode = 0
                command.return_value.stdout = b"unclassified-\xff.swift\0"
                PLAN.main()
            self.assertIn("full=true", (root / "output").read_text())

    def test_existing_branch_push_preserves_before_sha(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "event.json").write_text(json.dumps({"before": "a" * 40}))
            env = {"GITHUB_EVENT_PATH": str(root / "event.json"), "GITHUB_EVENT_NAME": "push",
                   "GITHUB_SHA": "c" * 40, "GITHUB_OUTPUT": str(root / "output"),
                   "GITHUB_STEP_SUMMARY": str(root / "summary")}
            with (patch.dict(os.environ, env),
                  patch.object(PLAN.subprocess, "check_output") as baseline,
                  patch.object(PLAN.subprocess, "run") as command):
                command.return_value.returncode = 0
                command.return_value.stdout = b"README.md\0"
                PLAN.main()
            baseline.assert_not_called()
            self.assertIn("full=true", (root / "output").read_text())
            self.assertIn("base=" + "a" * 40, (root / "output").read_text())

    def test_diff_failure_warns_when_falling_back_to_full_ci(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "event.json").write_text(json.dumps({"before": "a" * 40}))
            env = {"GITHUB_EVENT_PATH": str(root / "event.json"), "GITHUB_EVENT_NAME": "push",
                   "GITHUB_SHA": "c" * 40, "GITHUB_OUTPUT": str(root / "output"),
                   "GITHUB_STEP_SUMMARY": str(root / "summary")}
            with (patch.dict(os.environ, env),
                  patch.object(PLAN.subprocess, "run", return_value=SimpleNamespace(returncode=128)),
                  patch("sys.stderr", new=io.StringIO()) as errors):
                PLAN.main()
            self.assertIn("git diff exited 128", errors.getvalue())
            self.assertIn("selecting the full CI plan", errors.getvalue())
            self.assertIn("full=true", (root / "output").read_text())

    def test_probe_count_normalizes_dispatch_strings_before_typed_workflow_call(self):
        for value in (1, "1", 10, "10"):
            self.assertEqual(PLAN.iteration_count({"inputs": {"probe_iterations": value}}, "workflow_dispatch"), int(value))
        for value in (0, "0", 11, -1, "1.5", True, "invalid"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                PLAN.iteration_count({"inputs": {"probe_iterations": value}}, "workflow_dispatch")
        self.assertEqual(PLAN.iteration_count({}, "schedule"), 3)
        self.assertEqual(PLAN.iteration_count({}, "pull_request"), 1)

    def test_merge_group_concurrency_key_uses_validated_pull_request_number(self):
        event = {"merge_group": {"head_ref": "gh-readonly-queue/production/pr-378-" + "a" * 40}}
        self.assertEqual(PLAN.merge_group_pr_number(event, "merge_group"), "378")
        real_event = {"merge_group": {"head_ref": (
            "refs/heads/gh-readonly-queue/production/pr-448-"
            "09c679deb204edf116007c1db51f88a1bac39a56"
        )}}
        self.assertEqual(PLAN.merge_group_pr_number(real_event, "merge_group"), "448")
        self.assertEqual(PLAN.merge_group_pr_number({}, "pull_request"), "")
        malformed_refs = (
            "gh-readonly-queue/production/pr-378-short",
            "refs/heads/other/pr-378-" + "a" * 40,
            "gh-readonly-queue/production/pr-nope-" + "a" * 40,
        )
        for head_ref in malformed_refs:
            with self.subTest(head_ref=head_ref):
                self.assertEqual(PLAN.merge_group_pr_number(
                    {"merge_group": {"head_ref": head_ref}}, "merge_group"), "")

    def test_merge_group_compares_synthetic_head_to_immutable_base_and_fails_open_to_full_work(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "event.json").write_text(json.dumps({"merge_group": {
                "base_sha": "b" * 40,
                "head_ref": "gh-readonly-queue/production/pr-378-" + "c" * 40,
            }}))
            env = {"GITHUB_EVENT_PATH": str(root / "event.json"), "GITHUB_EVENT_NAME": "merge_group",
                   "GITHUB_SHA": "c" * 40, "GITHUB_OUTPUT": str(root / "output"),
                   "GITHUB_STEP_SUMMARY": str(root / "summary")}
            with patch.dict(os.environ, env), patch.object(PLAN.subprocess, "run") as command:
                command.return_value.returncode = 128
                PLAN.main()
            self.assertEqual(command.call_args.args[0], ["git", "diff", "--name-only", "-z", "b" * 40, "HEAD"])
            self.assertIn("full=true", (root / "output").read_text())
            self.assertIn("base=" + "b" * 40, (root / "output").read_text())
            self.assertIn("queue_pr=378", (root / "output").read_text())

    def test_unparseable_merge_group_ref_disables_only_cancellation_grouping(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "event.json").write_text(json.dumps({"merge_group": {
                "base_sha": "b" * 40,
                "head_ref": "refs/heads/gh-readonly-queue/production/pr-448-invalid",
            }}))
            env = {"GITHUB_EVENT_PATH": str(root / "event.json"), "GITHUB_EVENT_NAME": "merge_group",
                   "GITHUB_SHA": "c" * 40, "GITHUB_OUTPUT": str(root / "output"),
                   "GITHUB_STEP_SUMMARY": str(root / "summary")}
            with patch.dict(os.environ, env), patch.object(PLAN.subprocess, "run") as command:
                command.return_value.returncode = 128
                PLAN.main()
            output = (root / "output").read_text()
            self.assertIn("full=true", output)
            self.assertIn("queue_pr=\n", output)
            self.assertEqual(GATE.gate_errors(self.results(), True, False), [])

    def results(self, native="success", nightly="skipped"):
        results = {name: {"result": "success"} for name in ("plan", "fast", "dependency-review")}
        results.update({name: {"result": native} for name in (
            "python-tests", "build", "text", "coverage", "localization",
            "private-window", "shipping", "appstore", "codeql", "inspector-contracts", "basic-browsing",
            "shaar-engine-simulation",
        )})
        results.update({name: {"result": nightly} for name in ("sanitizers", "scale-benchmark", "dead-code")})
        results["codeql"] = {"result": "success"}
        return results

    def test_full_pipeline_rejects_failed_cancelled_skipped_or_missing_stage(self):
        for stage in ("private-window", "shaar-engine-simulation", "localization", "appstore",
                      "inspector-contracts", "basic-browsing"):
            for result in ("failure", "cancelled", "skipped", None):
                with self.subTest(stage=stage, result=result):
                    needs = self.results()
                    if result is None:
                        del needs[stage]
                    else:
                        needs[stage]["result"] = result
                    self.assertTrue(GATE.gate_errors(needs, True, False, browsing=stage == "basic-browsing"))

    def test_advisory_stage_failure_reports_without_blocking(self):
        needs = self.results()
        needs["localization"]["result"] = "failure"
        self.assertIn("localization: failure", GATE.gate_errors(needs, True, False))
        self.assertEqual(GATE.gate_errors(needs, True, False, advisory={"localization"}), [])
        self.assertEqual(GATE.advisory_stages(" engine, ,visuals "), {"engine", "visuals"})
        self.assertEqual(GATE.advisory_stages(None), set())

    def run_gate(self, needs, advisory, browsing=False):
        """The exit status, the log and the summary of the gate for a full run."""
        with tempfile.TemporaryDirectory() as directory:
            summary = Path(directory) / "summary"
            environment = {"CI_NEEDS": json.dumps(needs), "CI_FULL": "true", "CI_NIGHTLY": "false",
                           "CI_BROWSING": str(browsing).lower(),
                           "CI_ADVISORY_STAGES": advisory, "GITHUB_STEP_SUMMARY": str(summary)}
            with patch.dict(os.environ, environment, clear=True), patch("sys.stdout", io.StringIO()) as log:
                status = GATE.main()
            return status, log.getvalue(), summary.read_text()

    def test_browsing_remains_independently_blocking_on_the_shared_runner(self):
        needs = self.results()
        del needs["basic-browsing"]
        for result in ("success", "failure", "skipped", "cancelled", ""):
            with self.subTest(result=result):
                needs["localization"]["outputs"] = {"browsing": result}
                status, _, summary = self.run_gate(needs, "localization", browsing=True)
                self.assertEqual(status, int(result != "success"))
                self.assertIn(f"| basic-browsing | {result or 'missing'} |", summary)

    def test_advisory_stage_that_did_not_pass_is_a_warning(self):
        for result in ("failure", "cancelled", "skipped"):
            with self.subTest(result=result):
                needs = self.results()
                needs["localization"]["result"] = result
                status, log, summary = self.run_gate(needs, "localization")
                self.assertEqual(status, 0)
                self.assertRegex(log, rf"\A::warning title=[^:]+::localization: {result}\..*\n\Z")
                self.assertIn(f"[!WARNING]\n> Not passed, but not blocking: localization: {result}\n", summary)
                self.assertNotIn("All selected stages passed", summary)

    def test_gate_warns_of_nothing_without_a_failed_advisory_stage(self):
        status, log, summary = self.run_gate(self.results(), "engine,visuals")
        self.assertEqual((status, log), (0, ""))
        self.assertNotIn("WARNING", summary)
        blocked = self.results()
        blocked["build"]["result"] = "failure"
        status, log, summary = self.run_gate(blocked, "engine,build")
        self.assertEqual((status, log), (1, "build: failure\n"))
        self.assertNotIn("WARNING", summary)

    def run_nightly(self, *answers):
        """The exit status, the log and the summary when GitHub gives these answers."""
        with tempfile.TemporaryDirectory() as directory:
            summary = Path(directory) / "summary"
            environment = {"GITHUB_REPOSITORY": "arcusis/shaar", "GITHUB_STEP_SUMMARY": str(summary)}
            with (patch.dict(os.environ, environment, clear=True), patch("sys.stdout", io.StringIO()) as log,
                  patch.object(NIGHTLY, "github_api", side_effect=answers)):
                status = NIGHTLY.main()
            return status, log.getvalue(), summary.read_text() if summary.exists() else ""

    def test_red_nightly_run_is_a_warning_that_names_its_failed_jobs(self):
        run = {"id": 9, "conclusion": "failure", "created_at": "2026-01-02T01:27:00Z", "html_url": "https://run/9"}
        jobs = [{"name": "CI required", "conclusion": "failure"}, {"name": "Fast", "conclusion": "success"},
                {"name": "Website", "conclusion": "skipped"}, {"name": "Sanitizer", "conclusion": "cancelled"}]
        named = "CI required: failure, Sanitizer: cancelled. https://run/9\n"
        status, log, summary = self.run_nightly({"workflow_runs": [run]}, {"jobs": jobs})
        self.assertEqual((status, log),
                         (0, f"::warning title=The nightly run of 2026-01-02 did not pass::{named}"))
        self.assertIn(f"> [!WARNING]\n> The nightly run of 2026-01-02 did not pass. This does not block the merge.\n"
                      f"> {named}", summary)
        status, log, _ = self.run_nightly({"workflow_runs": [dict(run, conclusion="cancelled")]}, {"jobs": []})
        self.assertEqual((status, log.split("::")[-1]), (0, "cancelled. https://run/9\n"))

    def test_green_nightly_run_is_no_warning(self):
        self.assertEqual(self.run_nightly({"workflow_runs": [{"id": 9, "conclusion": "success"}]}),
                         (0, "The last nightly run passed.\n", ""))

    def test_failed_question_about_the_nightly_run_says_so_and_blocks_nothing(self):
        refused = subprocess.CalledProcessError(1, ["gh", "api"])
        red = {"workflow_runs": [{"id": 9, "conclusion": "failure"}]}
        for answers in ([refused], [ValueError("timed out\nafter 20s")], [FileNotFoundError("gh")], [{}], [[]],
                        [{"workflow_runs": []}], [red, refused], [red, {"jobs": [{}]}]):
            with self.subTest(answers=answers):
                status, log, summary = self.run_nightly(*answers)
                self.assertEqual(status, 0)
                self.assertRegex(log, r"\A::warning title=The last nightly run could not be checked::.+\n\Z")
                self.assertIn("could not be checked. This does not block the merge.", summary)

    def test_nightly_warning_cannot_fail_or_hold_up_the_planning_job(self):
        workflow = (ROOT / ".github/workflows/source-checks.yml").read_text()
        plan = workflow.split("  plan:\n", 1)[1].split("\n  inspector-contracts:\n", 1)[0]
        last = plan.split("      - name: ")[-1]
        self.assertIn("run: python3 scripts/ci-nightly.py", last)
        self.assertIn("if: github.event_name == 'merge_group'\n", last)
        self.assertIn("continue-on-error: true\n", last)
        self.assertIn("timeout-minutes: 1\n", last)
        self.assertLess(2 * NIGHTLY.LOOKUP_SECONDS, 60)
        self.assertIn("actions: read\n", plan)

    def test_core_stages_can_never_be_advisory(self):
        for stage in ("fast", "dependency-review", "codeql", "build", "text", "private-window"):
            with self.subTest(stage=stage):
                needs = self.results()
                needs[stage]["result"] = "failure"
                self.assertTrue(GATE.gate_errors(needs, True, False, advisory={stage}))

    def test_ci_gate_rejects_unclassified_workflow_jobs(self):
        needs = self.results()
        needs["new-stage"] = {"result": "failure"}
        self.assertIn("new-stage: not classified by CI required gate",
                      GATE.gate_errors(needs, True, False))

    def test_cancelled_stale_merge_group_fails_gate_but_replacement_can_pass(self):
        stale = self.results()
        stale["private-window"]["result"] = "cancelled"
        self.assertIn("private-window: cancelled", GATE.gate_errors(stale, True, False))
        replacement = self.results()
        self.assertEqual(GATE.gate_errors(replacement, True, False), [])

    def test_docs_skip_native_but_never_skip_fast_gates(self):
        needs = self.results(native="skipped")
        needs["basic-browsing"]["result"] = "skipped"
        self.assertEqual(GATE.gate_errors(needs, False, False), [])
        for stage in ("fast", "dependency-review", "codeql"):
            with self.subTest(stage=stage):
                changed = {name: dict(result) for name, result in needs.items()}
                changed[stage]["result"] = "skipped"
                self.assertTrue(GATE.gate_errors(changed, False, False))

    def test_nightly_requires_deep_checks(self):
        self.assertTrue(GATE.gate_errors(self.results(), True, True))
        self.assertEqual(GATE.gate_errors(self.results(nightly="success"), True, True), [])
        for result in ("failure", "skipped", "cancelled", None):
            needs = self.results(nightly="success")
            if result is None:
                del needs["scale-benchmark"]
            else:
                needs["scale-benchmark"]["result"] = result
            self.assertEqual(GATE.gate_errors(needs, True, True, advisory={"scale-benchmark"}),
                             [f"scale-benchmark: {result or 'missing'}"])

    def test_known_documentation_paths_skip_native_stages(self):
        self.assertTrue(PLAN.documentation_only(["README.md", "Notebook/_INDEX_Main.md",
                                                 "ThirdParty/Foo/README.md"]))
        for paths in ([], ["scripts/tool.py"], [".github/workflows/ci.yml"],
                      ["Notebook/Note.md", "Package.resolved"], ["Design/shaar_engine.h"],
                      ["Sources/X.md"], ["Tests/Fixture.md"], ["ThirdParty/README.md"],
                      ["ThirdParty/Foo/README.txt"]):
            self.assertFalse(PLAN.documentation_only(paths))


class CoverageGateTests(unittest.TestCase):
    def test_coverage_report_reader_identifies_missing_and_malformed_inputs(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            with self.assertRaisesRegex(ValueError, "base coverage report"):
                COVERAGE.load_report(root / "missing.json", "base")
            malformed = root / "malformed.json"
            malformed.write_text("{")
            with self.assertRaisesRegex(ValueError, "candidate coverage report"):
                COVERAGE.load_report(malformed, "candidate")
            malformed.write_bytes(b"\xff\xfe")
            with self.assertRaisesRegex(ValueError, "Cannot read base coverage report"):
                COVERAGE.load_report(malformed, "base")

    def test_parallel_coverage_reports_require_matching_toolchain_and_revision(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            candidate = root / "build/ci/unit"
            baseline = root / "build/ci/coverage-base"
            candidate.mkdir(parents=True)
            baseline.mkdir(parents=True)
            metadata = {"toolchain": "swift-toolchain", "revision": "a" * 40}
            (candidate / "metadata.json").write_text(json.dumps(metadata))
            (baseline / "metadata.json").write_text(json.dumps(metadata))
            checks = SimpleNamespace(run=lambda *_: 0)
            with patch.object(STAGES, "ROOT", root), patch.dict(os.environ, GITHUB_SHA="a" * 40, CI_BASE_SHA="a" * 40):
                STAGES.compare_coverage(checks)
                for changed in ({"toolchain": "other"}, {"revision": "b" * 40}):
                    (baseline / "metadata.json").write_text(json.dumps(metadata | changed))
                    with self.assertRaises(ValueError):
                        STAGES.compare_coverage(checks)
                with patch.dict(os.environ, CI_BASE_SHA="b" * 40):
                    STAGES.compare_coverage(checks)
                (candidate / "metadata.json").write_bytes(b"\xff\xfe")
                with self.assertRaisesRegex(ValueError, "Cannot read candidate coverage metadata"):
                    STAGES.compare_coverage(checks)

    def test_cached_profiles_are_removed_only_inside_expected_scratch_directory(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            coverage = root / "scratch/debug/codecov/coverage.json"
            coverage.parent.mkdir(parents=True)
            coverage.with_suffix(".profraw").write_text("stale")
            with patch.object(STAGES.subprocess, "check_output", return_value=str(coverage)):
                self.assertEqual(STAGES.prepare_coverage(root, "scratch"), coverage)
            self.assertFalse(coverage.parent.exists())
            foreign = root / "foreign/codecov/coverage.json"
            foreign.parent.mkdir(parents=True)
            with patch.object(STAGES.subprocess, "check_output", return_value=str(foreign)), self.assertRaises(ValueError):
                STAGES.prepare_coverage(root, "scratch")
            self.assertTrue(foreign.parent.exists())

    def report(self, app=(4, 10), core=(8, 10)):
        return {"type": "llvm.coverage.json.export", "data": [{"files": [
            {"filename": f"/checkout/Sources/{module}/File.swift",
             "summary": {"lines": {"covered": counts[0], "count": counts[1]}}}
            for module, counts in (("ArcusisBrowser", app), ("BrowserCore", core))
        ]}]}

    def test_aggregate_improvement_does_not_hide_core_regression(self):
        base = COVERAGE.module_coverage(self.report())
        candidate = COVERAGE.module_coverage(self.report(app=(10, 10), core=(7, 10)))
        self.assertEqual(len(COVERAGE.regressions(base, candidate)), 1)
        self.assertIn("BrowserCore", COVERAGE.regressions(base, candidate)[0])

    def test_equal_ratio_and_improvement_pass(self):
        self.assertEqual(COVERAGE.regressions({"BrowserCore": (8, 10)}, {"BrowserCore": (16, 20)}), [])
        self.assertEqual(COVERAGE.regressions({"BrowserCore": (8, 10)}, {"BrowserCore": (9, 10)}), [])

    def test_engine_only_browsing_smoke_is_excluded_from_unit_coverage(self):
        report = self.report()
        report["data"][0]["files"] += [
            {"filename": "/checkout/Sources/ShaarVerification/BasicBrowsingProbe.swift",
             "summary": {"lines": {"covered": 0, "count": 168}}},
            {"filename": "/checkout/Sources/ShaarVerification/EngineProbe.swift",
             "summary": {"lines": {"covered": 0, "count": 1093}}},
        ]
        coverage = COVERAGE.module_coverage(report)
        self.assertEqual(coverage["ShaarVerification"], (0, 1093))

    def test_shaar_first_tab_simulation_is_excluded_from_unit_coverage(self):
        report = self.report()
        report["data"][0]["files"] += [
            {"filename": "/checkout/Sources/ShaarVerification/ShaarFirstTabProbe.swift",
             "summary": {"lines": {"covered": 0, "count": 158}}},
            {"filename": "/checkout/Sources/ShaarVerification/EngineProbe.swift",
             "summary": {"lines": {"covered": 967, "count": 17929}}},
        ]
        self.assertEqual(COVERAGE.module_coverage(report)["ShaarVerification"], (967, 17929))

    def test_timing_noise_passes_but_real_drop_fails(self):
        base = {"ArcusisBrowser": (22697, 36330)}
        self.assertEqual(COVERAGE.regressions(base, {"ArcusisBrowser": (22694, 36330)}), [])
        self.assertEqual(len(COVERAGE.regressions(base, {"ArcusisBrowser": (22680, 36330)})), 1)

    def test_missing_malformed_and_duplicate_source_data_fail(self):
        reports = [
            {},
            {"type": "llvm.coverage.json.export", "data": [{"files": []}]},
            {"type": "llvm.coverage.json.export", "data": [{}]},
            {"type": "llvm.coverage.json.export", "data": [{"files": [
                {"filename": "/checkout/Sources/ArcusisBrowser/File.swift"},
            ]}]},
            self.report(core=(11, 10)),
        ]
        duplicated = self.report()
        duplicated["data"][0]["files"].append(duplicated["data"][0]["files"][0])
        reports.append(duplicated)
        for report in reports:
            with self.subTest(report=report), self.assertRaises(ValueError):
                COVERAGE.module_coverage(report)

    def test_engine_only_private_host_probe_is_excluded_from_unit_coverage(self):
        report = self.report()
        report["data"][0]["files"].extend([
            {"filename": "/checkout/Sources/ShaarVerification/PrivateProductHostProbe.swift",
             "summary": {"lines": {"covered": 1, "count": 259}}},
            {"filename": "/checkout/Sources/ShaarVerification/PrivateWindowProbe.swift",
             "summary": {"lines": {"covered": 20, "count": 30}}},
        ])
        self.assertEqual(COVERAGE.module_coverage(report)["ShaarVerification"], (20, 30))

    def test_native_private_page_replacement_uses_engine_coverage(self):
        report = self.report()
        report["data"][0]["files"].extend([
            {"filename": "/checkout/Sources/ArcusisBrowser/PrivateBrowserWindow.swift",
             "summary": {"lines": {"covered": 6, "count": 10}}},
            {"filename": "/checkout/Sources/ArcusisBrowser/PrivatePageSession.swift",
             "summary": {"lines": {"covered": 2, "count": 10}}},
            {"filename": "/checkout/Sources/ArcusisBrowser/BrowserWindow.swift",
             "summary": {"lines": {"covered": 3, "count": 10}}},
        ])
        self.assertEqual(COVERAGE.module_coverage(report)["ArcusisBrowser"], (7, 20))

    def compare(self, base: dict, candidate: dict, sources: tuple | None = None) -> tuple[int, str]:
        """Runs the script with these lines by file. The sources of the candidate are the files of its
        report, or the given ones."""
        core = {"BrowserCore/Core.swift": (8, 10)}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for path in (*core, *(candidate if sources is None else sources)):
                file = root / "Sources" / path
                file.parent.mkdir(parents=True, exist_ok=True)
                file.touch()
            arguments = ["check-coverage.py"]
            for label, files in (("base", base), ("candidate", candidate)):
                report = root / f"{label}.json"
                report.write_text(json.dumps({"type": "llvm.coverage.json.export", "data": [{"files": [
                    {"filename": f"/checkout/Sources/{path}",
                     "summary": {"lines": {"covered": covered, "count": count}}}
                    for path, (covered, count) in (core | files).items()]}]}))
                arguments += [f"--{label}", str(report)]
            with (patch.object(COVERAGE, "SOURCES", root / "Sources"), patch.object(sys, "argv", arguments),
                  redirect_stdout(io.StringIO()) as output):
                return COVERAGE.main(), output.getvalue()

    # The average of these two files is 70 percent.
    TESTED, WEAK = {"ArcusisBrowser/Tested.swift": (100, 100)}, {"ArcusisBrowser/Weak.swift": (40, 100)}

    def test_deleting_well_tested_code_is_not_a_loss_of_coverage(self):
        status, output = self.compare(self.TESTED | self.WEAK, self.WEAK)
        self.assertEqual(status, 0, output)
        self.assertIn("ArcusisBrowser: deleted files do not count in the base, 140/200 to 40/100 lines", output)

    def test_lost_tests_still_fail_beside_a_deleted_file(self):
        status, output = self.compare(self.TESTED | self.WEAK, {"ArcusisBrowser/Weak.swift": (39, 100)})
        self.assertEqual(status, 1)
        self.assertIn("Coverage regression: ArcusisBrowser: 40/100 to 39/100", output)

    def test_untested_new_file_fails_in_place_of_a_deleted_tested_one(self):
        new = {"ArcusisBrowser/New.swift": (0, 100)}
        self.assertEqual(self.compare(self.TESTED | self.WEAK, self.WEAK | new)[0], 1)

    def test_moved_file_counts_as_new_and_has_to_reach_the_average_of_the_rest(self):
        for covered, expected in ((40, 0), (39, 1)):
            moved = {"ArcusisBrowser/Folder/Tested.swift": (covered, 100)}
            with self.subTest(covered=covered):
                self.assertEqual(self.compare(self.TESTED | self.WEAK, self.WEAK | moved)[0], expected)

    def test_file_that_exists_and_is_missing_from_the_report_still_counts(self):
        status, output = self.compare(self.TESTED | self.WEAK, self.WEAK, sources=(*self.TESTED, *self.WEAK))
        self.assertEqual(status, 1)
        self.assertIn("Coverage regression: ArcusisBrowser: 140/200 to 40/100", output)
        self.assertNotIn("deleted files", output)

    def test_module_without_any_file_left_still_fails(self):
        probe = {"ShaarVerification/Probe.swift": (5, 10)}
        status, output = self.compare(self.WEAK | probe, self.WEAK)
        self.assertEqual(status, 1)
        self.assertIn("Coverage regression: ShaarVerification: 5/10 to 0/0", output)
        # With only new files or files without lines beside it, the whole base counts as before.
        for left in ({"ShaarVerification/Other.swift": (4, 10)}, {"ShaarVerification/Empty.swift": (0, 0)}):
            with self.subTest(left=left):
                base = self.WEAK | probe | {"ShaarVerification/Empty.swift": (0, 0)}
                self.assertEqual(self.compare(base, self.WEAK | left)[0], 1)


class SupplyChainTests(unittest.TestCase):
    def test_installer_refuses_symlinked_tool_output_without_overwriting_target(self):
        with tempfile.TemporaryDirectory() as directory, tempfile.TemporaryDirectory() as outside:
            root = Path(directory)
            target = Path(outside) / "sentinel"
            target.write_bytes(b"keep")
            output = root / "actionlint"
            output.symlink_to(target)
            with self.assertRaisesRegex(ValueError, "symlinked tool output"):
                INSTALL.write_binary(output, b"replace", True)
            self.assertEqual(target.read_bytes(), b"keep")

    def test_installer_refuses_symlinked_output_directory(self):
        with tempfile.TemporaryDirectory() as directory, tempfile.TemporaryDirectory() as outside:
            root = Path(directory)
            target = Path(outside) / "actionlint"
            output_directory = root / "tools"
            output_directory.symlink_to(outside, target_is_directory=True)
            with self.assertRaisesRegex(ValueError, "symlinked tool output"):
                INSTALL.write_binary(
                    output_directory / "actionlint", b"replace", True, output_directory
                )
            self.assertFalse(target.exists())

    def test_sbom_rejects_symlinked_output_paths_without_touching_targets(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            output = root / "shipping"
            output.mkdir()
            for name in ("Shaar-unsigned-candidate.zip", "sbom.spdx.json", "symlinks.json", "candidate.sha256"):
                with self.subTest(name=name):
                    target = root / f"outside-{name}"
                    target.write_text("preserve this", encoding="utf-8")
                    path = output / name
                    path.symlink_to(target)

                    with self.assertRaisesRegex(ValueError, "SBOM output path must not be a symlink"):
                        SBOM.validate_output_paths(output)

                    self.assertEqual(target.read_text(encoding="utf-8"), "preserve this")
                    path.unlink()

    def test_spdx_inventory_rejects_symlinked_app_root(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            app = root / "outside-app"
            app.mkdir()
            (app / "Main").write_bytes(b"external executable")
            link = root / "Shaar.app"
            link.symlink_to(app, target_is_directory=True)
            with self.assertRaisesRegex(ValueError, "inventory root is not a regular directory"):
                SBOM.inventory_files(link)

    def test_generated_directory_exclusions_never_cover_nested_source_paths(self):
        config = tomllib.loads((ROOT / ".gitleaks.toml").read_text())
        patterns = config["allowlists"][0]["paths"]
        for path in (".git/objects/a", ".build/product", ".venv/package.py", "build/EngineCache/archive"):
            self.assertTrue(any(re.search(pattern, path) for pattern in patterns), path)
        for path in ("Sources/build/Probe.swift", "scripts/build/check.sh", "Tests/.venv/fixture.py", "build.swift"):
            self.assertFalse(any(re.search(pattern, path) for pattern in patterns), path)

    def test_spdx_file_checksums_and_package_verification_cover_real_files_only(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            app = root / "Shaar.app"
            app.mkdir()
            (app / "Main").write_bytes(b"executable")
            (app / "Resource").write_bytes(b"resource")
            (app / "Alias").symlink_to("Main")
            candidate = root / "candidate.zip"
            candidate.write_bytes(b"authored candidate")
            pin = {
                "schemaVersion": 1, "sourceKind": "shaar",
                "releaseTag": "engine-1.2.3-shaar.1",
                "asset": "ShaarEngine-1.2.3-shaar.1.tar.xz", "sha256": "a" * 64,
            }
            document, links = SBOM.build_document(app, candidate, "b" * 40, pin, [])
            self.assertEqual(len(document["files"]), 2)
            self.assertEqual(links, {"./Shaar.app/Alias": "Main"})
            self.assertTrue(document["packages"][0]["filesAnalyzed"])
            expected = sorted(hashlib.sha1(data, usedforsecurity=False).hexdigest() for data in (b"executable", b"resource"))
            verification = hashlib.sha1("".join(expected).encode(), usedforsecurity=False).hexdigest()
            self.assertEqual(document["packages"][0]["packageVerificationCode"]["packageVerificationCodeValue"], verification)
            for file in document["files"]:
                self.assertEqual({item["algorithm"] for item in file["checksums"]}, {"SHA1", "SHA256"})

    def test_installer_keeps_pinned_zip_runtime_companion_beside_executable(self):
        payload = io.BytesIO()
        with zipfile.ZipFile(payload, "w") as archive:
            archive.writestr("periphery", b"executable")
            archive.writestr("libIndexStore.dylib", b"runtime library")
        data = payload.getvalue()
        manifest = {"periphery": {"Darwin-arm64": {
            "url": "https://example.invalid/periphery.zip", "sha256": hashlib.sha256(data).hexdigest(),
            "companions": ["libIndexStore.dylib"],
        }}}
        with tempfile.TemporaryDirectory() as directory:
            with (
                patch.object(INSTALL.json, "loads", return_value=manifest),
                patch.object(INSTALL.platform, "system", return_value="Darwin"),
                patch.object(INSTALL.platform, "machine", return_value="arm64"),
                patch.object(INSTALL.urllib.request, "urlopen", return_value=io.BytesIO(data)),
                patch.object(sys, "argv", ["installer", "--include-periphery", "--destination", directory]),
            ):
                INSTALL.main()
            self.assertEqual((Path(directory) / "periphery").read_bytes(), b"executable")
            self.assertEqual((Path(directory) / "libIndexStore.dylib").read_bytes(), b"runtime library")

    def test_installer_reuses_only_checksum_verified_archive_cache(self):
        payload = self.archive()
        digest = hashlib.sha256(payload).hexdigest()
        pin = {"url": "https://example.invalid/tool", "sha256": digest}
        with tempfile.TemporaryDirectory() as directory:
            cache = Path(directory)
            with patch.object(INSTALL.urllib.request, "urlopen", return_value=io.BytesIO(payload)) as fetch:
                self.assertEqual(INSTALL.archive_payload(pin, cache), payload)
                self.assertEqual(INSTALL.archive_payload(pin, cache), payload)
                fetch.assert_called_once()

            (cache / f"{digest}.archive").write_bytes(b"corrupt cached payload")
            with patch.object(INSTALL.urllib.request, "urlopen", return_value=io.BytesIO(payload)) as fetch:
                self.assertEqual(INSTALL.archive_payload(pin, cache), payload)
                fetch.assert_called_once()

            (cache / f"{digest}.archive").unlink()
            with patch.object(INSTALL.urllib.request, "urlopen", return_value=io.BytesIO(b"wrong")):
                with self.assertRaisesRegex(ValueError, "Checksum mismatch"):
                    INSTALL.archive_payload(pin, cache)
            self.assertFalse((cache / f"{digest}.archive").exists())

    def test_installer_rejects_dangling_archive_cache_symlink_before_download(self):
        payload = self.archive()
        digest = hashlib.sha256(payload).hexdigest()
        pin = {"url": "https://example.invalid/tool", "sha256": digest}
        with tempfile.TemporaryDirectory() as directory, tempfile.TemporaryDirectory() as outside:
            cache = Path(directory)
            external_target = Path(outside) / "downloaded.archive"
            (cache / f"{digest}.archive").symlink_to(external_target)
            with patch.object(INSTALL.urllib.request, "urlopen", return_value=io.BytesIO(payload)) as fetch:
                with self.assertRaisesRegex(ValueError, "Refusing symlinked cached archive"):
                    INSTALL.archive_payload(pin, cache)
                fetch.assert_not_called()
            self.assertFalse(external_target.exists())

    def test_installer_rejects_symlinked_archive_cache_directory(self):
        payload = self.archive()
        digest = hashlib.sha256(payload).hexdigest()
        pin = {"url": "https://example.invalid/tool", "sha256": digest}
        with tempfile.TemporaryDirectory() as directory, tempfile.TemporaryDirectory() as outside:
            cache = Path(directory) / "cache"
            external = Path(outside)
            cache.symlink_to(external, target_is_directory=True)
            with patch.object(INSTALL.urllib.request, "urlopen", return_value=io.BytesIO(payload)) as fetch:
                with self.assertRaisesRegex(ValueError, "Archive cache directory is a symlink"):
                    INSTALL.archive_payload(pin, cache)
                fetch.assert_not_called()
            self.assertEqual(list(external.iterdir()), [])

    def test_managed_python_install_retries_only_transient_download_failures(self):
        calls = []
        sleeps = []

        def run(command, **kwargs):
            calls.append(command)
            result = SimpleNamespace(returncode=1, stdout="", stderr="operation timed out")
            if len(calls) == 2:
                result = SimpleNamespace(returncode=0, stdout="installed\n", stderr="")
            return result

        self.assertEqual(PYTHON_INSTALL.install_python("3.13", run, sleeps.append), 0)
        self.assertEqual(calls, [["uv", "python", "install", "3.13"]] * 2)
        self.assertEqual(sleeps, [5])

        permanent = SimpleNamespace(returncode=2, stdout="", stderr="checksum mismatch")
        self.assertEqual(
            PYTHON_INSTALL.install_python("3.13", lambda *args, **kwargs: permanent, sleeps.append), 2
        )
        self.assertEqual(sleeps, [5])

    def test_managed_python_install_retries_subprocess_timeouts(self):
        calls = []
        sleeps = []

        def run(command, **kwargs):
            calls.append(kwargs["timeout"])
            if len(calls) == 1:
                raise PYTHON_INSTALL.subprocess.TimeoutExpired(command, kwargs["timeout"], output=b"partial")
            return SimpleNamespace(returncode=0, stdout="installed\n", stderr="")

        self.assertEqual(PYTHON_INSTALL.install_python("3.13", run, sleeps.append), 0)
        self.assertEqual(calls, [PYTHON_INSTALL.INSTALL_TIMEOUT_SECONDS] * 2)
        self.assertEqual(sleeps, [5])

    def test_managed_python_install_retries_are_bounded(self):
        calls = []
        sleeps = []
        failure = SimpleNamespace(returncode=1, stdout="", stderr="operation timed out")

        def run(command, **kwargs):
            calls.append(command)
            return failure

        self.assertEqual(PYTHON_INSTALL.install_python("3.13", run, sleeps.append), 1)
        self.assertEqual(len(calls), PYTHON_INSTALL.INSTALL_ATTEMPTS)
        self.assertEqual(sleeps, [5, 15])

    def test_managed_python_install_version_argument_requires_numeric_release(self):
        self.assertEqual(PYTHON_INSTALL.parse_python_version("3.13"), "3.13")
        self.assertEqual(PYTHON_INSTALL.parse_python_version("3.13.2"), "3.13.2")
        for invalid in ("3", "latest", "3.13.2.1", "3.x"):
            with self.subTest(version=invalid), self.assertRaises(PYTHON_INSTALL.argparse.ArgumentTypeError):
                PYTHON_INSTALL.parse_python_version(invalid)

    def test_ci_setup_pins_and_caches_managed_python_and_tool_archives(self):
        setup = (ROOT / ".github/actions/ci-setup/action.yml").read_text()
        self.assertIn("version: '0.13.8'", setup)
        self.assertIn("python-version: '3.13'", setup)
        self.assertIn("cache-python: true", setup)
        self.assertIn("python3 scripts/install-ci-python.py 3.13", setup)
        self.assertIn("ci-tool-archives-v1-${{ runner.os }}-${{ runner.arch }}", setup)
        self.assertIn("scripts/install-ci-tools.py --cache-directory build/ci-tool-archives", setup)

    def test_engine_download_has_connection_and_retry_timeouts(self):
        fetch = (ROOT / "scripts/fetch-engine.sh").read_text()
        curl = next(line for line in fetch.splitlines() if re.match(r"\s*(?:if )?curl ", line))
        self.assertIn("--connect-timeout 30", curl)
        self.assertIn("--max-time 900", curl)
        self.assertIn("--retry 3", curl)
        self.assertIn("--retry-max-time 180", curl)

    def test_test_engine_framework_fetch_has_a_step_timeout(self):
        workflow = (ROOT / ".github/workflows/source-checks.yml").read_text()
        fetch = workflow.split("      - name: Fetch SHA-256 pinned Shaar test framework\n", 1)[1]
        fetch = fetch.split("      - name: Build the headless Shaar verification bundle", 1)[0]

        self.assertIn("timeout-minutes: 10", fetch)

    def test_public_workflow_headers_pins_and_diagnostic_conditions(self):
        versions = set()
        for path in [*(ROOT / ".github/workflows").glob("*.yml"), ROOT / ".github/actions/ci-setup/action.yml"]:
            text = path.read_text()
            with self.subTest(path=path):
                self.assertIn("https://mozilla.org/MPL/2.0/", text.splitlines()[2])
                versions.update(re.findall(r"corepack prepare pnpm@([0-9.]+)", text))
                for line in text.splitlines():
                    if "uses:" in line and "@" in line:
                        self.assertRegex(line, r"@[a-f0-9]{40} # v[0-9]+\.[0-9]+\.[0-9]+$")
                for step in text.split("uses: ./.github/actions/ci-evidence\n")[1:]:
                    self.assertIn("failure", step.splitlines()[0])
        self.assertEqual(versions, {"10.32.1"})

    def test_queue_limits_and_required_check(self):
        rules = json.loads((ROOT / ".github/production-ruleset.json").read_text())[0]["rules"]
        by_type = {rule["type"]: rule["parameters"] for rule in rules}
        queue = by_type["merge_queue"]
        self.assertEqual((queue["grouping_strategy"], queue["max_entries_to_build"],
                          queue["max_entries_to_merge"]), ("HEADGREEN", 3, 5))
        self.assertIn({"context": "CI required"}, by_type["required_status_checks"]["required_status_checks"])

    def test_swiftpm_cache_holds_only_lockfile_dependencies(self):
        setup = (ROOT / ".github/actions/ci-setup/action.yml").read_text()
        self.assertNotIn("inputs.products", setup)
        self.assertNotIn(".build", setup)
        self.assertNotIn("Sources/**", setup)
        cache = setup.split("    - name: Cache SwiftPM dependencies", 1)[1].split("    - name:", 1)[0]
        self.assertIn("~/Library/Caches/org.swift.swiftpm", cache)
        self.assertIn("~/.cache/org.swift.swiftpm", cache)
        self.assertIn("key: swift-dependencies-${{ runner.os }}-${{ runner.arch }}-${{ hashFiles('Package.resolved') }}", cache)
        self.assertNotIn("restore-keys:", cache)

    def test_python_environment_cache_key_separates_requirement_sets_by_mode(self):
        setup = (ROOT / ".github/actions/ci-setup/action.yml").read_text()
        cache = setup.split("    - name: Restore Python environment for locked requirements\n", 1)[1]
        cache = cache.split("    - name: Configure Python and report toolchain", 1)[0]
        for mode in ("codeql", "engine-probe", "shipping", "release"):
            self.assertIn(f"'{mode}'", cache)
        self.assertIn("hashFiles('scripts/*requirements.txt')", cache)

    def test_installer_retries_transient_download_failures_only(self):
        def http_error(code):
            return INSTALL.urllib.error.HTTPError("https://example.invalid/tool", code, "error", {}, None)

        sleeps = []
        responses = [http_error(504), http_error(502), io.BytesIO(b"payload")]
        with patch.object(INSTALL.urllib.request, "urlopen", side_effect=responses):
            self.assertEqual(INSTALL.download("https://example.invalid/tool", sleeps.append), b"payload")
        self.assertEqual(sleeps, [2, 4])
        with patch.object(INSTALL.urllib.request, "urlopen", side_effect=[http_error(408), io.BytesIO(b"payload")]):
            self.assertEqual(INSTALL.download("https://example.invalid/tool", sleeps.append), b"payload")
        self.assertEqual(sleeps[-1], 2)
        with patch.object(INSTALL.urllib.request, "urlopen", side_effect=[http_error(404)]):
            with self.assertRaises(INSTALL.urllib.error.HTTPError):
                INSTALL.download("https://example.invalid/tool", sleeps.append)
        failures = [http_error(503)] * INSTALL.DOWNLOAD_ATTEMPTS
        with patch.object(INSTALL.urllib.request, "urlopen", side_effect=failures):
            with self.assertRaises(INSTALL.urllib.error.HTTPError):
                INSTALL.download("https://example.invalid/tool", lambda seconds: None)

    def test_installer_retries_short_archive_responses(self):
        class Response(io.BytesIO):
            def __init__(self, payload, expected_length):
                super().__init__(payload)
                self.headers = {"Content-Length": str(expected_length)}

            def __enter__(self):
                return self

            def __exit__(self, *_):
                self.close()

        class TruncatedResponse(Response):
            def read(self, *_):
                raise INSTALL.http.client.IncompleteRead(b"short", 12)

        class ResetResponse(Response):
            def read(self, *_):
                raise ConnectionResetError("connection reset while reading archive")

        sleeps = []
        responses = [Response(b"short", 12), Response(b"complete", 8)]
        with patch.object(INSTALL.urllib.request, "urlopen", side_effect=responses):
            self.assertEqual(INSTALL.download("https://example.invalid/tool", sleeps.append), b"complete")
        self.assertEqual(sleeps, [2])
        responses = [TruncatedResponse(b"", 0), Response(b"complete", 8)]
        with patch.object(INSTALL.urllib.request, "urlopen", side_effect=responses):
            self.assertEqual(INSTALL.download("https://example.invalid/tool", sleeps.append), b"complete")
        self.assertEqual(sleeps, [2, 2])
        responses = [ResetResponse(b"", 0), Response(b"complete", 8)]
        with patch.object(INSTALL.urllib.request, "urlopen", side_effect=responses):
            self.assertEqual(INSTALL.download("https://example.invalid/tool", sleeps.append), b"complete")
        self.assertEqual(sleeps, [2, 2, 2])
        oversized = Response(b"", INSTALL.MAX_ARCHIVE_BYTES + 1)
        with patch.object(INSTALL.urllib.request, "urlopen", return_value=oversized):
            with self.assertRaisesRegex(ValueError, "maximum size"):
                INSTALL.download("https://example.invalid/tool", sleeps.append)

    def test_installer_reports_archives_that_exceed_download_limit(self):
        with patch.object(INSTALL, "MAX_ARCHIVE_BYTES", 4), \
                patch.object(INSTALL.urllib.request, "urlopen", return_value=io.BytesIO(b"12345")):
            with self.assertRaisesRegex(ValueError, "exceeds the 4-byte limit"):
                INSTALL.download("https://example.invalid/large-tool", lambda seconds: None)

    def test_installer_retries_incomplete_http_bodies(self):
        class Response(io.BytesIO):
            def __init__(self, payload, remaining):
                super().__init__(payload)
                self.length = remaining

            def __enter__(self):
                return self

            def __exit__(self, *_):
                self.close()

            def read(self, size=-1):
                payload = super().read(size)
                self.length -= len(payload)
                return payload

        sleeps = []
        responses = [Response(b"partial body", 5), Response(b"complete body", 13)]
        with patch.object(INSTALL.urllib.request, "urlopen", side_effect=responses) as fetch:
            self.assertEqual(INSTALL.download("https://example.invalid/tool", sleeps.append), b"complete body")
        self.assertEqual(fetch.call_count, 2)
        self.assertEqual(sleeps, [2])

    def archive(self, symbolic=False):
        output = io.BytesIO()
        with tarfile.open(fileobj=output, mode="w:gz") as archive:
            member = tarfile.TarInfo("nested/tool")
            member.size = 6
            if symbolic:
                member.type = tarfile.SYMTYPE
                member.linkname = "/private/file"
            archive.addfile(member, io.BytesIO(b"binary"))
        return output.getvalue()

    def test_installer_rejects_checksum_mismatch_and_symlink_member(self):
        payload = self.archive()
        with self.assertRaises(ValueError):
            INSTALL.binary_from_archive(payload, "tool", "0" * 64)
        symbolic = self.archive(symbolic=True)
        with self.assertRaises(ValueError):
            INSTALL.binary_from_archive(symbolic, "tool", hashlib.sha256(symbolic).hexdigest())
        self.assertEqual(INSTALL.binary_from_archive(payload, "tool", hashlib.sha256(payload).hexdigest()), b"binary")

    def test_installer_rejects_symlink_members_in_zip_archives(self):
        output = io.BytesIO()
        with zipfile.ZipFile(output, "w") as archive:
            member = zipfile.ZipInfo("nested/tool")
            member.external_attr = 0o120777 << 16
            archive.writestr(member, "../../outside")
        payload = output.getvalue()
        with self.assertRaisesRegex(ValueError, "Invalid binary member"):
            INSTALL.binary_from_archive(payload, "tool", hashlib.sha256(payload).hexdigest())

    def test_pin_check_covers_workflows_and_composite_actions(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            actions = root / ".github/actions/setup"
            actions.mkdir(parents=True)
            (root / "Package.resolved").write_text(json.dumps({"pins": [{"identity": "fixture", "state": {"revision": "a" * 40, "version": "1.0"}}]}))
            (actions / "action.yml").write_text("steps:\n  - uses: actions/checkout@v5\n")
            self.assertTrue(PINS.pin_errors(root))
            (actions / "action.yml").write_text(f"steps:\n  - uses: actions/checkout@{'a' * 40}\n")
            self.assertEqual(PINS.pin_errors(root), [])

    def test_pin_check_reports_empty_and_floating_swift_lockfiles(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / ".github").mkdir()
            for lock in ({}, {"pins": []}, []):
                (root / "Package.resolved").write_text(json.dumps(lock))
                self.assertEqual(PINS.pin_errors(root), ["Package.resolved has no dependency pins"])
            (root / "Package.resolved").write_text("")
            self.assertEqual(PINS.pin_errors(root), [
                "Package.resolved is not valid JSON: Expecting value: line 1 column 1 (char 0)"])
            (root / "Package.resolved").write_text(json.dumps({"pins": [
                {"identity": "floating", "state": {"branch": "main", "revision": "a" * 40}},
                {"identity": "exact", "state": {"revision": "b" * 40, "version": "1.0"}},
            ]}))
            self.assertEqual(PINS.pin_errors(root), ["Unpinned Swift dependency: floating"])

    def test_sbom_and_sparkle_fixture_read_swift_pins_through_the_shared_helper(self):
        from ci_support import swift_package_pins
        self.assertTrue(all(pin["state"]["revision"] for pin in swift_package_pins(ROOT)))
        for script in ("ci-sbom.py", "sparkle_fixture.py", "ci-checks.py"):
            source = (ROOT / "scripts" / script).read_text()
            self.assertIn("swift_package_pins(", source, script)
            self.assertNotIn('"Package.resolved"', source, script)

    def test_pins_only_rejects_other_ci_check_modes(self):
        for option in ("--snapshot-only", "--docs-only", "--skip-python"):
            with self.subTest(option=option), patch.object(PINS, "pin_errors", return_value=[]), \
                    patch.object(sys, "argv", ["ci-checks.py", "--pins-only", option]), \
                    patch("sys.stderr", new=io.StringIO()) as error_output:
                with self.assertRaises(SystemExit) as error:
                    PINS.main()
                self.assertEqual(error.exception.code, 2)
                self.assertIn("--pins-only cannot be combined", error_output.getvalue())

    def test_pattern_matches_module_name_or_path_under_tests(self):
        test_file = PYTHON_TESTS.TESTS_ROOT / "BundleScriptTests/test_bundle_app.py"
        for pattern in (None, "test_bundle_app", "test_bundle_*", "BundleScriptTests/*", "*/test_bundle_app.py"):
            with self.subTest(pattern=pattern):
                self.assertTrue(PYTHON_TESTS.matches_pattern(test_file, pattern))
        for pattern in ("test_bundle", "HookTests/*", "test_hooks"):
            with self.subTest(pattern=pattern):
                self.assertFalse(PYTHON_TESTS.matches_pattern(test_file, pattern))

    def test_python_tests_put_ci_tools_first_on_path_when_installed(self):
        with tempfile.TemporaryDirectory() as temporary:
            tools = Path(temporary)
            with patch.object(PYTHON_TESTS, "CI_TOOLS", tools), patch.dict(os.environ, {"PATH": "/usr/bin"}):
                PYTHON_TESTS.prepend_ci_tools()
                self.assertEqual(os.environ["PATH"], f"{tools}{os.pathsep}/usr/bin")
            with patch.object(PYTHON_TESTS, "CI_TOOLS", tools / "missing"), patch.dict(os.environ, {"PATH": "/usr/bin"}):
                PYTHON_TESTS.prepend_ci_tools()
                self.assertEqual(os.environ["PATH"], "/usr/bin")

    def test_local_gitleaks_scans_a_snapshot_and_ci_scans_the_checkout(self):
        checks = Mock(directory=Path("/reports"))
        sentinel = Path("/snapshot")
        with patch.dict(os.environ, {"GITHUB_ACTIONS": "true"}):
            PINS.run_gitleaks(checks)
        arguments = checks.run.call_args
        self.assertEqual(arguments.args[0], "gitleaks")
        self.assertIn("build/ci/fast/gitleaks.json", arguments.args[1])
        self.assertNotIn("cwd", arguments.kwargs)
        checks.reset_mock()
        environment = {"PATH": "/snapshot-path"}
        snapshot = MagicMock()
        snapshot.__enter__.return_value = (sentinel, environment)
        with patch.dict(os.environ, {}, clear=True), \
                patch.object(PINS, "working_tree_id", return_value="a" * 40) as tree, \
                patch.object(PINS, "snapshot", return_value=snapshot) as export:
            PINS.run_gitleaks(checks)
        tree.assert_called_once_with(PINS.ROOT)
        export.assert_called_once_with(PINS.ROOT, "a" * 40)
        arguments = checks.run.call_args
        self.assertIn("/reports/gitleaks.json", arguments.args[1])
        self.assertEqual(arguments.args[1][-1], ".")
        self.assertEqual(arguments.kwargs, {"cwd": sentinel, "env": environment})

    def test_full_ci_checks_do_not_compute_pins_in_process(self):
        with patch.object(PINS, "pin_errors") as pins, patch.object(PINS, "Commands") as commands, \
                patch.object(PINS, "run_gitleaks"), patch.object(sys, "argv", ["ci-checks.py"]):
            commands.return_value.finish.return_value = 0
            self.assertEqual(PINS.main(), 0)
        pins.assert_not_called()

    def test_evidence_rejects_non_utf8_probe_markers_without_aborting_collection(self):
        with tempfile.TemporaryDirectory(prefix="arcusis-engine-probe-") as directory, tempfile.TemporaryDirectory() as output:
            root = Path(directory)
            (root / ".arcusis-probe").write_bytes(b"\xff\xfe")
            log = Path(output) / "probe.log"
            log.write_text(f"Probe evidence: {root}\n")
            with self.assertRaisesRegex(ValueError, "Refusing foreign probe evidence"):
                EVIDENCE.collect(log, Path(output) / "evidence")

    def test_evidence_ignores_profiles_and_rejects_foreign_roots(self):
        with tempfile.TemporaryDirectory(prefix="arcusis-engine-probe-") as directory, tempfile.TemporaryDirectory() as output:
            root = Path(directory)
            (root / ".arcusis-probe").write_text("arcusis-engine-probe-v1\n")
            (root / "initial.json").write_text("{}")
            (root / "Chromium").mkdir()
            (root / "Chromium/Cookies").write_text("private")
            (root / "foreign.json").symlink_to(root / "Chromium/Cookies")
            log = Path(output) / "probe.log"
            log.write_text(f"Probe evidence: {root}\n")
            EVIDENCE.collect(log, Path(output) / "evidence")
            files = list((Path(output) / "evidence" / root.name).iterdir())
            self.assertEqual([path.name for path in files], ["initial.json"])
            (root / ".arcusis-probe").unlink()
            with self.assertRaises(ValueError):
                EVIDENCE.collect(log, Path(output) / "evidence")

    def test_evidence_rejects_symlinked_output_directory(self):
        with tempfile.TemporaryDirectory(prefix="arcusis-engine-probe-") as directory, \
                tempfile.TemporaryDirectory() as output, tempfile.TemporaryDirectory() as outside:
            root = Path(directory)
            (root / ".arcusis-probe").write_text("arcusis-engine-probe-v1\n")
            (root / "initial.json").write_text("{}")
            log = Path(output) / "probe.log"
            log.write_text(f"Probe evidence: {root}\n")
            destination = Path(output) / "evidence"
            external = Path(outside)
            sentinel = external / "keep.txt"
            sentinel.write_text("leave untouched")
            destination.symlink_to(external, target_is_directory=True)
            with self.assertRaisesRegex(ValueError, "evidence destination"):
                EVIDENCE.collect(log, destination)
            self.assertEqual(list(external.iterdir()), [sentinel])

    def test_evidence_rejects_symlinked_output_file_without_overwriting_target(self):
        with tempfile.TemporaryDirectory(prefix="arcusis-engine-probe-") as directory, \
                tempfile.TemporaryDirectory() as output, tempfile.TemporaryDirectory() as outside:
            root = Path(directory)
            (root / ".arcusis-probe").write_text("arcusis-engine-probe-v1\n")
            (root / "initial.json").write_text("new report")
            log = Path(output) / "probe.log"
            log.write_text(f"Probe evidence: {root}\n")
            evidence_dir = Path(output) / "evidence" / root.name
            evidence_dir.mkdir(parents=True)
            sentinel = Path(outside) / "keep.txt"
            sentinel.write_text("preserve")
            (evidence_dir / "initial.json").symlink_to(sentinel)
            with self.assertRaisesRegex(ValueError, "evidence output file is a symlink"):
                EVIDENCE.collect(log, Path(output) / "evidence")
            self.assertEqual(sentinel.read_text(), "preserve")

    def test_evidence_rejects_malformed_utf8_probe_marker(self):
        with tempfile.TemporaryDirectory(prefix="arcusis-engine-probe-") as directory, \
                tempfile.TemporaryDirectory() as output:
            root = Path(directory)
            (root / ".arcusis-probe").write_bytes(b"\xff\xfe")
            log = Path(output) / "probe.log"
            log.write_text(f"Probe evidence: {root}\n")
            with self.assertRaisesRegex(ValueError, "Refusing foreign probe evidence"):
                EVIDENCE.collect(log, Path(output) / "evidence")


class SwiftCoverageTests(unittest.TestCase):
    def test_queue_partitions_only_the_main_pass_and_runs_each_serial_pass_once(self):
        main, focus, timing = STAGES.TEST_PASSES
        first, second, third = STAGES.unit_passes("1"), STAGES.unit_passes("2"), STAGES.unit_passes("3")
        self.assertEqual(first[1:] + second[1:] + third[1:], (focus, timing))
        expected = (
            (first, "--filter", STAGES.UNIT_FILTER_1),
            (second, "--filter", STAGES.UNIT_FILTER_2),
            (third, "--skip", STAGES.UNIT_FILTER_1_OR_2),
        )
        for passes, flag, pattern in expected:
            self.assertEqual(passes[0].selection, [*main.selection, flag, pattern])
            self.assertEqual(passes[0].environment, main.environment)
        with self.assertRaises(ValueError):
            STAGES.unit_passes("4")

    def test_three_unit_shards_partition_every_test_identifier_exactly_once(self):
        samples = [
            "BrowserAppTests.AlphaTests/testOne",
            "BrowserAppTests/InspectorTests.testTwo",
            "BrowserAppTests.JumpTests/testThree",
            "BrowserAppTests/SidebarTests.testFour",
            "BrowserAppTests.TabTests/testFive",
            "BrowserAppTests/freeFunctionTest",
            "BrowserCoreTests.UpdateFeedTests/testParse",
            "ShaarVerificationTests/PrivateWindowTests.testIsolation",
            "ShaarCLITests.CLITests/testArgs",
            "ShaarAgentProtocolTests.ProtocolTests/testFrame",
            "ShaarEngineABITests.ABITests/testVersion",
            "FutureModuleTests.BrandNewSuite/testCase",
        ]
        for directory in (ROOT / "Tests").iterdir():
            if directory.is_dir() and directory.name in STAGES.SPLIT_TEST_TARGETS:
                for swift_file in sorted(directory.glob("*.swift")):
                    samples.append(f"{directory.name}.{swift_file.stem}/testCase")
        f1 = re.compile(STAGES.UNIT_FILTER_1)
        f2 = re.compile(STAGES.UNIT_FILTER_2)
        f12 = re.compile(STAGES.UNIT_FILTER_1_OR_2)
        counts = {"1": 0, "2": 0, "3": 0}
        for sample in samples:
            owners = []
            if f1.search(sample):
                owners.append("1")
            if f2.search(sample):
                owners.append("2")
            if not f12.search(sample):
                owners.append("3")
            self.assertEqual(len(owners), 1, f"{sample} matched shards {owners}")
            counts[owners[0]] += 1
        for shard, count in counts.items():
            self.assertGreater(count, 0, f"shard {shard} is empty")

    def test_merge_requires_both_profiles_per_shard_and_maps_for_every_target(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, GITHUB_SHA="a" * 40,
                                                             CI_TOOLCHAIN_ID="b" * 64):
            root = Path(tmp)
            products = list(STAGES.SPLIT_TEST_TARGETS)
            for shard in ("1", "2", "3"):
                directory = root / "shards" / shard
                directory.mkdir(parents=True)
                metadata = STAGES.unit_metadata(shard, products)
                (directory / "metadata.json").write_text(json.dumps(metadata))
                for item in STAGES.unit_passes(shard):
                    (directory / f"{item.name}.profdata").write_bytes(b"profile")
            maps = [root / "shards/1" / f"{name}.covmap" for name in products]
            for path in maps:
                path.write_bytes(b"map")
            with patch.object(STAGES, "export_coverage") as export:
                STAGES.merge_unit_profiles(root)
                profiles = [root / "shards" / name for name in (
                    "1/tests.profdata", "1/isolated-focus.profdata", "2/tests.profdata",
                    "2/serial-timing.profdata", "3/tests.profdata")]
                export.assert_called_once_with(root / "coverage.json", profiles, maps)
                for path in profiles + maps:
                    path.unlink()
                    with self.subTest(path=path), self.assertRaises(ValueError):
                        STAGES.merge_unit_profiles(root)
                    path.write_bytes(b"input")
                for key in ("revision", "source", "shard", "passes", "toolchain", "products"):
                    (directory / "metadata.json").write_text(json.dumps(metadata | {key: "wrong"}))
                    with self.subTest(key=key), self.assertRaises(ValueError):
                        STAGES.merge_unit_profiles(root)
                self.assertEqual(export.call_count, 1)

    def test_split_products_cover_every_package_test_target(self):
        targets = re.findall(r'\.testTarget\(\s*name:\s*"([^"]+)"', (ROOT / "Package.swift").read_text())
        self.assertCountEqual(STAGES.SPLIT_TEST_TARGETS, targets)
        self.assertEqual(STAGES.manifest_test_targets(ROOT), tuple(targets))

    def test_coverage_executables_accepts_base_manifest_subset_of_split_targets(self):
        with tempfile.TemporaryDirectory() as temporary:
            products = Path(temporary)
            executable = products / "BrowserCoreTests.xctest/Contents/MacOS/BrowserCoreTests"
            executable.parent.mkdir(parents=True)
            executable.touch()
            found = STAGES.coverage_executables(products, split_targets=("BrowserCoreTests",))
            self.assertEqual(found, [executable])

    def test_present_serial_timing_tests_filters_to_cases_defined_in_base_tree(self):
        self.assertEqual(STAGES.present_serial_timing_tests(ROOT), STAGES.SERIAL_TIMING_TESTS)
        subset = STAGES.SERIAL_TIMING_TESTS[:2]
        with tempfile.TemporaryDirectory() as temporary:
            base = Path(temporary)
            tests = base / "Tests/BrowserCoreTests"
            tests.mkdir(parents=True)
            (tests / "ScaleTests.swift").write_text(
                "\n".join(f"@Test func {name}() {{}}" for name in subset), encoding="utf-8")
            self.assertEqual(STAGES.present_serial_timing_tests(base), subset)

    def test_base_coverage_test_commands_only_requires_present_serial_timing_tests(self):
        subset = STAGES.SERIAL_TIMING_TESTS[:2]
        checks = unittest.mock.Mock()
        checks.run.return_value = 0
        checks.directory = Path("/tmp/base-reports")
        with (
            patch.object(STAGES, "prepare_coverage", return_value=Path("/tmp/cov/codecov/ArcusisBrowser.json")),
            patch.object(STAGES, "run_swift_tests", return_value=0) as run,
            patch.object(STAGES, "require_exact_test_cases") as require_cases,
            patch.object(STAGES, "preserve_test_reports"),
            patch.object(STAGES, "merge_test_coverage"),
            patch.object(STAGES.shutil, "copyfile"),
        ):
            STAGES.test_commands(checks, serial_timing_tests=subset)
        main, _, timing = [call.args[2] for call in run.call_args_list]
        expected_filter = "|".join(subset)
        self.assertIn(expected_filter, main[main.index("--skip") :])
        self.assertEqual(timing[timing.index("--filter") + 1], expected_filter)
        self.assertEqual(require_cases.call_args_list[-1].args[1], subset)

    def test_coverage_merges_every_profile_and_exports_each_product_once(self):
        for targets in (("ArcusisBrowserPackageTests",), STAGES.SPLIT_TEST_TARGETS):
            with self.subTest(targets=targets), tempfile.TemporaryDirectory() as temporary:
                products = Path(temporary)
                coverage = products / "codecov"
                coverage.mkdir()
                executables = []
                for name in targets:
                    executable = products / f"{name}.xctest/Contents/MacOS" / name
                    executable.parent.mkdir(parents=True)
                    executable.touch()
                    executables.append(str(executable))
                first = products / "other-tests.profdata"
                second = products / "isolated-focus.profdata"
                merged = coverage / "combined.profdata"
                with patch.object(STAGES.subprocess, "run") as run:
                    STAGES.merge_test_coverage(coverage / "ArcusisBrowser.json", first, second)
                merge, export = run.call_args_list
                self.assertEqual(merge.args[0], ["xcrun", "llvm-profdata", "merge", "-sparse", str(first),
                                                str(second), str(coverage / "default.profdata"),
                                                "-o", str(merged)])
                expected = ["xcrun", "llvm-cov", "export", "-summary-only", "-instr-profile", str(merged), executables[0]]
                for executable in executables[1:]:
                    expected.extend(["-object", executable])
                self.assertEqual(export.args[0], expected)
                self.assertTrue(merge.kwargs["check"] and export.kwargs["check"])

    def swift_test_commands(self):
        checks = unittest.mock.Mock()
        checks.run.return_value = 0
        checks.directory = Path("/tmp/unit-reports")
        with (
            patch.object(STAGES, "prepare_coverage", return_value=Path("/tmp/cov/codecov/ArcusisBrowser.json")),
            patch.object(STAGES, "run_swift_tests", return_value=0) as run,
            patch.object(STAGES, "require_exact_test_cases"),
            patch.object(STAGES, "preserve_test_reports"),
            patch.object(STAGES, "merge_test_coverage"),
            patch.object(STAGES.shutil, "copyfile"),
        ):
            STAGES.test_commands(checks)
        self.build_command = checks.run.call_args_list[0].args[1]
        self.timing_environment = run.call_args_list[-1].kwargs["env"]
        self.other_environments = [call.kwargs["env"] for call in run.call_args_list[:-1]]
        return [call.args[2] for call in run.call_args_list]

    def test_unit_stage_runs_the_main_pass_in_parallel_and_timing_tests_alone(self):
        main, focus, timing = self.swift_test_commands()
        self.assertNotIn("--no-parallel", main)
        for skipped in (STAGES.ISOLATED_FOCUS_TEST, STAGES.SERIAL_TIMING_FILTER, STAGES.BENCHMARK_FILTER,
                        STAGES.TEXT_READING_FILTER):
            self.assertIn(skipped, main[main.index("--skip") :])
        self.assertEqual(focus[focus.index("--filter") + 1], STAGES.ISOLATED_FOCUS_TEST)
        self.assertEqual(timing[timing.index("--filter") + 1], STAGES.SERIAL_TIMING_FILTER)
        self.assertIn("--no-parallel", focus)
        self.assertIn("--no-parallel", timing)
        self.assertEqual(self.timing_environment["SPEEDUP_BENCHMARK"], "1")
        main_environment, focus_environment = self.other_environments
        self.assertEqual({name: main_environment.get(name) for name in STAGES.PARALLEL_SWIFT_TESTS},
                         STAGES.PARALLEL_SWIFT_TESTS)
        self.assertNotIn("SPEEDUP_BENCHMARK", main_environment)
        self.assertIsNone(focus_environment)

    def test_coverage_build_and_every_test_pass_use_atomic_profile_counters(self):
        commands = self.swift_test_commands()
        self.assertEqual(self.build_command[:3], ["swift", "build", "--build-tests"])
        for command in (self.build_command, *commands):
            with self.subTest(command=command[:2]):
                self.assertEqual(command[command.index("--jobs") + 1], str(min(os.cpu_count() or 1, 6)))
                self.assertIn("--enable-code-coverage", command)
                start = command.index(STAGES.ATOMIC_COVERAGE_COUNTERS[0])
                self.assertEqual(command[start:start + len(STAGES.ATOMIC_COVERAGE_COUNTERS)],
                                 STAGES.ATOMIC_COVERAGE_COUNTERS)
        self.assertIn("-instrprof-atomic-counter-update-all", STAGES.ATOMIC_COVERAGE_COUNTERS)
        self.assertIn("-fprofile-update=atomic", STAGES.ATOMIC_COVERAGE_COUNTERS)

    def test_tests_with_a_time_limit_of_their_own_run_alone(self):
        for name in ("workspaceFavoritePageValidationScalesWithSpaces", "workspaceSpaceDefinitionValidationScalesWithSpaces",
                     "htmlBookmarkScannerHandlesLargeAdversarialUnclosedInput"):
            self.assertIn(name, STAGES.SERIAL_TIMING_TESTS)

    def run_text_stage(self, *cases: tuple[str, str]) -> list[str]:
        """Runs the stage with a report of these cases and their results. Returns its test command."""
        with tempfile.TemporaryDirectory() as temporary:
            checks = Mock(directory=Path(temporary))
            for report in ("swift-swift-testing.xml", "xctest.xml"):
                names = [(name, tag) for name, tag in cases if name.startswith("test") == (report == "xctest.xml")]
                body = "".join(f'<testcase name="{name if name.startswith("test") else name + "()"}">{tag}</testcase>'
                               for name, tag in names)
                (Path(temporary) / report).write_text(f"<testsuite>{body}</testsuite>")
            with (patch.object(STAGES, "prepare_debug_tests", return_value=0),
                  patch.object(STAGES, "run_swift_tests", return_value=0) as run):
                STAGES.run_text_reading_tests(checks)
            return run.call_args.args[2]

    def test_every_test_that_reads_text_has_to_run_in_its_own_job(self):
        ran = [(name, "") for name in STAGES.TEXT_READING_TESTS]
        command = self.run_text_stage(*ran)
        self.assertEqual(command[command.index("--filter") + 1], STAGES.TEXT_READING_FILTER)
        for incomplete in (ran[1:], [*ran[:-1], (ran[-1][0], "<skipped/>")], [*ran, ("another", "")]):
            with self.assertRaisesRegex(RuntimeError, "did not run exactly once each"):
                self.run_text_stage(*incomplete)

    def test_the_job_for_text_blocks_a_merge_and_runs_on_macos_26(self):
        """The picture shards, which use the same build of the tests, are only advisory."""
        checks = (ROOT / ".github/workflows/source-checks.yml").read_text()
        job = checks.split("\n  text:\n", 1)[1].split("\n\n  ", 1)[0]
        self.assertIn("text", GATE.ALWAYS_BLOCKING)
        self.assertIn("runs-on: macos-26\n", job)
        self.assertIn("ci-stage.py text\n", job)

    def test_tests_that_the_stages_name_exist_once_in_the_swift_sources(self):
        sources = "\n".join(path.read_text() for path in (ROOT / "Tests").rglob("*.swift"))
        for name in (*STAGES.SERIAL_TIMING_TESTS, *STAGES.TEXT_READING_TESTS):
            with self.subTest(test=name):
                self.assertEqual(len(re.findall(rf"func {name}\(", sources)), 1)

    def test_missing_bundles_and_partial_split_products_fail_before_export(self):
        with tempfile.TemporaryDirectory() as temporary:
            products = Path(temporary)
            with self.assertRaisesRegex(RuntimeError, "ArcusisBrowserPackageTests"):
                STAGES.coverage_executables(products)
            for name in ("ArcusisBrowserPackageTests", "BrowserAppTests"):
                executable = products / f"{name}.xctest/Contents/MacOS" / name
                executable.parent.mkdir(parents=True)
                executable.touch()
            with self.assertRaisesRegex(RuntimeError, "Missing test executable"):
                STAGES.coverage_executables(products)


class SwiftReportTests(unittest.TestCase):
    START = "◇ Test run started.\n"

    def transcript(self, state="passed"):
        return ("Test Suite 'All tests' started at now.\n"
                "Test Case '-[Fixture.Cases sample]' started.\n"
                "authored diagnostic\n"
                f"Test Case '-[Fixture.Cases sample]' {state} (0.125 seconds).\n"
                f"Test Suite 'All tests' {state if state == 'failed' else 'passed'} at now.\n"
                f" Executed 1 test, with {int(state == 'failed')} failures in 0.125 seconds\n")

    def test_xctest_report_keeps_multiple_products_skips_and_native_swift_testing(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            log = directory / "tests.log"
            log.write_text(self.transcript() + self.transcript("skipped") + self.START + "Test run with 1 test passed\n")
            native = directory / "swift-swift-testing.xml"
            native.write_text('<testsuite tests="1"><testcase name="native"/></testsuite>')
            (directory / "swift.xml").write_text('<testsuite tests="2"/>')
            SWIFT_REPORTS.write_reports(log, directory)
            suite = ET.parse(directory / "xctest.xml").getroot()
            self.assertEqual(suite.attrib["tests"], "2")
            self.assertEqual(suite.attrib["skipped"], "1")
            self.assertEqual(suite[0].attrib["classname"], "Fixture.Cases")
            self.assertEqual(suite[0].attrib["name"], "sample")
            self.assertTrue(native.is_file())
            self.assertFalse((directory / "swift.xml").exists())

    def test_xctest_failure_keeps_diagnostic_and_duration(self):
        cases = SWIFT_REPORTS.xctest_cases(self.transcript("failed"))
        self.assertEqual(cases[0].attrib["time"], "0.125")
        self.assertIn("authored diagnostic", cases[0].find("failure").text)

    def test_xctest_report_rejects_symlink_without_overwriting_target(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            log = directory / "tests.log"
            log.write_text(self.transcript())
            target = directory / "outside.xml"
            target.write_text("preserve this", encoding="utf-8")
            (directory / "xctest.xml").symlink_to(target)

            with self.assertRaisesRegex(ValueError, "XCTest report path must not be a symlink"):
                SWIFT_REPORTS.write_reports(log, directory)

            self.assertEqual(target.read_text(encoding="utf-8"), "preserve this")

    def test_xctest_report_rejects_malformed_and_non_finite_durations(self):
        for duration in ("1..2", "inf", "-0.1"):
            with self.subTest(duration=duration), self.assertRaisesRegex(
                 ValueError, "Invalid XCTest duration for -\\[Fixture.Cases sample\\]"
             ):
                 SWIFT_REPORTS.xctest_cases(self.transcript().replace("0.125", duration))

    def test_truncated_unpaired_and_mismatched_xctest_logs_fail(self):
        malformed = (self.transcript().split("Test Case", 1)[0],
                     self.transcript().replace(" started.\n", "\n"),
                     self.transcript().replace("Executed 1 test", "Executed 2 tests"))
        for text in malformed:
            with self.subTest(text=text), self.assertRaises(ValueError):
                SWIFT_REPORTS.xctest_cases(text)

    def test_empty_xctest_filter_result_fails(self):
        empty = ("Test Suite 'All tests' started at now.\n"
                 "Test Suite 'All tests' passed at now.\n"
                 " Executed 0 tests, with 0 failures in 0.000 seconds\n")
        with self.assertRaisesRegex(ValueError, "selected no test cases"):
            SWIFT_REPORTS.xctest_cases(empty)

    def test_swift_only_filter_requires_its_native_case(self):
        empty = ("Test Suite 'Selected tests' started at now.\n"
                 "Test Suite 'Selected tests' passed at now.\n"
                 " Executed 0 tests, with 0 failures in 0.000 seconds\n")
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            log = directory / "isolated-focus.log"
            log.write_text(empty + self.START + "Test run with 1 test passed\n")
            native = directory / "swift-swift-testing.xml"
            native.write_text('<testsuite tests="1"><testcase name="focus"/></testsuite>')
            SWIFT_REPORTS.write_reports(log, directory)
            self.assertEqual(ET.parse(directory / "xctest.xml").getroot().attrib["tests"], "0")
            native.write_text('<testsuite tests="0"/>')
            with self.assertRaisesRegex(ValueError, "no XCTest or Swift Testing cases"):
                SWIFT_REPORTS.write_reports(log, directory)

    def test_swift_only_filter_without_xctest_still_requires_matching_native_report(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            log = directory / "isolated-focus.log"
            log.write_text("◇ Test run started.\n✔ Test run with 1 test in 1 suite passed after 0.841 seconds.\n")
            with self.assertRaisesRegex(ValueError, "native JUnit"):
                SWIFT_REPORTS.write_reports(log, directory)
            native = directory / "swift-swift-testing.xml"
            native.write_text('<testsuites><testsuite tests="0"/><testsuite tests="1">'
                              '<testcase name="focus()"/></testsuite></testsuites>')
            SWIFT_REPORTS.write_reports(log, directory)
            self.assertEqual(ET.parse(directory / "xctest.xml").getroot().get("tests"), "0")
            STAGES.require_exact_test_cases(directory, ("focus",))
            with self.assertRaisesRegex(RuntimeError, "exactly once"):
                STAGES.require_exact_test_cases(directory, ("focus", "other"))
            native.write_text('<testsuite><testcase name="focus()"/><testcase name="other()"/></testsuite>')
            with self.assertRaisesRegex(ValueError, "native XML contains 2 cases"):
                SWIFT_REPORTS.write_reports(log, directory)

    def test_native_case_cannot_mask_truncated_xctest_or_swift_log(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            log = directory / "tests.log"
            (directory / "swift-swift-testing.xml").write_text('<testsuite><testcase name="one"/></testsuite>')
            summary = self.START + "✔ Test run with 1 test in 1 suite passed after 0.123 seconds.\n"
            for text in ("", "Test run with 1 test", "Test run with 0 tests passed\n",
                         "Test Suite 'Selected tests' started at now.\n" + summary,
                         "Test Case '-[Fixture.Cases sample]' started.\n" + summary,
                         " Executed 1 test, with 0 failures\n" + summary,
                         self.transcript().replace("Executed 1 test", "Executed 2 tests") + summary):
                with self.subTest(text=text), self.assertRaises(ValueError):
                    log.write_text(text)
                    SWIFT_REPORTS.write_reports(log, directory)

    def test_non_finite_xctest_duration_fails(self):
        text = self.transcript().replace("0.125 seconds", "9" * 400 + " seconds")
        with self.assertRaisesRegex(ValueError, "Invalid XCTest duration"):
            SWIFT_REPORTS.xctest_cases(text)

    def test_empty_native_swift_testing_report_cannot_hide_logged_tests(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            log = directory / "tests.log"
            log.write_text(self.transcript() + self.START + "Test run with 1 test passed\n")
            (directory / "swift-swift-testing.xml").write_text('<testsuite tests="1"/>')
            with self.assertRaisesRegex(
                ValueError, "log reports 1 tests but native XML contains 0 cases"
            ):
                SWIFT_REPORTS.write_reports(log, directory)

    def test_missing_native_swift_testing_report_fails(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            log = directory / "tests.log"
            log.write_text(self.transcript() + self.START + "Test run with 1 test passed\n")
            with self.assertRaisesRegex(ValueError, "native JUnit"):
                SWIFT_REPORTS.write_reports(log, directory)

    def test_zero_swift_testing_run_without_native_xml_is_accepted(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            log = directory / "tests.log"
            log.write_text(
                self.transcript()
                + self.START + "✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.\n"
            )
            SWIFT_REPORTS.write_reports(log, directory)
            suite = ET.parse(directory / "xctest.xml").getroot()
            self.assertEqual(suite.attrib["tests"], "1")
            self.assertFalse(list(directory.glob("swift*-swift-testing.xml")))

    def test_zero_swift_testing_and_xctest_runs_still_fail(self):
        empty = ("Test Suite 'Selected tests' started at now.\n"
                 "Test Suite 'Selected tests' passed at now.\n"
                 " Executed 0 tests, with 0 failures in 0.000 seconds\n"
                 + self.START + "✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.\n")
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            log = directory / "tests.log"
            log.write_text(empty)
            with self.assertRaisesRegex(ValueError, "no XCTest or Swift Testing cases"):
                SWIFT_REPORTS.write_reports(log, directory)

    def test_empty_native_swift_testing_report_fails(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            log = directory / "tests.log"
            log.write_text(self.transcript() + self.START + "Test run with 1 test passed\n")
            (directory / "swift-swift-testing.xml").write_text('<testsuite tests="0"/>')
            with self.assertRaisesRegex(ValueError, "contains no test cases"):
                SWIFT_REPORTS.write_reports(log, directory)

    def test_a_bundle_that_ends_early_fails_beside_one_that_ends_well(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            log = directory / "tests.log"
            (directory / "swift-swift-testing.xml").write_text('<testsuite><testcase name="one"/></testsuite>')
            complete = self.START + "✔ Test run with 1 test in 1 suite passed after 0.123 seconds.\n"
            log.write_text(complete)
            SWIFT_REPORTS.write_reports(log, directory)
            log.write_text(self.START + "◇ Test endsTheProcess() started.\n" + complete)
            with self.assertRaisesRegex(ValueError, "started 2 test runs, but 1 came to their end"):
                SWIFT_REPORTS.write_reports(log, directory)


class AppStoreStageTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.bundle = self.root / "build/Shaar Shell App Store.app"
        self.macos = self.bundle / "Contents/MacOS"
        self.macos.mkdir(parents=True)
        (self.macos / "ArcusisBrowser").touch()
        self.plist = self.bundle / "Contents/Info.plist"
        self.plist.write_bytes(plistlib.dumps({"CFBundleName": "Shaar"}))

    def test_appstore_checks_the_shell_and_runs_every_channel_test_without_resolving_packages(self):
        checks = Mock(directory=self.root)
        checks.run.return_value = 0
        exports = self.root / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/shaar_engine.exports"
        exports.parent.mkdir(parents=True)
        exports.write_text("_shaar_tab_open\n_shaar_test_private_runtime_audit\n_privateAPI\n")
        source = (ROOT / "Tests/BrowserCoreTests/DistributionChannelTests.swift").read_text()
        functions = re.findall(r"@Test func (\w+)\(", source)
        cases = "".join(f'<testcase name="{name}()"/>' for name in functions)
        (self.root / "swift-swift-testing.xml").write_text(f"<testsuite>{cases}</testsuite>")
        with (patch.object(STAGES, "ROOT", self.root),
              patch.object(STAGES, "run_swift_tests", return_value=0) as run):
            STAGES.run_appstore(checks)
        bundle, scan, pins = checks.run.call_args_list
        self.assertEqual(bundle.args[1], ["bash", "scripts/bundle-app.sh"])
        allowlist = self.root / "shell-engine-api.txt"
        self.assertEqual(scan.args[1], [sys.executable, "scripts/check-private-api.py",
                                        "build/Shaar Shell App Store.app", "--allowlist", str(allowlist)])
        self.assertCountEqual(allowlist.read_text().splitlines(), [
            "dlsym:shaar_tab_open", "selector:commandDispatcher", "selector:isEventBeingRedispatched:",
            "selector:preSendEvent:", "selector:setActivationIndependence:",
        ])
        self.assertEqual(pins.args[1], ["git", "diff", "--exit-code", "HEAD", "--", "Package.resolved"])
        for call in (bundle, run.call_args):
            self.assertEqual(call.kwargs["env"]["SHAAR_DISTRIBUTION"], "appstore")
        command = run.call_args.args[2]
        self.assertCountEqual(command[command.index("--filter") + 1].split("|"), functions)
        self.assertEqual(command[command.index("--test-product") + 1], "BrowserCoreTests")
        self.assertIn("--disable-automatic-resolution", command)
        self.assertEqual(command[command.index("--manifest-cache") + 1], "none")
        self.assertEqual(command[command.index("--scratch-path") + 1], "build/swiftpm/appstore")

    def test_appstore_rejects_updater_and_mock_keychain_keys_even_if_disabled(self):
        for key in ("SUFeedURL", "SUEnableAutomaticChecks", "ShaarUseMockKeychain"):
            self.plist.write_bytes(plistlib.dumps({key: False}))
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, key):
                STAGES.verify_appstore_bundle(self.bundle)

    def test_appstore_rejects_the_cli_including_a_dangling_link(self):
        cli = self.macos / "shaar"
        cli.touch()
        with self.assertRaisesRegex(ValueError, "shaar CLI"):
            STAGES.verify_appstore_bundle(self.bundle)
        cli.unlink()
        cli.symlink_to("missing")
        with self.assertRaisesRegex(ValueError, "shaar CLI"):
            STAGES.verify_appstore_bundle(self.bundle)

    def test_failed_build_never_scans_an_old_bundle_and_still_checks_the_lockfile(self):
        checks = Mock(directory=self.root)
        checks.run.return_value = 1
        STAGES.run_appstore(checks)
        self.assertEqual([call.args[0] for call in checks.run.call_args_list], ["appstore-build", "resolved-pins"])


class ScaleStageTests(unittest.TestCase):
    def test_optimized_build_is_reused_for_only_the_two_scale_benchmarks(self):
        checks = Mock(directory=Path("/tmp/scale-reports"))
        with (patch.object(STAGES, "build_swift_tests", return_value=0) as build,
              patch.object(STAGES, "run_swift_tests", return_value=0) as run,
              patch.object(STAGES, "report_benchmarks") as report):
            STAGES.run_scale_benchmark(checks)
        options = build.call_args.args[2]
        self.assertEqual(options[options.index("-Xswiftc") + 1], "-O")
        self.assertEqual(options[options.index("--scratch-path") + 1], "build/swiftpm/scale-benchmark")
        command = run.call_args.args[2]
        self.assertEqual(command[:4 + len(options)], ["swift", "test", "--skip-build", *options, "--no-parallel"])
        self.assertEqual(command[command.index("--filter") + 1],
                         "SidebarWorkBenchmark|commandSearchReleaseBenchmarkWhenRequested")
        self.assertEqual(run.call_args.kwargs["env"]["SIDEBAR_BENCHMARK_TABS"], "10000")
        self.assertEqual(run.call_args.kwargs["env"]["COMMAND_SEARCH_BENCHMARK"], "1")
        report.assert_called_once_with(checks.directory)


class ProbeSoakTests(unittest.TestCase):
    def test_sanitizer_builds_once_and_runs_only_the_serial_sanitizer_selection(self):
        checks = Mock()
        checks.directory = Path("/tmp/sanitizer-reports")
        with (patch.object(STAGES, "build_swift_tests", return_value=0) as build,
              patch.object(STAGES, "run_swift_tests") as run):
            STAGES.run_sanitizer(checks, "thread")
        options = [*STAGES.DEBUG_TESTS_OPTIONS, "--scratch-path", "build/swiftpm/thread", "--sanitize", "thread"]
        build.assert_called_once_with(checks, "thread-build", options)
        command = run.call_args.args[2]
        self.assertEqual(command[:4 + len(options)], ["swift", "test", "--skip-build", *options, "--no-parallel"])
        self.assertCountEqual([command[i + 1] for i, arg in enumerate(command) if arg == "--skip"],
                              [STAGES.TEXT_READING_FILTER, STAGES.BENCHMARK_FILTER, STAGES.SERIAL_TIMING_FILTER])

    def test_sanitizer_does_not_run_stale_tests_after_a_failed_build(self):
        with (patch.object(STAGES, "build_swift_tests", return_value=1),
              patch.object(STAGES, "run_swift_tests") as run):
            STAGES.run_sanitizer(Mock(), "address")
        run.assert_not_called()

    def test_sanitizers_stay_loaded_in_the_child_process_of_a_test(self):
        with (patch.object(STAGES, "build_swift_tests", return_value=0),
              patch.object(STAGES, "run_swift_tests") as run):
            STAGES.run_sanitizer(Mock(directory=Path("/tmp/sanitizer-reports")), "address")
        environment = run.call_args.kwargs["env"]
        for name in ("ASAN_OPTIONS", "TSAN_OPTIONS"):
            self.assertEqual(environment[name].split(":"), ["halt_on_error=1", "strip_env=0"])

    def test_engine_shard_runs_later_assignments_after_a_probe_failure(self):
        checks = SimpleNamespace(results=[], directory=Path("/tmp/shard"))

        def run(command, *_args, **_kwargs):
            checks.results.append({"name": command, "status": 0})
            return 0

        checks.run = run
        modes = [("baseline", range(1, 2)), ("dev-mode", range(1, 2))]

        def run_probe(checks, mode, _iterations):
            checks.results.append({"name": mode, "status": int(mode == "baseline")})

        with (patch.object(STAGES, "require_hosted_mac"),
              patch.object(STAGES, "shard_modes", return_value=modes),
              patch.object(STAGES, "restore_bundle"),
              patch.object(STAGES, "CrashReportCollector"),
              patch.object(STAGES, "run_probe_iterations", side_effect=run_probe) as run_probes):
            STAGES.run_engine_shard(checks, "engine-1", 1)

        self.assertEqual([call.args[1] for call in run_probes.call_args_list], ["baseline", "dev-mode"])
        self.assertEqual([item["status"] for item in checks.results], [0, 1, 0])

    def test_visual_shards_validate_each_filtered_test_report(self):
        checks = Mock()
        checks.run.return_value = 0
        checks.directory = Path("/tmp/visual-reports")
        with (patch.object(STAGES, "require_hosted_mac"), patch.object(STAGES, "run_swift_tests") as run,
              patch.object(STAGES, "prepare_debug_tests", return_value=0)):
            STAGES.run_visuals(checks, "1")
        self.assertEqual([call.args[1] for call in run.call_args_list], list(STAGES.VISUAL_SHARDS["1"]))
        self.assertTrue(all("--filter" in call.args[2] for call in run.call_args_list))
        self.assertTrue(all(
            call.args[2][call.args[2].index("--xunit-output") + 1] == "/tmp/visual-reports/swift.xml"
            for call in run.call_args_list
        ))
        self.assertTrue(all(
            call.kwargs["env"]["ARCUSIS_SIDEBAR_VISUAL_CI"] == "1"
            for call in run.call_args_list
        ))

    def test_shards_cover_every_original_iteration_once_without_retry(self):
        from collections import Counter
        from ci_engine import (
            ENGINE_PROBE_WEIGHTS_SECONDS, _engine_shard_assignments, engine_shards, private_shards, shard_modes, shard_runners,
        )
        self.assertEqual(engine_shards(1), ["engine-1", "engine-2", "engine-3", "engine-4"])
        for iterations in range(1, 11):
            private = private_shards(iterations)
            self.assertEqual(len(private), 1 if iterations <= 3 else min(4, (iterations + 2) // 3))
            for shard in private:
                self.assertEqual([mode for mode, _ in shard_modes(shard, iterations)], ["private-window"])
                self.assertEqual(shard_runners(shard, iterations, []), [])
            expected = Counter((mode, index) for mode in STAGES.ENGINE_MODES
                               for index in range(1, max(iterations, STAGES.MINIMUM_REPETITIONS.get(mode, 1)) + 1))
            actual = Counter((mode, index) for shard in engine_shards(iterations) + private
                             for mode, indexes in shard_modes(shard, iterations) for index in indexes)
            self.assertEqual(actual, expected)
            self.assertEqual(len(engine_shards(iterations)), 4)
        with self.assertRaises(ValueError):
            shard_modes("engine-5", 1)

        for shard in engine_shards(1):
            modes = [mode for mode, _ in shard_modes(shard, 1)]
            if "dev-mode" in modes:
                self.assertEqual(modes[0], "dev-mode")

        assignments = _engine_shard_assignments(1)
        estimated_loads = {
            shard: sum(ENGINE_PROBE_WEIGHTS_SECONDS[mode] for mode, _ in probes)
            for shard, probes in assignments.items()
        }
        # A single baseline dominates the general pool. Balance the remaining probes separately.
        self.assertEqual(max(estimated_loads.values()), ENGINE_PROBE_WEIGHTS_SECONDS["baseline"])
        other = sorted(estimated_loads.values())[:-1]
        self.assertLessEqual(max(other) - min(other), 60)

    def test_all_modes_share_one_build_and_preserve_each_iteration(self):
        checks = Mock()
        checks.run.return_value = 0
        with tempfile.TemporaryDirectory() as directory, patch.object(STAGES, "ROOT", Path(directory)), patch.object(STAGES, "require_hosted_mac"):
            STAGES.run_engine(checks, "all", 2)
        names = [call.args[0] for call in checks.run.call_args_list]
        self.assertEqual(names, ["verification-build", "baseline-1", "baseline-2",
                                 "dev-mode-1", "dev-mode-2",
                                 "private-multitab-1", "private-multitab-2",
                                 "private-window-1", "private-window-2", "private-window-3",
                                 "quit-exit-1", "quit-exit-2", "quit-exit-3",
                                 "session-recovery-1", "session-recovery-2"])

    def test_cached_engine_bundle_counts_as_a_successful_stage_check(self):
        checks = Mock()
        checks.results = []
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            checks.directory = root / "cached-bundle"
            checks.directory.mkdir()
            (checks.directory / "bundle.json").write_text("{}")
            with (patch.object(STAGES, "ROOT", root),
                  patch.object(STAGES, "require_hosted_mac"),
                  patch.object(STAGES, "validate_bundle_archive"),
                  patch.dict(os.environ, {"GITHUB_OUTPUT": str(root / "output")})):
                STAGES.build_engine_bundle(checks, 1)
        self.assertEqual(checks.results, [
            dict(name="verification-bundle-cache-validation",
                 command=["validate cached source tree and archive digest"],
                 status=0, seconds=0.0),
            dict(name="cached-verification-bundle", command=[], status=0, seconds=0.0),
        ])

    def test_find_retry_receipt_is_specific_to_the_secondary_window_request(self):
        fixture = load_script("engine_fixture")
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, SHAAR_RETRY_DIRECTORY=tmp,
                SHAAR_RETRY_PROBE="private-window-2", GITHUB_STEP_SUMMARY=str(Path(tmp) / "summary")):
            root = Path(tmp)
            report = root / "initial-activation.json"
            report.write_text(json.dumps({"passed": False, "error": "privacy timeout"}))
            fixture.record_find_retry(root, "initial")
            self.assertFalse((root / "retries.json").exists())
            for answered in (True, False):
                report.write_text(json.dumps({"secondaryFindRetried": True, "secondaryFindAnswered": answered}))
                fixture.record_find_retry(root, "initial")
            records = json.loads((root / "retries.json").read_text())
            self.assertEqual([row["outcome"] for row in records], ["flaky", "failed twice"])
            self.assertEqual(records[0]["test"], "private-window-2 initial")

    def test_soak_keeps_all_iteration_failures_without_retrying(self):
        checks = Mock()
        checks.run.side_effect = [0, 1, 0, 1]
        with patch.object(STAGES, "require_hosted_mac"), patch.dict(os.environ, {}):
            STAGES.run_engine(checks, "quit-exit", 1)
        names = [call.args[0] for call in checks.run.call_args_list]
        self.assertEqual(names, ["verification-build", "quit-exit-1", "quit-exit-2", "quit-exit-3"])
        self.assertTrue(all(call.args[1][-1] == "--quit-exit" for call in checks.run.call_args_list[1:]))

    def test_native_stages_refuse_local_execution(self):
        with patch.dict(os.environ, {}, clear=True), self.assertRaises(RuntimeError):
            STAGES.require_hosted_mac()

    def test_silent_command_is_sampled_then_stopped_with_its_children(self):
        from ci_support import Commands, STALLED_STATUS
        script = (
            "import subprocess, sys, time\n"
            "child = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])\n"
            "print(child.pid, flush=True)\n"
            "time.sleep(60)\n"
        )
        stalled = []
        with (
            tempfile.TemporaryDirectory() as directory,
            patch("ci_support.ROOT", Path(directory)),
        ):
            checks = Commands("stall")
            started = time.monotonic()
            status = checks.run("hung", [sys.executable, "-c", script], stall_seconds=1,
                                on_stall=lambda process: stalled.append(process.poll()))
            log = (checks.directory / "hung.log").read_text()
        self.assertEqual(status, STALLED_STATUS)
        self.assertLess(time.monotonic() - started, 30)
        self.assertEqual(stalled, [None])
        child = int(log.split()[0])
        self.assertTrue(process_exits(child, seconds=20), "the child still runs")
        self.assertIn("No output for 1 seconds; stopping hung.", log)

    def test_a_child_with_a_group_of_its_own_is_found_and_stopped(self):
        """As `swift test` starts its test processes."""
        from ci_support import Commands, STALLED_STATUS, started_processes
        script = (
            "import subprocess, sys, time\n"
            "child = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'], process_group=0)\n"
            "print(child.pid, flush=True)\n"
            "time.sleep(60)\n"
        )
        found = []
        with (
            tempfile.TemporaryDirectory() as directory,
            patch("ci_support.ROOT", Path(directory)),
        ):
            checks = Commands("stall")
            status = checks.run("hung", [sys.executable, "-c", script], stall_seconds=1,
                                on_stall=lambda process: found.extend(started_processes(process.pid)))
            child = int((checks.directory / "hung.log").read_text().split()[0])
        self.assertEqual(status, STALLED_STATUS)
        self.assertEqual(found, [child])
        self.assertTrue(process_exits(child, seconds=20), "the child still runs")

    def test_failed_stall_diagnostics_keep_the_log_and_the_stall_status(self):
        from ci_support import Commands, STALLED_STATUS

        def failing_sample(process):
            raise FileNotFoundError("sample")

        with (
            tempfile.TemporaryDirectory() as directory,
            patch("ci_support.ROOT", Path(directory)),
        ):
            checks = Commands("stall")
            status = checks.run("hung", [sys.executable, "-c", "print('started', flush=True)\nimport time\ntime.sleep(60)"],
                                stall_seconds=1, on_stall=failing_sample)
            log = (checks.directory / "hung.log").read_text()
            recorded = json.loads((checks.directory / "commands.json").read_text())
        self.assertEqual(status, STALLED_STATUS)
        self.assertEqual(recorded[0]["status"], STALLED_STATUS)
        self.assertIn("started", log)
        self.assertIn("No output for 1 seconds; stopping hung.", log)
        self.assertIn("Stall diagnostics for hung failed: FileNotFoundError('sample')", log)

    def test_group_that_exits_while_sampled_still_reports_the_stall(self):
        from ci_support import Commands, STALLED_STATUS

        def group_exits(process):
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()

        with (
            tempfile.TemporaryDirectory() as directory,
            patch("ci_support.ROOT", Path(directory)),
        ):
            checks = Commands("stall")
            status = checks.run("hung", [sys.executable, "-c", "import time\ntime.sleep(60)"],
                                stall_seconds=1, on_stall=group_exits)
            log = (checks.directory / "hung.log").read_text()
        self.assertEqual(status, STALLED_STATUS)
        self.assertIn("No output for 1 seconds; stopping hung.", log)

    def test_interrupted_watched_command_stops_its_process_group(self):
        from ci_support import Commands
        script = (
            "import subprocess, sys, time\n"
            "child = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(300)'])\n"
            "print(child.pid, flush=True)\n"
            "time.sleep(60)\n"
        )
        children = []

        def interrupt(lines, output, stall_seconds):
            children.append(int(lines.get(timeout=10)))
            raise KeyboardInterrupt

        with (
            tempfile.TemporaryDirectory() as directory,
            patch("ci_support.ROOT", Path(directory)),
            patch("ci_support.copy_lines", side_effect=interrupt),
        ):
            checks = Commands("interrupt")
            started = time.monotonic()
            with self.assertRaises(KeyboardInterrupt):
                checks.run("tests", [sys.executable, "-c", script], stall_seconds=60)
        self.assertLess(time.monotonic() - started, 30)
        self.assertTrue(process_exits(children[0], seconds=5))

    def test_command_that_keeps_printing_is_not_stopped(self):
        from ci_support import Commands
        script = "import time\nfor index in range(4):\n    print(index, flush=True)\n    time.sleep(0.4)\n"
        with (
            tempfile.TemporaryDirectory() as directory,
            patch("ci_support.ROOT", Path(directory)),
        ):
            checks = Commands("steady")
            on_stall = Mock()
            status = checks.run("steady", [sys.executable, "-c", script], stall_seconds=1.5,
                                on_stall=on_stall)
            self.assertEqual(status, 0)
            on_stall.assert_not_called()
            self.assertEqual((checks.directory / "steady.log").read_text().split(), ["0", "1", "2", "3"])

    def test_stalled_swift_tests_sample_only_the_test_processes_they_started(self):
        commands = {"11": "/usr/bin/swift\n", "12": "/Xcode/usr/libexec/swift/pm/swiftpm-testing-helper\n",
                    "13": "/tmp/.build/debug/ArcusisBrowserPackageTests\n"}

        def run(arguments, **_):
            if arguments[:2] == ["ps", "-axo"]:
                return SimpleNamespace(stdout="    1     0\n   11     5\n   12    11\n   13    12\n   14     1\n")
            if arguments[0] == "ps":
                return SimpleNamespace(stdout=commands[arguments[-1]])
            return SimpleNamespace(stdout="")

        with tempfile.TemporaryDirectory() as directory, patch.object(STAGES.subprocess, "run", side_effect=run) as calls:
            STAGES.sample_stalled_tests(Path(directory), SimpleNamespace(pid=11))
        samples = [call.args[0] for call in calls.call_args_list if call.args[0][0] == "sample"]
        self.assertEqual([command[1] for command in samples], ["12", "13"])
        self.assertEqual(samples[0][2:4], ["3", "-file"])
        self.assertEqual(Path(samples[0][4]).name, "swift-test-stall-12.txt")

    def build_with(self, *commands):
        """Run the real build helper with the given Python programs in place of the Swift build."""
        from ci_support import Commands
        starts = iter(commands)
        real_run = Commands.run

        def run(checks, name, _arguments, **options):
            return real_run(checks, name, [sys.executable, "-c", next(starts)], **options)

        with (tempfile.TemporaryDirectory() as directory, patch("ci_support.ROOT", Path(directory)),
              patch.object(Commands, "run", run), patch.object(STAGES, "SWIFT_BUILD_STALL_SECONDS", 1),
              patch.object(STAGES, "sample_stalled") as sample,
              contextlib.redirect_stdout(io.StringIO()) as printed):
            checks = Commands("stalled-build")
            status = STAGES.build_swift_tests(checks, "build", ["--jobs", "2"])
            logs = sorted(path.name for path in checks.directory.glob("*.log"))
        return SimpleNamespace(status=status, results=[(item["name"], item["status"]) for item in checks.results],
                               logs=logs, samples=sample.call_count, printed=printed.getvalue())

    def test_a_build_that_stands_still_is_sampled_and_started_once_more(self):
        still = "import time; time.sleep(60)"
        repaired = self.build_with(still, "print('built')")
        self.assertEqual((repaired.status, repaired.results, repaired.samples), (0, [("build-again", 0)], 1))
        self.assertEqual(repaired.logs, ["build-again.log", "build.log"])
        self.assertIn("::warning title=The Swift build stood still::build was stopped", repaired.printed)
        twice = self.build_with(still, still)
        self.assertEqual((twice.status, twice.results, twice.samples), (124, [("build-again", 124)], 2))

    def test_a_build_that_fails_or_works_is_not_repeated(self):
        for program, status in (("raise SystemExit(3)", 3), ("print('built')", 0)):
            with self.subTest(status=status):
                built = self.build_with(program)
                self.assertEqual((built.status, built.results, built.samples), (status, [("build", status)], 0))
                self.assertNotIn("::warning", built.printed)

    def test_every_build_of_the_test_targets_is_watched(self):
        source = (ROOT / "scripts/ci-stage.py").read_text()
        self.assertEqual(source.count('"swift", "build"'), 1)

    def test_dead_code_scan_reads_the_index_of_the_watched_build(self):
        checks = Mock()
        checks.directory = Path("/tmp/dead-code")
        checks.run.return_value = 0
        STAGES.run_dead_code(checks)
        build, scan = checks.run.call_args_list
        self.assertEqual(build.args[1][:3], ["swift", "build", "--build-tests"])
        self.assertEqual(build.kwargs["stall_seconds"], STAGES.SWIFT_BUILD_STALL_SECONDS)
        self.assertEqual(scan.args[1][scan.args[1].index("--index-store-path") + 1], str(STAGES.ROOT / ".build/out"))
        self.assertNotIn("--", scan.args[1])
        checks.run.reset_mock()
        checks.run.return_value = 1
        STAGES.run_dead_code(checks)
        self.assertEqual(checks.run.call_count, 1)

    def test_only_a_silent_swift_startup_timeout_can_be_retried_once(self):
        from ci_support import Commands
        watchdog = f"No output for {STAGES.SWIFT_TEST_STALL_SECONDS} seconds; stopping tests.\n"
        for status, log, retry in ((124, watchdog, 0), (124, watchdog, 124),
                                   (124, "privacy failure\n" + watchdog, None),
                                   (124, "Test Suite started\n" + watchdog, None),
                                   (1, "timed out: isolation failure", None)):
            with (self.subTest(log=log, retry=retry), tempfile.TemporaryDirectory() as tmp,
                  patch("ci_support.ROOT", Path(tmp)), patch.object(STAGES, "registered_sidebar_type"),
                  patch.dict(os.environ, GITHUB_STEP_SUMMARY=str(Path(tmp) / "summary"))):
                checks = Commands("unit")
                attempts = []

                def run(name, *args, **kwargs):
                    if name == "test-reports":
                        return 0
                    attempts.append(name)
                    code = status if len(attempts) == 1 else retry
                    (checks.directory / f"{name}.log").write_text(log)
                    checks.results.append({"name": name, "status": code})
                    return code

                with patch.object(checks, "run", side_effect=run):
                    result = STAGES.run_swift_tests(checks, "tests", ["swift", "test"])
                self.assertEqual(result, int(retry != 0))
                self.assertEqual(attempts, ["tests"] if retry is None else ["tests", "tests-again"])
                report = checks.directory / "retries.json"
                self.assertEqual(report.exists(), retry is not None)
                if retry is not None:
                    outcome = "failed twice" if retry else "flaky"
                    self.assertEqual(json.loads(report.read_text())[0]["outcome"], outcome)
                    self.assertIn(outcome, (Path(tmp) / "summary").read_text())

    def test_swift_test_runs_are_stopped_when_they_stall(self):
        checks = Mock()
        checks.run.return_value = 0
        checks.directory = Path("/tmp/unit-reports")
        with patch.object(STAGES, "registered_sidebar_type"), patch.object(STAGES.Path, "unlink"):
            STAGES.run_swift_tests(checks, "tests", ["swift", "test"])
        tests = checks.run.call_args_list[0]
        self.assertEqual(tests.kwargs["stall_seconds"], STAGES.SWIFT_TEST_STALL_SECONDS)
        self.assertTrue(callable(tests.kwargs["on_stall"]))
        # Lines that wait in a full block look like a stall.
        self.assertEqual(tests.kwargs["env"], {**os.environ, "NSUnbufferedIO": "YES"})

    def test_command_failure_survives_later_success_in_junit(self):
        from ci_support import Commands
        with (
            tempfile.TemporaryDirectory() as directory,
            patch("ci_support.ROOT", Path(directory)),
            patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": ""}),
        ):
            checks = Commands("soak")
            checks.run("failed", [sys.executable, "-c", "raise SystemExit(7)"])
            checks.run("passed", [sys.executable, "-c", "pass"])
            self.assertEqual(checks.finish(), 1)
            suite = ET.parse(checks.directory / "commands.xml").getroot()
            self.assertEqual(suite.attrib["failures"], "1")

    def test_command_stage_rejects_symlinked_output_directory(self):
        from ci_support import Commands
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            external = root / "external"
            external.mkdir()
            (root / "build/ci").mkdir(parents=True)
            (root / "build/ci/unsafe").symlink_to(external, target_is_directory=True)
            with patch("ci_support.ROOT", root):
                with self.assertRaisesRegex(ValueError, "must not be a symlink"):
                    Commands("unsafe")
            self.assertEqual(list(external.iterdir()), [])

    def test_command_stage_must_be_a_single_directory_name(self):
        from ci_support import Commands
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with patch("ci_support.ROOT", root):
                for stage in ("../outside", "nested/stage", ""):
                    with self.subTest(stage=stage), self.assertRaisesRegex(
                        ValueError, "single directory name"
                    ):
                        Commands(stage)
            self.assertFalse((root / "outside").exists())

    def test_command_logs_replace_invalid_utf8_and_malformed_reports_do_not_mask_failure(self):
        from ci_support import Commands
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            summary = root / "summary.md"
            with (
                patch("ci_support.ROOT", root),
                patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary)}),
            ):
                checks = Commands("sanitize")
                status = checks.run(
                    "malformed-output",
                    [sys.executable, "-c", "import os; os.write(1, bytes([226])); raise SystemExit(7)"],
                )
                self.assertEqual(status, 7)
                self.assertIn("\ufffd", (checks.directory / "malformed-output.log").read_text())
                (checks.directory / "swift-swift-testing.xml").write_text('<?xml version="1.0"?>\n')

                self.assertEqual(checks.finish(), 1)
                suite = ET.parse(checks.directory / "commands.xml").getroot()
                self.assertEqual(suite.attrib["failures"], "2")
                self.assertIn("Could not parse swift-swift-testing.xml", summary.read_text())

    def test_command_summary_rejects_non_numeric_junit_counts_without_crashing(self):
        from ci_support import Commands
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            summary = root / "summary.md"
            with (
                patch("ci_support.ROOT", root),
                patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary)}),
            ):
                checks = Commands("report")
                (checks.directory / "swift.xml").write_text('<testsuite tests="unknown"/>')

                self.assertEqual(checks.finish(), 1)
                suite = ET.parse(checks.directory / "commands.xml").getroot()
                self.assertEqual(suite.attrib["failures"], "1")
                self.assertIn("Could not validate swift.xml: invalid tests count", summary.read_text())

    def test_junit_non_numeric_counts_are_reported_without_raising(self):
        from ci_support import Commands
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            summary = root / "summary.md"
            with patch("ci_support.ROOT", root), patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary)}):
                checks = Commands("invalid-counts")
                (checks.directory / "swift.xml").write_text('<testsuite tests="many" failures="0"/>')
                self.assertEqual(checks.finish(), 1)
                self.assertIn("Could not validate swift.xml: invalid tests count 'many'", summary.read_text())

    def test_python_junit_records_subtest_failure_and_skip(self):
        class Example(unittest.TestCase):
            def test_subtests(self):
                with self.subTest(value=1):
                    self.fail("authored failure")

            @unittest.skip("authored skip")
            def test_skip(self):
                pass

            def test_subtest_skip(self):
                with self.subTest(value=2):
                    self.skipTest("authored subtest skip")

        result = unittest.TextTestRunner(stream=io.StringIO(), resultclass=PYTHON_TESTS.ReportResult).run(
            unittest.defaultTestLoader.loadTestsFromTestCase(Example))
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "report.xml"
            result.write_report(path)
            suite = ET.parse(path).getroot()
            self.assertFalse(result.wasSuccessful())
            self.assertEqual(suite.attrib["tests"], "3")
            self.assertEqual(len(suite.findall("testcase/failure")), 1)
            self.assertEqual(len(suite.findall("testcase/skipped")), 2)

    def test_python_junit_rejects_symlink_report_without_overwriting_target(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            target = root / "outside.xml"
            target.write_text("preserve this", encoding="utf-8")
            report = root / "report.xml"
            report.symlink_to(target)
            result = unittest.TextTestRunner(
                stream=io.StringIO(), resultclass=PYTHON_TESTS.ReportResult
            ).run(unittest.TestSuite())

            with self.assertRaisesRegex(ValueError, "JUnit report path must not be a symlink"):
                result.write_report(report)

            self.assertEqual(target.read_text(encoding="utf-8"), "preserve this")

    def test_python_junit_rejects_symlinked_report_parent_without_overwriting_target(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            outside = root / "outside"
            outside.mkdir()
            target = outside / "report.xml"
            target.write_text("preserve this", encoding="utf-8")
            parent = root / "linked-parent"
            parent.symlink_to(outside, target_is_directory=True)
            report = parent / "report.xml"
            result = unittest.TextTestRunner(
                stream=io.StringIO(), resultclass=PYTHON_TESTS.ReportResult
            ).run(unittest.TestSuite())

            with self.assertRaisesRegex(ValueError, "JUnit report parent (directory )?must not be a symlink"):
                result.write_report(report)

            self.assertEqual(target.read_text(encoding="utf-8"), "preserve this")

    def test_python_junit_rejects_symlink_parent_directory(self):
        with tempfile.TemporaryDirectory() as directory, tempfile.TemporaryDirectory() as outside:
            root = Path(directory)
            target = Path(outside) / "report.xml"
            link = root / "reports"
            link.symlink_to(outside, target_is_directory=True)
            result = unittest.TextTestRunner(
                stream=io.StringIO(), resultclass=PYTHON_TESTS.ReportResult
            ).run(unittest.TestSuite())
            with self.assertRaisesRegex(ValueError, "JUnit report parent (directory )?must not be a symlink"):
                result.write_report(link / "report.xml")
            self.assertFalse(target.exists())

    def test_python_module_import_error_is_reported_without_skipping_other_modules(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tests = root / "Tests"
            fixture = tests / "Fixture"
            fixture.mkdir(parents=True)
            (fixture / "test_broken.py").write_text("raise RuntimeError('fixture import failed')\n")
            (fixture / "test_valid.py").write_text(
                "import unittest\n"
                "class ValidTest(unittest.TestCase):\n"
                "    def test_runs(self):\n"
                "        self.assertTrue(True)\n"
            )
            report = root / "python.xml"
            text_runner = unittest.TextTestRunner

            def quiet_runner(**kwargs):
                return text_runner(stream=io.StringIO(), **kwargs)

            with (
                patch.object(PYTHON_TESTS, "TESTS_ROOT", tests),
                patch.object(PYTHON_TESTS.unittest, "TextTestRunner", side_effect=quiet_runner),
                patch.object(sys, "argv", ["test-python.py", "--junit", str(report)]),
            ):
                self.assertEqual(PYTHON_TESTS.main(), 1)

            suite = ET.parse(report).getroot()
            self.assertEqual(suite.get("tests"), "2")
            self.assertEqual(suite.get("errors"), "1")
            cases = {case.get("name"): case for case in suite.findall("testcase")}
            self.assertIn("Could not import test module", cases["test_broken.py"].find("error").text)
            self.assertIsNone(cases["test_valid.ValidTest.test_runs"].find("error"))


class EngineTransferTests(unittest.TestCase):
    def test_transferred_bundle_rejects_symlinked_or_missing_build_directory(self):
        from ci_engine import BUNDLE_NAME, archive_bundle, restore_bundle
        import shutil
        with tempfile.TemporaryDirectory() as temporary, patch.dict(os.environ, {
            "CI_SOURCE_TREE": "a" * 40, "CI_TOOLCHAIN_ID": "toolchain",
        }):
            root = Path(temporary)
            pin = root / "ThirdParty/ChromiumEngine/pin.json"
            pin.parent.mkdir(parents=True)
            pin.write_text(json.dumps({"sha256": "b" * 64}))
            bundle = root / "build" / BUNDLE_NAME
            bundle.mkdir(parents=True)
            (bundle / "Main").write_text("authored executable")
            evidence = root / "evidence"
            evidence.mkdir()
            archive_bundle(root, evidence)
            shutil.rmtree(root / "build")
            outside = root / "outside"
            outside.mkdir()
            (root / "build").symlink_to(outside, target_is_directory=True)

            with self.assertRaisesRegex(ValueError, "destination is not a directory"):
                restore_bundle(root, evidence)
            self.assertEqual(list(outside.iterdir()), [])
            (root / "build").unlink()
            with self.assertRaisesRegex(ValueError, "destination is not a directory"):
                restore_bundle(root, evidence)

    def test_bundle_archiver_rejects_symlinked_output_paths_without_touching_targets(self):
        from ci_engine import BUNDLE_NAME, archive_bundle
        with tempfile.TemporaryDirectory() as temporary, patch.dict(os.environ, {
            "CI_SOURCE_TREE": "a" * 40, "CI_TOOLCHAIN_ID": "toolchain",
        }):
            root = Path(temporary)
            pin = root / "ThirdParty/ChromiumEngine/pin.json"
            pin.parent.mkdir(parents=True)
            pin.write_text(json.dumps({"sha256": "b" * 64}))
            (root / "build" / BUNDLE_NAME).mkdir(parents=True)
            directory = root / "evidence"
            directory.mkdir()

            for name in ("verification.tar.zst", "bundle.json"):
                with self.subTest(name=name):
                    target = root / f"outside-{name}"
                    target.write_text("preserve this", encoding="utf-8")
                    output = directory / name
                    output.symlink_to(target)
                    with self.assertRaisesRegex(ValueError, "Verification archive output must not be a symlink"):
                        archive_bundle(root, directory)
                    self.assertEqual(target.read_text(encoding="utf-8"), "preserve this")
                    output.unlink()

    def test_bundle_restore_reports_invalid_metadata_as_value_error(self):
        from ci_engine import validate_bundle_archive
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            directory = root / "evidence"
            directory.mkdir()
            pin = root / "ThirdParty/ChromiumEngine/pin.json"
            pin.parent.mkdir(parents=True)
            pin.write_text(json.dumps({"sha256": "b" * 64}))
            metadata = directory / "bundle.json"
            with patch.dict(os.environ, {
                "CI_SOURCE_TREE": "a" * 40, "CI_TOOLCHAIN_ID": "toolchain",
            }):
                for raw in ("{", "[]"):
                    with self.subTest(raw=raw):
                        metadata.write_text(raw)
                        with self.assertRaisesRegex(ValueError, "(?i)verification bundle metadata"):
                            validate_bundle_archive(root, directory)

    def test_merge_group_bundle_selection_rejects_fork_pull_request_runs(self):
        from ci_engine import matching_pr_bundle_run_id
        response = {"workflow_runs": [
            {"id": 9, "run_number": 9, "conclusion": "success",
             "head_repository": {"full_name": "arcusis/shaar"}, "pull_requests": None},
            {"id": 10, "run_number": 10, "conclusion": "success",
             "head_repository": {"full_name": "contributor/shaar"},
             "pull_requests": [{"number": 448}]},
            {"id": 11, "run_number": 11, "conclusion": "success",
             "head_repository": {"full_name": "arcusis/shaar"},
             "pull_requests": [{"number": 448}]},
            {"id": 12, "run_number": 12, "conclusion": "success",
             "head_repository": None, "pull_requests": [{"number": 448}]},
        ]}
        self.assertEqual(matching_pr_bundle_run_id(response, 448, "arcusis/shaar"), "11")
        self.assertEqual(matching_pr_bundle_run_id(response, 448, "other/shaar"), "")
        self.assertEqual(matching_pr_bundle_run_id({"workflow_runs": None}, 448, "arcusis/shaar"), "")

    def test_merge_group_bundle_lookup_is_bounded_and_fail_open(self):
        workflow = (ROOT / ".github/workflows/ci-engine-bundle.yml").read_text()
        lookup = workflow.split("      - name: Find the matching successful PR bundle for this merge group\n", 1)[1]
        lookup = lookup.split("      - name: Download the verified bundle artifact", 1)[0]
        self.assertIn("continue-on-error: true", lookup)
        self.assertIn("timeout-minutes: 2", lookup)
    def test_bundle_metadata_errors_identify_missing_invalid_and_wrong_shape_inputs(self):
        from ci_engine import validate_bundle_archive
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            evidence = root / "evidence"
            evidence.mkdir()
            with self.assertRaisesRegex(ValueError, "metadata is missing or invalid"):
                validate_bundle_archive(root, evidence)
            metadata = evidence / "bundle.json"
            metadata.write_text("not json")
            with self.assertRaisesRegex(ValueError, "metadata is missing or invalid"):
                validate_bundle_archive(root, evidence)
            metadata.write_text("[]")
            with self.assertRaisesRegex(ValueError, "must be a JSON object"):
                validate_bundle_archive(root, evidence)

    def test_merge_group_bundle_download_is_bounded_and_fail_open(self):
        workflow = (ROOT / ".github/workflows/ci-engine-bundle.yml").read_text()
        download = workflow.split("      - name: Download the verified bundle artifact", 1)[1]
        download = download.split("      - name: Build or reuse bundle", 1)[0]
        self.assertIn("continue-on-error: true", download)
        self.assertIn("timeout-minutes: 5", download)

    def test_transferred_bundle_preserves_exec_and_links_and_rejects_wrong_context_or_digest(self):
        from ci_engine import BUNDLE_NAME, archive_bundle, restore_bundle
        import shutil
        with tempfile.TemporaryDirectory() as temporary, patch.dict(os.environ, {
            "CI_SOURCE_TREE": "a" * 40, "CI_TOOLCHAIN_ID": "toolchain",
        }):
            root = Path(temporary)
            pin = root / "ThirdParty/ChromiumEngine/pin.json"
            pin.parent.mkdir(parents=True)
            pin.write_text(json.dumps({"sha256": "b" * 64}))
            bundle = root / "build" / BUNDLE_NAME
            bundle.mkdir(parents=True)
            engine = bundle / "Contents/Frameworks/Chromium Framework.framework"
            engine.mkdir(parents=True)
            (engine / "payload").write_bytes(os.urandom(1_000_000))
            executable = bundle / "Main"
            executable.write_bytes(b"authored executable")
            executable.chmod(0o755)
            (bundle / "Alias").symlink_to("Main")
            directory = root / "evidence"
            directory.mkdir()
            archive_bundle(root, directory)
            shutil.rmtree(bundle)
            with patch.dict(os.environ, {"CI_SOURCE_TREE": "c" * 40}), self.assertRaises(ValueError):
                restore_bundle(root, directory)
            with patch.dict(os.environ, {"CI_TOOLCHAIN_ID": "other-toolchain"}), self.assertRaises(ValueError):
                restore_bundle(root, directory)
            self.assertLess((directory / "verification.tar.zst").stat().st_size, 10_000)
            with patch("ci_engine.restage_engine") as stage:
                restore_bundle(root, directory)
                stage.assert_called_once_with(root, False)
            self.assertFalse(engine.exists())
            self.assertEqual(executable.read_bytes(), b"authored executable")
            self.assertEqual(executable.stat().st_mode & 0o111, 0o111)
            self.assertEqual((bundle / "Alias").readlink(), Path("Main"))
            shutil.rmtree(bundle)
            with (directory / "verification.tar.zst").open("ab") as archive:
                archive.write(b"tampered")
            with self.assertRaisesRegex(ValueError, "digest"):
                restore_bundle(root, directory)

    def test_bundle_restore_rejects_dangling_destination_symlinks(self):
        from ci_engine import BUNDLE_NAME, archive_bundle, restore_bundle
        with tempfile.TemporaryDirectory() as temporary, patch.dict(os.environ, {
            "CI_SOURCE_TREE": "a" * 40, "CI_TOOLCHAIN_ID": "toolchain",
        }):
            root = Path(temporary)
            pin = root / "ThirdParty/ChromiumEngine/pin.json"
            pin.parent.mkdir(parents=True)
            pin.write_text(json.dumps({"sha256": "b" * 64}))
            bundle = root / "build" / BUNDLE_NAME
            bundle.mkdir(parents=True)
            (bundle / "Main").write_bytes(b"authored executable")
            evidence = root / "evidence"
            evidence.mkdir()
            archive_bundle(root, evidence)
            import shutil
            shutil.rmtree(bundle)
            bundle.symlink_to(root / "missing-target")

            with self.assertRaisesRegex(ValueError, "destination already exists"):
                restore_bundle(root, evidence)

    def test_normal_browsing_restores_the_shared_exact_source_bundle(self):
        from ci_engine import BUNDLE_NAME, archive_bundle
        with tempfile.TemporaryDirectory() as temporary, patch.dict(os.environ, {
            "CI_SOURCE_TREE": "a" * 40, "CI_TOOLCHAIN_ID": "toolchain",
        }):
            root = Path(temporary)
            pin = root / "ThirdParty/ChromiumEngine/pin.json"
            pin.parent.mkdir(parents=True)
            pin.write_text(json.dumps({"sha256": "b" * 64}))
            (root / "build" / BUNDLE_NAME).mkdir(parents=True)
            evidence = root / "build/ci/engine-build"
            evidence.mkdir(parents=True)
            archive_bundle(root, evidence)
            import shutil
            shutil.rmtree(root / "build" / BUNDLE_NAME)
            checks = SimpleNamespace(run=Mock(return_value=0))
            with patch.object(STAGES, "ROOT", root), patch.object(STAGES, "require_hosted_mac"), patch("ci_engine.restage_engine"):
                STAGES.run_basic_browsing(checks)
            self.assertEqual([call.args[0] for call in checks.run.call_args_list], ["normal-window-browsing"])
            self.assertTrue((root / "build" / BUNDLE_NAME).is_dir())

    def test_normal_browsing_rebuilds_after_a_corrupt_shared_bundle_download(self):
        from ci_engine import BUNDLE_NAME
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            evidence = root / "build/ci/engine-build"
            evidence.mkdir(parents=True)
            (evidence / "bundle.json").write_text("{")
            (evidence / "verification.tar.zst").write_bytes(b"partial archive")
            partial_bundle = root / "build" / BUNDLE_NAME
            partial_bundle.mkdir(parents=True)
            (partial_bundle / "partial").write_text("incomplete extraction")
            checks = SimpleNamespace(run=Mock(return_value=0))
            with patch.object(STAGES, "ROOT", root), patch.object(STAGES, "require_hosted_mac"):
                STAGES.run_basic_browsing(checks)
            self.assertEqual(
                [call.args[0] for call in checks.run.call_args_list],
                ["verification-build", "normal-window-browsing"],
            )
            self.assertFalse((evidence / "bundle.json").exists())
            self.assertFalse(partial_bundle.exists())

    def test_normal_browsing_rebuilds_after_invalid_shared_bundle_restore(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            evidence = root / "build/ci/engine-build"
            evidence.mkdir(parents=True)
            (evidence / "bundle.json").write_text("[]")
            (evidence / "verification.tar.zst").write_bytes(b"partial archive")
            checks = SimpleNamespace(run=Mock(return_value=0))
            with patch.object(STAGES, "ROOT", root), patch.object(STAGES, "require_hosted_mac"):
                STAGES.run_basic_browsing(checks)

            self.assertEqual(
                [call.args[0] for call in checks.run.call_args_list],
                ["verification-build", "normal-window-browsing"],
            )
            self.assertFalse((evidence / "bundle.json").exists())
            self.assertFalse((evidence / "verification.tar.zst").exists())

    def test_first_tab_check_swaps_the_engine_of_the_shared_bundle_or_builds_its_own(self):
        for shared, name in ((True, "test-engine-signature"), (False, "verification-build")):
            checks = SimpleNamespace(run=Mock(return_value=0))
            with (self.subTest(shared=shared), patch.object(STAGES, "require_hosted_mac"),
                  patch.object(STAGES, "take_shared_verification_bundle", return_value=shared) as restore):
                STAGES.prepare_shaar_engine_bundle(checks)
                restore.assert_called_once_with(test_engine=True)
                [call] = checks.run.call_args_list
                self.assertEqual(call.args[0], name)
        self.assertEqual(call.kwargs["env"]["SHAAR_TEST_SHAAR_ENGINE"], "1")
        workflow = (ROOT / ".github/workflows/source-checks.yml").read_text()
        job = workflow.split("\n  shaar-engine-simulation:\n", 1)[1].split("\n\n  ", 1)[0]
        self.assertIn("needs: [plan, engine-bundle]", job)
        self.assertIn("if: ${{ !cancelled() && needs.plan.outputs.full == 'true' && "
                      "needs.engine-bundle.result != 'cancelled' }}", job)
        download = job.split("- name: Download shared exact-source verification bundle", 1)[1]
        self.assertIn("continue-on-error: true", download.split("- name:", 1)[0])
        self.assertIn("ci-stage.py shaar-engine-simulation", download)

    def test_basic_browsing_cli_selects_the_local_bundle_only_when_requested(self):
        for flags, first_step in ((["--reuse-local-bundle"], "verification-signature"),
                                  ([], "verification-build")):
            with (self.subTest(flags=flags), tempfile.TemporaryDirectory() as temporary,
                  patch.object(sys, "argv", ["ci-stage.py", "basic-browsing", *flags]),
                  patch.object(signal, "signal"), patch.object(STAGES, "Commands") as commands,
                  patch.object(STAGES, "require_hosted_mac"),
                  patch.object(STAGES, "take_shared_verification_bundle", return_value=False)):
                checks = commands.return_value
                checks.directory = Path(temporary)
                checks.run.return_value = 0
                checks.finish.return_value = 0
                self.assertEqual(STAGES.main(), 0)
                self.assertEqual([call.args[0] for call in checks.run.call_args_list],
                                 [first_step, "normal-window-browsing"])

    def test_combined_browsing_checks_the_local_signature_and_never_rebuilds(self):
        for signature in (0, 1):
            checks = SimpleNamespace(run=Mock(return_value=signature))
            with patch.object(STAGES, "require_hosted_mac"):
                STAGES.run_basic_browsing(checks, reuse_local=True)
            self.assertEqual([call.args[0] for call in checks.run.call_args_list],
                             ["verification-signature"] + ([] if signature else ["normal-window-browsing"]))

    def test_localization_engine_requires_restored_bundle_without_rebuilding_it(self):
        checks = SimpleNamespace(run=Mock(return_value=0))
        with patch.object(STAGES, "require_hosted_mac"), patch.object(
            STAGES, "restore_shared_verification_bundle", return_value=True
        ):
            STAGES.run_localization_engine(checks)
        localization_engine = checks.run.call_args_list[-1].args
        self.assertEqual(localization_engine[0], "localization-engine")
        self.assertEqual(localization_engine[1][-1], "--skip-build")
        with patch.object(STAGES, "require_hosted_mac"), patch.object(
            STAGES, "restore_shared_verification_bundle", return_value=False
        ), self.assertRaises(RuntimeError):
            STAGES.run_localization_engine(checks)

    def test_cached_engine_bundle_counts_as_a_successful_stage_with_shards(self):
        from ci_engine import BUNDLE_NAME, archive_bundle, engine_shards
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            pin = root / "ThirdParty/ChromiumEngine/pin.json"
            pin.parent.mkdir(parents=True)
            pin.write_text(json.dumps({"sha256": "b" * 64}))
            (root / "build" / BUNDLE_NAME).mkdir(parents=True)
            evidence = root / "build/ci/engine-build"
            evidence.mkdir(parents=True)
            output = root / "outputs"
            with (patch.object(STAGES, "ROOT", root), patch.object(STAGES, "require_hosted_mac"),
                  patch.dict(os.environ, {"CI_SOURCE_TREE": "a" * 40, "CI_TOOLCHAIN_ID": "toolchain",
                                          "GITHUB_OUTPUT": str(output)})):
                archive_bundle(root, evidence)
                checks = SimpleNamespace(directory=evidence, results=[], write_reports=lambda: None)
                STAGES.build_engine_bundle(checks, 2)
                self.assertEqual(STAGES.Commands.finish(checks), 0)
            self.assertEqual(
                [item["name"] for item in checks.results],
                ["verification-bundle-cache-validation", "cached-verification-bundle"])
            self.assertIn(f"shards={json.dumps(engine_shards(2))}", output.read_text())


class PythonTestRunnerTests(unittest.TestCase):
    def test_import_failure_is_recorded_in_requested_junit_report(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            test_directory = root / "FixtureTests"
            test_directory.mkdir()
            (test_directory / "test_broken.py").write_text("def broken(:\n")
            report_path = root / "junit/python.xml"
            with (patch.object(PYTHON_TESTS, "TESTS_ROOT", root),
                  patch.object(sys, "argv", ["test-python.py", "--junit", str(report_path)]),
                  patch.object(sys, "stdout", io.StringIO()),
                  patch.object(sys, "stderr", io.StringIO())):
                status = PYTHON_TESTS.main()
            report = ET.parse(report_path).getroot()
            self.assertEqual(status, 1)
            self.assertEqual(report.attrib["errors"], "1")
            self.assertIn("invalid syntax", report.find("testcase/error").text.lower())


class SwiftExtractionTests(unittest.TestCase):
    def test_cli_rejects_input_named_coverage_json_without_overwriting_it(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            report = root / "coverage.json"
            original = json.dumps({"#select": {"tuples": [[{
                "label": str(root / "Sources/App.swift")
            }]]}})
            report.write_text(original, encoding="utf-8")
            error_output = io.StringIO()
            with (patch.object(EXTRACTION, "ROOT", root),
                  patch.object(EXTRACTION, "swift_source_files", return_value={"Sources/App.swift"}),
                  patch.object(sys, "argv", ["check-codeql-extraction.py", str(report)]),
                  patch.object(sys, "stderr", error_output)):
                status = EXTRACTION.main()
            self.assertEqual(status, 2)
            self.assertIn("input and coverage output paths must differ", error_output.getvalue())
            self.assertEqual(report.read_text(encoding="utf-8"), original)

    def test_cli_reports_malformed_json_without_name_error(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            report = root / "extraction.json"
            report.write_text("{")
            error_output = io.StringIO()
            with (patch.object(EXTRACTION, "ROOT", root),
                  patch.object(EXTRACTION, "swift_source_files", return_value={"Sources/App.swift"}),
                  patch.object(sys, "argv", ["check-codeql-extraction.py", str(report)]),
                  patch.object(sys, "stderr", error_output)):
                status = EXTRACTION.main()
            self.assertEqual(status, 2)
            self.assertIn("Invalid CodeQL extraction report", error_output.getvalue())

    def test_malformed_extraction_tuple_fails_with_a_value_error(self):
        report = {"#select": {"tuples": [[]]}}
        with self.assertRaisesRegex(ValueError, "tuple 0 is malformed"):
            EXTRACTION.extracted_paths(report, Path("/checkout"))

    def test_missing_source_fails_even_when_other_modules_have_more_files(self):
        root = Path("/checkout")
        report = {"#select": {"tuples": [[{"label": "/checkout/Sources/Core/One.swift"}, "extracted"],
                                          [{"label": "One.swift", "url": {"uri": "file:///checkout/Sources/App/Two.swift"}}, "extracted"]]}}
        expected = {"Sources/Core/One.swift", "Sources/App/Two.swift", "Sources/App/Missing.swift"}
        self.assertEqual(EXTRACTION.missing_sources(report, expected, root), ["Sources/App/Missing.swift"])
        self.assertEqual(EXTRACTION.missing_sources(report, expected - {"Sources/App/Missing.swift"}, root), [])
        with self.assertRaises(ValueError):
            EXTRACTION.missing_sources(report, set(), root)


class SwiftCompilerPlanTests(unittest.TestCase):
    def test_traced_modules_share_the_four_cpu_codeql_runner_budget(self):
        command = ["swiftc", "-num-threads", "2", "-module-name", "ArcusisBrowser"]
        self.assertEqual(CODEQL_BUILD.compiler_threads(command, 1)[2], "4")
        self.assertEqual(CODEQL_BUILD.compiler_threads(command, 2)[2], "2")
        with self.assertRaisesRegex(ValueError, "CPU budget"):
            CODEQL_BUILD.compiler_threads(command, 5)

    def test_analysis_target_matches_shipping_arm64_on_every_runner(self):
        CODEQL_BUILD.validate_compilation([
            "swiftc", "-whole-module-optimization", "-target", "arm64-apple-macosx26.0"])
        for arguments in (["swiftc", "-whole-module-optimization", "-target", "x86_64-apple-macosx26.0"],
                          ["swiftc", "-target", "arm64-apple-macosx26.0"],
                          ["swiftc", "-whole-module-optimization"]):
            with self.assertRaisesRegex(ValueError, "arm64"):
                CODEQL_BUILD.validate_compilation(arguments)

    def test_native_graph_materializes_response_files_and_framework_links_without_compiling(self):
        from swift_build_plan import manifest_commands, prepare_inputs
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            scratch = root / "build/plan"
            scratch.mkdir(parents=True)
            framework = root / "artifacts/Example.framework"
            framework.mkdir(parents=True)
            (framework / "Binary").write_bytes(b"authored binary")
            (framework / "Alias").symlink_to("Binary")
            response = scratch / "Core.build/sources"
            source = root / "Sources/With Space.swift"
            copied = scratch / "Example.framework"
            manifest = scratch / "debug.yaml"
            manifest.write_text("commands:\n  \"source-list\":\n    tool: write-auxiliary-file\n    inputs: "
                                + json.dumps(["<sources-file-list>", str(source)]) + "\n    outputs: "
                                + json.dumps([str(response)]) + "\n  \"framework\":\n    tool: copy-tool\n    inputs: "
                                + json.dumps([str(framework)]) + "\n    outputs: " + json.dumps([str(copied)]) + "\n")
            prepare_inputs(manifest_commands(manifest), root, scratch)
            self.assertEqual(CODEQL_BUILD.command_sources(["@" + str(response)], root), {"Sources/With Space.swift"})
            self.assertEqual((copied / "Binary").read_bytes(), b"authored binary")
            self.assertEqual((copied / "Alias").readlink(), Path("Binary"))
            self.assertEqual(list(scratch.rglob("*.o")), [])

    def test_native_graph_refuses_outputs_outside_scratch_and_dependency_cycles(self):
        from swift_build_plan import parallel_module_batches, prepare_inputs
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            with self.assertRaisesRegex(ValueError, "escaped"):
                prepare_inputs([{"outputs": [str(root / "outside")]}], root, root / "build/plan")
        first = ["swiftc", "-module-name", "First", "-emit-module-path", "First.swiftmodule"]
        second = ["swiftc", "-module-name", "Second", "-emit-module-path", "Second.swiftmodule"]
        nodes = [{"args": first, "inputs": ["Second.swiftmodule"]},
                 {"args": second, "inputs": ["First.swiftmodule"]}]
        with self.assertRaisesRegex(ValueError, "cycle"):
            parallel_module_batches(nodes, [first, second])
        nodes[1]["inputs"] = []
        self.assertEqual(parallel_module_batches(nodes, [first, second]), [[second], [first]])
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            parallel_module_batches(nodes, [first, second, first])

    def test_parallel_native_batches_only_start_modules_after_dependencies(self):
        from swift_build_plan import parallel_module_batches
        def module(name, output, inputs=()):
            return ["swiftc", "-module-name", name, "-emit-module-path", output]
        core = module("Core", "Core.swiftmodule")
        app = module("App", "App.swiftmodule")
        support = module("Support", "Support.swiftmodule")
        nodes = [{"args": core, "inputs": []},
                 {"args": app, "inputs": ["Core.swiftmodule"]},
                 {"args": support, "inputs": []}]
        batches = parallel_module_batches(nodes, [app, support, core], max_parallel=2)
        self.assertEqual([[item[item.index("-module-name") + 1] for item in batch]
                          for batch in batches], [["Core", "Support"], ["App"]])
        self.assertEqual({item[item.index("-module-name") + 1]
                          for batch in batches for item in batch}, {"Core", "App", "Support"})
        with self.assertRaisesRegex(ValueError, "positive"):
            parallel_module_batches(nodes, [core, app, support], max_parallel=0)

    def test_full_extraction_inventory_includes_manifest_and_compilation_plugins(self):
        from ci_support import swift_source_files
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            names = {"Sources/App/A.swift", "Plugins/CompileLocalizations/plugin.swift", "Package.swift"}
            for name in names:
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("// authored fixture")
            self.assertEqual(swift_source_files(root, "full", tracked=False, include_build_inputs=True), names)
            self.assertEqual(swift_source_files(root, "shipping", tracked=False), {"Sources/App/A.swift"})

    def test_replay_inventory_detects_new_untracked_swift_file_without_running_git(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "Sources/App/A.swift"
            source.parent.mkdir(parents=True)
            source.write_text("struct A {}")
            with patch("ci_support.subprocess.check_output", return_value=b"Sources/App/A.swift\0"):
                before = CODEQL_BUILD.source_hashes(root)
            source.with_name("B.swift").write_text("struct B {}")
            with patch("ci_support.subprocess.check_output") as git_command:
                after = CODEQL_BUILD.source_hashes(root, tracked=False)
            git_command.assert_not_called()
            self.assertNotEqual(before, after)
            self.assertEqual(set(after), {"Sources/App/A.swift", "Sources/App/B.swift"})

    def test_mutated_compiler_binary_rejects_replay_before_compiling(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            compiler = directory / "swiftc"
            compiler.write_bytes(b"changed compiler")
            plan = directory / "plan.json"
            plan.write_text(json.dumps({"scope": "full", "compiler": str(compiler), "compiler_sha256": "old",
                                        "revision": "a", "toolchain": "one", "sources": {}}))
            with (patch.object(CODEQL_BUILD, "PLAN", plan),
                  patch.object(CODEQL_BUILD, "identity", return_value={"revision": "a", "toolchain": "one"}),
                  patch.object(CODEQL_BUILD, "source_hashes", return_value={}),
                  self.assertRaisesRegex(ValueError, "compiler changed")):
                CODEQL_BUILD.replay()

    def test_shipping_scope_retains_support_warmup_and_excludes_verification_module(self):
        from ci_support import swift_source_files
        names = b"Sources/App/A.swift\0Sources/ShaarVerification/Probe.swift\0Tests/TestSupport/Seed.swift\0"
        with patch("ci_support.subprocess.check_output", return_value=names):
            self.assertEqual(len(swift_source_files(ROOT)), 3)
            self.assertEqual(swift_source_files(ROOT, "shipping"), {"Sources/App/A.swift", "Tests/TestSupport/Seed.swift"})
            with self.assertRaises(ValueError):
                swift_source_files(ROOT, "unknown")

    def test_scope_mismatch_rejects_plan_before_any_compiler_runs(self):
        with tempfile.TemporaryDirectory() as temporary:
            plan = Path(temporary) / "plan.json"
            plan.write_text(json.dumps({"scope": "full"}))
            with patch.object(CODEQL_BUILD, "PLAN", plan), self.assertRaisesRegex(ValueError, "scope changed"):
                CODEQL_BUILD.replay("shipping")

    def test_support_module_is_retained_but_test_targets_are_outside_default_build_inventory(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            self.assertEqual(CODEQL_BUILD.command_sources([
                "Tests/TestSupport/SeededGenerator.swift", "Tests/BrowserCoreTests/Cases.swift",
            ], root), {"Tests/TestSupport/SeededGenerator.swift"})

    def test_plan_keeps_argument_arrays_and_rejects_missing_or_duplicate_sources(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "Sources/Core/With Space.swift"
            source.parent.mkdir(parents=True)
            source.write_text("struct Example {}")
            response = root / "build/sources"
            response.parent.mkdir()
            response.write_text(json.dumps(str(source)))
            compiler = Path("/toolchain/swiftc")
            line = f"{compiler} -module-name Core -whole-module-optimization -target arm64-apple-macosx26.0 @{response}"
            expected = {"Sources/Core/With Space.swift"}
            commands = CODEQL_BUILD.compiler_commands(line, root, compiler, expected)
            self.assertEqual(commands[0][-1], "@" + str(response))
            with self.assertRaisesRegex(ValueError, "omitted"):
                CODEQL_BUILD.compiler_commands(line, root, compiler, expected | {"Sources/Other.swift"})
            with self.assertRaisesRegex(ValueError, "Duplicate"):
                CODEQL_BUILD.compiler_commands(line + "\n" + line, root, compiler, expected)

    def test_response_file_cannot_escape_owned_build_directory(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            response = root / "outside"
            response.write_text("Sources/Core.swift")
            with self.assertRaisesRegex(ValueError, "response file"):
                CODEQL_BUILD.command_sources(["@" + str(response)], root)

    def test_changed_source_or_toolchain_rejects_replay_before_compiling(self):
        with tempfile.TemporaryDirectory() as temporary:
            plan = Path(temporary) / "plan.json"
            plan.write_text(json.dumps({"scope": "full", "revision": "a", "toolchain": "one", "sources": {"Sources/A.swift": "old"}}))
            with (patch.object(CODEQL_BUILD, "PLAN", plan),
                  patch.object(CODEQL_BUILD, "identity", return_value={"revision": "a", "toolchain": "one"}),
                  patch.object(CODEQL_BUILD, "source_hashes", return_value={"Sources/A.swift": "new"}),
                  patch.object(CODEQL_BUILD.subprocess, "check_output") as compile_command,
                  self.assertRaisesRegex(ValueError, "source content changed")):
                CODEQL_BUILD.replay()
            compile_command.assert_not_called()


if __name__ == "__main__":
    unittest.main()
