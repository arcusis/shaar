# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Standalone probe runners selected by changed paths and spread over the engine shards."""

from collections import Counter
import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import ci_engine  # noqa: E402
import engine_probe_runners as RUNNERS  # noqa: E402


def load_script(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), ROOT / "scripts" / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


STAGES = load_script("ci-stage")
PLAN = load_script("ci-plan")


class RunnerRegistryTests(unittest.TestCase):
    def test_every_runner_script_exists_and_takes_the_bundle_path(self):
        for runner in RUNNERS.PROBE_RUNNERS:
            with self.subTest(runner=runner.name):
                script = ROOT / runner.script_path
                self.assertTrue(script.is_file(), script)
                self.assertIn('"--app"', script.read_text())

    def test_every_trigger_names_a_real_path(self):
        triggers = [*RUNNERS.SHARED_TRIGGERS]
        for runner in RUNNERS.PROBE_RUNNERS:
            triggers.extend(runner.triggers)
        for trigger in triggers:
            with self.subTest(trigger=trigger):
                # Triggers are path prefixes, so a file name stem is as valid as a directory.
                matches = list(ROOT.glob(f"{trigger}*"))
                self.assertTrue(matches, f"{trigger} was renamed or removed")

    def test_runner_names_and_weights_are_valid(self):
        names = active_runners()
        self.assertEqual(len(names), len(set(names)))
        self.assertTrue(all(runner.weight_seconds > 0 for runner in RUNNERS.PROBE_RUNNERS))

    def test_commands_pass_the_bundle_and_a_unique_output_location(self):
        app = Path("/work/build/Shaar Verification.app")
        directory = Path("/work/build/ci/engine-shard-engine-1")
        commands = {
            runner.name: runner.command("python", app, directory) for runner in RUNNERS.PROBE_RUNNERS
        }
        for name, command in commands.items():
            with self.subTest(runner=name):
                self.assertEqual(command[0], "python")
                self.assertEqual(command[command.index("--app") + 1], str(app))
        self.assertEqual(commands["https-only"], [
            "python", "scripts/test-shaar-https-only.py", "--app", str(app)])
        self.assertEqual(
            commands["web-share"][-2:], ["--receipt", str(directory / "web-share.receipt.json")])
        self.assertEqual(
            commands["website-permission"][-2:],
            ["--evidence", str(directory / "website-permission-evidence")])
        self.assertEqual(
            commands["device-choosers"][-2:],
            ["--screenshot-dir", str(directory / "device-choosers-screenshots")])


def active_runners() -> list[str]:
    return [runner.name for runner in RUNNERS.PROBE_RUNNERS if runner.blocked_by is None]


class RunnerSelectionTests(unittest.TestCase):
    def test_blocked_runners_name_their_issue_and_are_never_selected(self):
        blocked = [runner for runner in RUNNERS.PROBE_RUNNERS if runner.blocked_by]
        self.assertEqual({runner.name for runner in blocked}, set())
        for runner in blocked:
            with self.subTest(runner=runner.name):
                self.assertRegex(runner.blocked_by, r"^#\d+$")
                self.assertNotIn(runner.name, RUNNERS.runners_for_paths([runner.script_path]))
                self.assertNotIn(runner.name, RUNNERS.runners_for_paths(None))
        self.assertEqual(RUNNERS.blocked_runners(), [])

    def test_no_diff_selects_every_runner(self):
        self.assertEqual(
            RUNNERS.runners_for_paths(None), active_runners())

    def test_unrelated_changes_select_nothing(self):
        self.assertEqual(RUNNERS.runners_for_paths(["Notebook/Anything.md", "website/index.html"]), [])
        self.assertEqual(RUNNERS.runners_for_paths(["Sources/ArcusisBrowser/SidebarView.swift"]), [])

    def test_a_feature_change_selects_only_its_runner(self):
        cases = {
            "Sources/ShaarVerification/HttpsOnlyProbe.swift": ["https-only"],
            "Sources/ArcusisBrowser/WebShareSheet.swift": ["web-share"],
            "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_devtools.cc":
                ["devtools-f12-route"],
            "scripts/test-device-choosers.py": ["device-choosers"],
            "Sources/ArcusisBrowser/FaviconCache.swift": ["favicon"],
            "Sources/ShaarVerification/BeforeUnloadQuitProbe.swift": ["beforeunload-quit"],
            "Sources/ShaarVerification/PaymentProbe.swift": ["payment-request"],
            "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/payments/shaar_payments.mm":
                ["payment-request"],
            "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/javascript_dialogs/"
            "shaar_javascript_dialogs.cc": ["beforeunload-quit"],
            "Sources/ArcusisBrowser/SavePageCommand.swift": ["save-page"],
            "Sources/ShaarVerification/DownloadBubbleProbe.swift": ["download-bubble"],
            "Sources/ArcusisBrowser/NativeWindowPlacement.swift": ["popup-windows"],
            "ThirdParty/ChromiumEngine/devtools-frontend/front_end/panels/shaar/server-log/"
            "server-log.ts": ["server-log"],
            "Sources/ArcusisBrowser/HTMLFullscreenPresentation.swift": ["fullscreen"],
            "Sources/ShaarVerification/FullscreenPrivateWindowCases.swift": ["fullscreen"],
            "Sources/ArcusisBrowser/BrowserEngineMedia.swift": ["fullscreen"],
        }
        for path, expected in cases.items():
            with self.subTest(path=path):
                self.assertEqual(RUNNERS.runners_for_paths([path]), expected)

    def test_shared_engine_inputs_select_every_runner(self):
        everything = active_runners()
        for path in (
            "ThirdParty/ChromiumEngine/pin.json",
            "ThirdParty/ChromiumEngine/patches/0001-example.patch",
            "Sources/ChromiumBridge/ChromiumRuntime.mm",
            "scripts/probe_runner.py",
            "Sources/ShaarVerification/ProbeHelpers.swift",
            "scripts/engine_probe_runners.py",
        ):
            with self.subTest(path=path):
                self.assertEqual(RUNNERS.runners_for_paths(["Notebook/A.md", path]), everything)

    def test_runner_names_parse_validate_and_deduplicate(self):
        self.assertEqual(RUNNERS.parse_runner_names(""), [])
        self.assertEqual(RUNNERS.parse_runner_names("web-share,https-only,web-share"),
                         ["web-share", "https-only"])
        with self.assertRaises(ValueError):
            RUNNERS.parse_runner_names("web-share,not-a-runner")

    def test_plan_runs_every_runner_for_scheduled_and_manual_runs_and_the_diff_otherwise(self):
        everything = active_runners()
        for event in ("schedule", "workflow_dispatch"):
            self.assertEqual(PLAN.engine_probe_runners(["Notebook/A.md"], event), everything)
        self.assertEqual(
            PLAN.engine_probe_runners(["Sources/ShaarVerification/WebShareProbe.swift"], "merge_group"),
            ["web-share"])
        self.assertEqual(PLAN.engine_probe_runners(["Notebook/A.md"], "merge_group"), [])
        self.assertEqual(PLAN.engine_probe_runners(None, "push"), everything)

    def test_plan_publishes_the_selection_for_the_engine_jobs(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            event = root / "event.json"
            event.write_text(json.dumps({}))
            output = root / "output.txt"
            summary = root / "summary.md"
            environment = {
                "GITHUB_EVENT_PATH": str(event), "GITHUB_EVENT_NAME": "schedule",
                "GITHUB_OUTPUT": str(output), "GITHUB_STEP_SUMMARY": str(summary),
                "GITHUB_SHA": "0" * 40,
            }
            with patch.dict(os.environ, environment, clear=True):
                self.assertEqual(PLAN.main(), 0)
            published = dict(line.split("=", 1) for line in output.read_text().splitlines() if "=" in line)
            self.assertEqual(
                published["engine_probes"], ",".join(active_runners()))
            self.assertIn("Standalone probe runners", summary.read_text())
            self.assertIn("Blocked by known bugs: **none**",
                          summary.read_text())


class RunnerShardTests(unittest.TestCase):
    def test_every_selected_runner_lands_on_exactly_one_shard(self):
        names = active_runners()
        for iterations in (1, 3):
            placed = Counter(
                name
                for shard in ci_engine.engine_shards(iterations)
                for name in ci_engine.shard_runners(shard, iterations, names)
            )
            self.assertEqual(placed, Counter(names))

    def test_runners_go_to_the_lightest_shards(self):
        names = active_runners()
        loads = {
            shard: sum(ci_engine.ENGINE_PROBE_WEIGHTS_SECONDS[mode] for mode, _ in assigned)
            for shard, assigned in ci_engine._engine_shard_assignments(1).items()
        }
        for shard in ci_engine.engine_shards(1):
            loads[shard] += sum(
                RUNNERS.RUNNERS_BY_NAME[name].weight_seconds
                for name in ci_engine.shard_runners(shard, 1, names))
        self.assertLessEqual(max(loads.values()) - min(loads.values()), 120)

    def test_no_selection_adds_nothing_and_unknown_shards_are_rejected(self):
        for shard in ci_engine.engine_shards(1):
            self.assertEqual(ci_engine.shard_runners(shard, 1, []), [])
        with self.assertRaises(ValueError):
            ci_engine.shard_runners("engine-9", 1, ["web-share"])

    def test_a_shard_runs_its_runners_after_probes_and_a_failure_does_not_skip_the_next(self):
        checks = SimpleNamespace(results=[], directory=Path("/tmp/shard"))
        commands = []

        def run(name, command, **_kwargs):
            commands.append((name, command))
            return 1 if name == "runner-https-only" else 0

        checks.run = run
        with (patch.object(STAGES, "require_hosted_mac"),
              patch.object(STAGES, "restore_bundle"),
              patch.object(STAGES, "CrashReportCollector"),
              patch.object(STAGES, "shard_modes", return_value=[("baseline", range(1, 2))]),
              patch.object(STAGES, "shard_runners", return_value=["https-only", "web-share"]),
              patch.object(STAGES, "run_probe_iterations") as probes):
            STAGES.run_engine_shard(checks, "engine-1", 1, ["https-only", "web-share"])
        probes.assert_called_once()
        self.assertEqual([name for name, _ in commands],
                         ["verification-signature", "runner-https-only", "runner-web-share"])
        self.assertIn("scripts/test-web-share.py", commands[-1][1])

    def test_workflows_pass_the_selection_from_the_plan_to_the_shards(self):
        source_checks = (ROOT / ".github/workflows/source-checks.yml").read_text()
        engine = (ROOT / ".github/workflows/ci-engine.yml").read_text()
        self.assertIn("engine_probes: ${{ steps.plan.outputs.engine_probes }}", source_checks)
        self.assertIn("runners: ${{ needs.plan.outputs.engine_probes }}", source_checks)
        self.assertIn("CI_RUNNERS: ${{ inputs.runners }}", engine)
        self.assertIn('--runners "$CI_RUNNERS"', engine)


if __name__ == "__main__":
    unittest.main()
