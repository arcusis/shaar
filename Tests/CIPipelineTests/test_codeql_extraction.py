# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "check_codeql_extraction", ROOT / "scripts/check-codeql-extraction.py"
)
EXTRACTION = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(EXTRACTION)
BUILD_SPEC = importlib.util.spec_from_file_location("codeql_build", ROOT / "scripts/codeql-build.py")
BUILD = importlib.util.module_from_spec(BUILD_SPEC)
BUILD_SPEC.loader.exec_module(BUILD)


class CodeQLBuildTests(unittest.TestCase):
    def test_intel_job_plans_only_shipping_before_tracing_and_checks_coverage(self):
        workflow = (ROOT / ".github/workflows/ci-codeql.yml").read_text()
        self.assertIn("matrix.language == 'swift' && 'macos-26-intel' || 'ubuntu-24.04'", workflow)
        before, after = workflow.split("codeql-action/init@")
        self.assertIn("if: matrix.language == 'swift' && !inputs.full\n"
                      '        run: .venv/bin/python scripts/codeql-build.py prepare --scope "$CI_SWIFT_SCOPE"', before)
        trace, analysis = after.split("codeql-action/analyze@")
        self.assertIn("codeql-build.py full\n", trace)
        self.assertIn('codeql-build.py replay --scope "$CI_SWIFT_SCOPE"', trace)
        self.assertIn("check-codeql-extraction.py", analysis)

    def test_full_build_and_replay_use_whole_arm64_modules(self):
        for scratch in ("build/swiftpm/codeql", "build/swiftpm/codeql-full"):
            with self.subTest(scratch=scratch):
                args = BUILD.swift_build_arguments(scratch)
                self.assertEqual(args[args.index("--scratch-path") + 1], scratch)
                self.assertEqual(args[args.index("--jobs") + 1], "2")
                self.assertEqual(args[args.index("--arch") + 1], "arm64")
                flags = [args[i + 1] for i, arg in enumerate(args) if arg == "-Xswiftc"]
                self.assertIn("-whole-module-optimization", flags)
                self.assertIn("-no-emit-module-separately-wmo", flags)
                self.assertEqual(flags[flags.index("-num-threads") + 1], "2")
                self.assertFalse(any("batch" in flag or "skip-non-inlinable" in flag for flag in flags))
                BUILD.validate_compilation(["swiftc", "-target", "arm64-apple-macosx26.0", *flags])

    def test_full_build_traces_manifest_without_preparing_imports(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            scratch = "build/swiftpm/codeql-full"
            with (patch.object(BUILD, "ROOT", root), patch.object(BUILD, "prepare") as prepare,
                  patch.object(BUILD, "Commands") as checks):
                BUILD.full_build()
                prepare.assert_not_called()
                checks.return_value.run.assert_called_once_with(
                    "full-build", [*BUILD.swift_build_arguments(scratch), "--manifest-cache", "none"])
                (root / scratch).mkdir(parents=True)
                with self.assertRaisesRegex(ValueError, "fresh scratch"):
                    BUILD.full_build()


class CodeQLExtractionTests(unittest.TestCase):
    def test_full_check_requires_every_browser_source_even_if_the_build_succeeds(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            report = root / "extracted.json"
            browser = ["Sources/ArcusisBrowser/A.swift", "Sources/ArcusisBrowser/B.swift"]
            others = ["Package.swift", "Plugins/CompileLocalizations/plugin.swift", "Sources/BrowserCore/Core.swift",
                      "Sources/ShaarVerification/Probe.swift", "Tests/TestSupport/Seed.swift"]
            for name in browser + others:
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).touch()
            for count in range(len(browser) + 1):
                files = others + browser[:count] + ["Sources/BrowserCore/Core.swift", "Generated.swift"]
                rows = [[{"label": str(root / name)}] for name in files]
                report.write_text(json.dumps({"#select": {"tuples": rows}}))
                with (self.subTest(browser_files=count), patch.object(EXTRACTION, "ROOT", root),
                      patch.object(sys, "argv", ["check-codeql-extraction.py", str(report), "--scope", "full"]),
                      patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": ""}), patch.object(sys, "stdout", io.StringIO())):
                    self.assertEqual(EXTRACTION.main(), int(count < len(browser)))
                    coverage = json.loads((root / "coverage.json").read_text())
                    self.assertEqual(coverage["expected"], len(browser + others))
                    self.assertEqual(coverage["missing"], browser[count:])

    def test_coverage_writer_rejects_symlinked_parent_without_touching_target(self):
        with tempfile.TemporaryDirectory() as temporary, tempfile.TemporaryDirectory() as outside:
            root = Path(temporary)
            external = Path(outside)
            sentinel = external / "keep.txt"
            sentinel.write_text("preserve", encoding="utf-8")
            linked = root / "linked"
            linked.symlink_to(external, target_is_directory=True)

            with self.assertRaisesRegex(ValueError, "output directory must not be a symlink"):
                EXTRACTION.write_coverage_report(linked / "extraction.json", {"missing": []})

            self.assertEqual(sentinel.read_text(encoding="utf-8"), "preserve")
            self.assertFalse((external / "coverage.json").exists())


if __name__ == "__main__":
    unittest.main()
