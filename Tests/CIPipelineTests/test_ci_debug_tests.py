# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""One debug build of the tests serves the visual shards and the localization captures."""

import importlib.util
import json
import os
from contextlib import redirect_stdout
import io
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
SPEC = importlib.util.spec_from_file_location("ci_stage_debug_tests", ROOT / "scripts/ci-stage.py")
STAGES = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(STAGES)

JOB = {"GITHUB_SHA": "a" * 40, "CI_TOOLCHAIN_ID": "toolchain-1"}
BUILD = ["swift", "build", "--build-tests", "--jobs", str(min(os.cpu_count() or 1, 6)), "--force-resolved-versions"]


class DebugTestsTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.shared = self.root / "build/ci/debug-tests"
        self.shared.mkdir(parents=True)
        self.log = io.StringIO()
        for change in (patch.object(STAGES, "ROOT", self.root), patch.dict(os.environ, JOB),
                       redirect_stdout(self.log)):
            change.__enter__()
            self.addCleanup(change.__exit__, None, None, None)

    def products(self):
        return self.root / ".build/arm64-apple-macosx/debug"

    def write_build(self):
        test = self.products() / "PackageTests.xctest/Contents/MacOS/PackageTests"
        test.parent.mkdir(parents=True)
        test.write_text("tests")
        test.chmod(0o755)
        framework = self.products() / "Sparkle.framework/Versions"
        (framework / "B/Modules").mkdir(parents=True)
        (framework / "B/Modules/module.modulemap").write_text("map")
        (framework / "Current").symlink_to("B")
        (self.root / ".build/debug").symlink_to("arm64-apple-macosx/debug")
        for name in ("App.build/main.o", "ModuleCache/a.pcm", "index/store", "Modules/App.swiftmodule"):
            path = self.products() / name
            path.parent.mkdir(parents=True)
            path.write_text("only for the compiler")

    def pack(self, build_status=0):
        def run(name, arguments, **options):
            if name == "pack":
                return subprocess.run(arguments, cwd=self.root, check=True).returncode
            self.assertEqual((name, arguments), ("build", BUILD))
            return build_status

        checks = Mock(directory=self.shared, run=Mock(side_effect=run))
        (self.shared / "metadata.json").write_text(json.dumps(
            {"revision": JOB["GITHUB_SHA"], "toolchain": JOB["CI_TOOLCHAIN_ID"]}))
        STAGES.pack_debug_tests(checks)

    def prepare(self):
        """The commands that a job runs before its tests."""
        checks = Mock()
        checks.run.return_value = 0
        self.assertEqual(STAGES.prepare_debug_tests(checks, "visual-build"), 0)
        return [call.args for call in checks.run.call_args_list]

    def test_packed_build_comes_back_without_what_only_the_compiler_reads(self):
        self.write_build()
        self.pack()
        shutil.rmtree(self.root / ".build")
        self.assertEqual(self.prepare(), [])
        self.assertTrue(os.access(self.products() / "PackageTests.xctest/Contents/MacOS/PackageTests", os.X_OK))
        self.assertTrue((self.root / ".build/debug/Sparkle.framework/Versions/Current/Modules/module.modulemap")
                        .is_file())
        self.assertTrue((self.products() / "Sparkle.framework/Versions/Current").is_symlink())
        self.assertEqual(sorted(path.name for path in self.products().iterdir()),
                         ["PackageTests.xctest", "Sparkle.framework"])

    def test_failed_build_is_not_packed(self):
        self.pack(build_status=1)
        self.assertFalse((self.shared / STAGES.DEBUG_TESTS_ARCHIVE).exists())

    def test_job_without_a_usable_shared_build_builds_the_tests_itself(self):
        self.write_build()
        self.pack()
        archive, metadata = self.shared / STAGES.DEBUG_TESTS_ARCHIVE, self.shared / "metadata.json"
        good = metadata.read_text()
        cases = {
            "other commit": lambda: metadata.write_text(good.replace("a" * 40, "b" * 40)),
            "other toolchain": lambda: metadata.write_text(good.replace("toolchain-1", "toolchain-2")),
            "damaged archive": lambda: (metadata.write_text(good), archive.write_bytes(b"damaged")),
            "no archive": lambda: archive.unlink(),
            "no download": lambda: shutil.rmtree(self.shared),
        }
        for name, damage in cases.items():
            with self.subTest(case=name):
                damage()
                self.assertEqual(self.prepare(), [("visual-build", BUILD)])
                self.assertFalse((self.root / ".build").exists())
        self.assertEqual(self.log.getvalue().count("::warning title="), len(cases))

    def test_localization_runs_the_shared_tests_without_compiling(self):
        self.write_build()
        self.pack()
        shutil.rmtree(self.root / ".build")
        checks = Mock()
        with patch.object(STAGES, "require_hosted_mac"):
            STAGES.run_localization_captures(checks)
        checks.run.assert_called_once_with("localization-captures", [sys.executable, "scripts/test-localization.py"])

    def test_workflow_builds_once_and_no_job_is_skipped_without_the_shared_build(self):
        workflow = (ROOT / ".github/workflows/source-checks.yml").read_text()

        def section(job):
            return workflow.split(f"\n  {job}:\n", 1)[1].split("\n\n  ", 1)[0]

        self.assertIn("ci-stage.py debug-tests", section("debug-tests"))
        self.assertIn("name: ci-debug-tests-${{ github.run_id }}", section("debug-tests"))
        for job in ("visuals", "text", "localization-captures"):
            with self.subTest(job=job):
                self.assertIn("needs: [plan, debug-tests]", section(job))
                self.assertIn("if: ${{ !cancelled() && needs.plan.outputs.full == 'true' && "
                              "needs.debug-tests.result != 'cancelled' }}", section(job))
                download = section(job).split("- name: Download the shared debug build", 1)[1]
                self.assertIn("continue-on-error: true", download)
                self.assertIn("name: ci-debug-tests-${{ github.run_id }}", download)
        # A build of one Xcode cannot serve the tests of another.
        for job in ("debug-tests", "visuals", "text", "localization-captures"):
            self.assertIn("runs-on: macos-26\n", section(job))
            self.assertIn("xcode: image\n", section(job))


if __name__ == "__main__":
    unittest.main()
