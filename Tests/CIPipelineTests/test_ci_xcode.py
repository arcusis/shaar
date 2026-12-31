# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""One Xcode for every job that compiles, named in one line, and the few jobs that keep another."""

import contextlib
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import ci_engine  # noqa: E402
import ci_xcode  # noqa: E402

GITHUB = ROOT / ".github"
WORKFLOWS = GITHUB / "workflows"
PINNED_RUNNERS = ("needs.plan.outputs.xcode_runner", "inputs.runner")
# Jobs on another macOS runner, and why. Everything else that needs a Mac uses the pinned Xcode.
OTHER_RUNNERS = {
    ("webkit-store-lifetime.yml", "lifetime"): "compares WebKit store removal across system versions",
    ("ci-engine.yml", "probes-initial"): "runs the app on the oldest macOS it supports",
    ("ci-codeql.yml", "analyze"): "CodeQL cannot use Swift 6.4 or macOS 27",
    ("source-checks.yml", "shipping-probe-guard"): "proves that the code still builds for CodeQL",
    ("source-checks.yml", "text"): "reads the text of pictures, which the hosted macOS 27 cannot",
    ("source-checks.yml", "debug-tests"): "builds the tests for the two jobs that read text",
    ("source-checks.yml", "localization-captures"): "uses the shared debug test bundle",
    ("source-checks.yml", "visuals"): "reads the text of pictures, which the hosted macOS 27 cannot",
    ("real-window.yml", "test"): "drives the finished app on the macOS chosen for the run",
    ("real-window.yml", "signed"): "drives the finished app, and starts it on two versions of macOS",
}


def job_blocks(workflow: Path) -> dict[str, str]:
    jobs = workflow.read_text().split("\njobs:\n", 1)[1]
    parts = re.split(r"^  ([a-z][a-z0-9-]*):\n", jobs, flags=re.MULTILINE)
    return dict(zip(parts[1::2], parts[2::2]))


def runner_of(block: str) -> str:
    found = re.search(r"^    runs-on: (.+)$", block, re.MULTILINE)
    return found.group(1) if found else ""


def mac_jobs() -> dict[tuple[str, str], str]:
    found = {}
    for workflow in sorted(WORKFLOWS.glob("*.yml")):
        for name, block in job_blocks(workflow).items():
            runner = runner_of(block)
            if runner and runner != "ubuntu-24.04":
                found[workflow.name, name] = block
    return found


class XcodePinTests(unittest.TestCase):
    def pin(self, content) -> Path:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        path = Path(directory.name) / "xcode.json"
        path.write_text(content if isinstance(content, str) else json.dumps(content))
        return path

    def test_the_repository_pin_is_valid_and_one_line(self):
        pin = ci_xcode.load_pin()
        self.assertEqual(pin.developer_dir, f"/Applications/Xcode_{pin.version}.app/Contents/Developer")
        self.assertEqual(len(ci_xcode.PIN.read_text().splitlines()), 1)

    def test_a_damaged_pin_is_refused(self):
        good = {"runner": "xcode-27", "version": "27.3", "build": "27C47"}
        self.assertEqual(ci_xcode.load_pin(self.pin(good)).build, "27C47")
        for bad in ("", "[]", {}, dict(good, extra="1"), dict(good, build=27), dict(good, build="27C47\n"),
                    dict(good, version="27.3/../../tmp"), dict(good, runner="xcode-27\nfull=true")):
            with self.subTest(pin=bad), self.assertRaises(ValueError):
                ci_xcode.load_pin(self.pin(bad))
        with self.assertRaises(ValueError):
            ci_xcode.load_pin(self.pin(good).with_name("missing.json"))

    def select(self, version_output: str) -> tuple[int, str, str]:
        with tempfile.TemporaryDirectory() as directory:
            environment = Path(directory) / "env"
            environment.touch()
            printed = io.StringIO()
            answer = subprocess.CompletedProcess([], 0, version_output, "")
            with (patch.dict(os.environ, {"GITHUB_ENV": str(environment)}),
                  patch.object(ci_xcode.subprocess, "run", return_value=answer) as command,
                  contextlib.redirect_stdout(printed)):
                status = ci_xcode.main()
            self.assertEqual(command.call_args.kwargs["env"]["DEVELOPER_DIR"], ci_xcode.load_pin().developer_dir)
            return status, environment.read_text(), printed.getvalue()

    def test_the_pinned_build_is_selected_for_the_following_steps(self):
        pin = ci_xcode.load_pin()
        status, environment, _ = self.select(f"Xcode {pin.version}\nBuild version {pin.build}\n")
        self.assertEqual((status, environment), (0, f"DEVELOPER_DIR={pin.developer_dir}\n"))

    def test_another_or_a_missing_xcode_fails_and_selects_nothing(self):
        pin = ci_xcode.load_pin()
        for output in (f"Xcode {pin.version}\nBuild version 27C46\n", ""):
            with self.subTest(output=output):
                status, environment, printed = self.select(output)
                self.assertEqual((status, environment), (1, ""))
                self.assertIn(f"expected Xcode {pin.version} build {pin.build}", printed)


class XcodeUseTests(unittest.TestCase):
    def test_every_mac_job_uses_the_pinned_runner_or_is_a_known_exception(self):
        jobs = mac_jobs()
        others = {key for key, block in jobs.items()
                  if not any(runner in runner_of(block) for runner in PINNED_RUNNERS)}
        self.assertEqual(others, set(OTHER_RUNNERS))
        self.assertGreater(len(jobs), len(others))

    def test_every_job_on_the_pinned_runner_checks_the_build_before_it_works(self):
        setup = (GITHUB / "actions/ci-setup/action.yml").read_text()
        self.assertLess(setup.index("run: python3 scripts/ci_xcode.py"), setup.index("Install uv"))
        self.assertIn("if: runner.os == 'macOS' && inputs.xcode != 'image'", setup)
        self.assertIn("    default: pinned\n", setup)
        for key, block in mac_jobs().items():
            if key in OTHER_RUNNERS:
                continue
            with self.subTest(job=key):
                self.assertIn("uses: ./.github/actions/ci-setup\n", block)
                self.assertNotIn("xcode: image", block)
                self.assertNotIn("DEVELOPER_DIR", block)

    def test_callers_pass_the_runner_of_the_plan(self):
        for key, block in job_blocks(WORKFLOWS / "source-checks.yml").items():
            called = re.search(r"uses: \./\.github/workflows/(ci-[a-z-]+\.yml)", block)
            if not called or "${{ inputs.runner }}" not in (WORKFLOWS / called.group(1)).read_text():
                continue
            with self.subTest(job=key):
                self.assertIn("      runner: ${{ needs.plan.outputs.xcode_runner }}\n", block)

    def test_version_and_build_are_written_nowhere_else_in_the_pipeline(self):
        pin = ci_xcode.load_pin()
        for path in sorted(GITHUB.rglob("*.y*ml")):
            with self.subTest(path=path.name):
                text = path.read_text()
                self.assertNotIn(pin.build, text)
                self.assertNotIn(f"Xcode_{pin.version}", text)
                self.assertNotIn(f"runs-on: {pin.runner}", text)

    def test_the_job_for_codeql_compiles_with_the_command_of_codeql(self):
        guard = job_blocks(WORKFLOWS / "source-checks.yml")["shipping-probe-guard"]
        codeql = (WORKFLOWS / "ci-codeql.yml").read_text()
        command = ".venv/bin/python scripts/codeql-build.py full"
        self.assertIn(command, guard)
        self.assertIn(command, codeql)
        self.assertIn("runs-on: macos-26\n", guard)
        self.assertIn("swift build -c release --product ArcusisBrowser", guard)
        self.assertNotIn("--with-engine", guard)
        for block in (guard, codeql):
            self.assertIn("xcode: image\n", block)

    def test_app_store_and_scale_jobs_use_isolated_products_on_the_pinned_runner(self):
        jobs = job_blocks(WORKFLOWS / "source-checks.yml")
        required = re.search(r"needs: \[(.*)\]", jobs["required"])[1].split(", ")
        for name in ("appstore", "scale-benchmark"):
            with self.subTest(stage=name):
                self.assertIn(name, required)
                self.assertEqual(runner_of(jobs[name]), "${{ needs.plan.outputs.xcode_runner }}")
                self.assertIn(f"mode: {name}\n", jobs[name])
                self.assertNotIn("products:", jobs[name])
                self.assertIn(f"build/swiftpm/{name}", (ROOT / "scripts/ci-stage.py").read_text())
                self.assertIn(f"run: .venv/bin/python scripts/ci-stage.py {name}\n", jobs[name])
                self.assertIn(f"if: failure() || github.event_name == 'schedule' || hashFiles('build/ci/*/retries.json') != ''\n        with:\n          stage: {name}\n", jobs[name])
        self.assertIn("if: needs.plan.outputs.full == 'true'", jobs["appstore"])
        self.assertIn("github.event_name == 'schedule' || (github.event_name == 'workflow_dispatch' "
                      "&& inputs.deep_checks)", jobs["scale-benchmark"])


class BundleFromAnotherMacTests(unittest.TestCase):
    def test_the_shards_expect_the_toolchain_of_the_build_job(self):
        build = {"CI_SOURCE_TREE": "a" * 40, "CI_TOOLCHAIN_ID": "newest"}
        shard = {"CI_SOURCE_TREE": "a" * 40, "CI_TOOLCHAIN_ID": "older", "CI_BUNDLE_TOOLCHAIN_ID": "newest"}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "ThirdParty/ChromiumEngine").mkdir(parents=True)
            (root / "ThirdParty/ChromiumEngine/pin.json").write_text(json.dumps({"sha256": "e" * 64}))
            bundle = root / "build" / ci_engine.BUNDLE_NAME
            bundle.mkdir(parents=True)
            output = root / "build/ci/engine-build"
            output.mkdir(parents=True)
            with patch.dict(os.environ, build):
                os.environ.pop("CI_BUNDLE_TOOLCHAIN_ID", None)
                ci_engine.archive_bundle(root, output)
            with patch.dict(os.environ, shard):
                self.assertTrue(ci_engine.validate_bundle_archive(root, output).is_file())
            for change in ({"CI_BUNDLE_TOOLCHAIN_ID": "third"}, {"CI_BUNDLE_TOOLCHAIN_ID": ""},
                           {"CI_SOURCE_TREE": "b" * 40}):
                with (self.subTest(change=change), patch.dict(os.environ, dict(shard, **change)),
                      self.assertRaisesRegex(ValueError, "toolchain")):
                    ci_engine.validate_bundle_archive(root, output)

    def test_the_identity_goes_from_the_build_job_to_the_shards(self):
        bundle = (WORKFLOWS / "ci-engine-bundle.yml").read_text()
        engine = (WORKFLOWS / "ci-engine.yml").read_text()
        checks = (WORKFLOWS / "source-checks.yml").read_text()
        self.assertIn('echo "toolchain=$CI_TOOLCHAIN_ID" >> "$GITHUB_OUTPUT"', bundle)
        self.assertIn("value: ${{ jobs.prepare.outputs.toolchain }}", bundle)
        self.assertIn("bundle_toolchain: ${{ needs.engine-bundle.outputs.toolchain }}", checks)
        self.assertIn("CI_BUNDLE_TOOLCHAIN_ID: ${{ inputs.bundle_toolchain }}", engine)


if __name__ == "__main__":
    unittest.main()
