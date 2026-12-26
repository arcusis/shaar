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
    def test_swift_job_prepares_imports_before_tracing_and_checks_coverage_on_arm(self):
        workflow = (ROOT / ".github/workflows/ci-codeql.yml").read_text()
        self.assertIn("matrix.language == 'swift' && 'macos-26' || 'ubuntu-24.04'", workflow)
        self.assertLess(workflow.index("codeql-build.py prepare --emit-imports"), workflow.index("codeql-action/init@"))
        self.assertLess(workflow.index("codeql-action/init@"), workflow.index("codeql-build.py full --prepared"))
        self.assertLess(workflow.index("codeql-action/analyze@"), workflow.index("check-codeql-extraction.py"))

    def test_import_preparation_only_emits_modules_and_preserves_the_traced_command(self):
        from swift_build_plan import module_emission
        command = ["swiftc", "-module-name", "ArcusisBrowser", "-c", "-j1", "-incremental",
                   "-emit-module", "-emit-module-path", "App.swiftmodule", "-output-file-map", "outputs.json",
                   "-no-emit-module-separately", "-enable-batch-mode", "-driver-batch-size-limit", "32",
                   "-target", "arm64-apple-macosx26.0", "-Onone", "-gnone", "-I", "Modules", "@sources"]
        original = command.copy()
        imports = module_emission(command)
        self.assertEqual(command, original)
        self.assertIn("-emit-module", imports)
        self.assertIn("App.swiftmodule", imports)
        self.assertIn("@sources", imports)
        self.assertIn("Modules", imports)
        for arg in ("-c", "-incremental", "-output-file-map", "outputs.json", "-driver-batch-size-limit", "32"):
            self.assertNotIn(arg, imports)
        BUILD.validate_compilation(command)

    def test_full_build_and_replay_plan_limit_primary_files_on_arm(self):
        for scratch in ("build/swiftpm/codeql", "build/swiftpm/codeql-full"):
            with self.subTest(scratch=scratch):
                args = BUILD.swift_build_arguments(scratch)
                self.assertEqual(args[args.index("--scratch-path") + 1], scratch)
                self.assertEqual(args[args.index("--jobs") + 1], "1")
                self.assertEqual(args[args.index("--arch") + 1], "arm64")
                flags = [args[i + 1] for i, arg in enumerate(args) if arg == "-Xswiftc"]
                if scratch != BUILD.SCRATCH:
                    self.assertEqual(flags[flags.index("-I") + 1], str(BUILD.IMPORTS))
                self.assertFalse(any("skip-non-inlinable" in flag for flag in flags))
                self.assertEqual(flags[flags.index("-driver-batch-size-limit") + 1], "32")
                BUILD.validate_compilation(["swiftc", "-c", "-j1", "-target", "arm64-apple-macosx26.0", *flags])

    def test_replay_rejects_cross_compilation_and_unbounded_frontends(self):
        command = ["swiftc", "-c", "-target", "arm64-apple-macosx26.0", "-j1", "-Onone", "-gnone",
                   "-enable-batch-mode", "-no-emit-module-separately", "-driver-batch-size-limit", "32"]
        BUILD.validate_compilation(command)
        for flag, replacement in (("arm64-apple-macosx26.0", "x86_64-apple-macosx26.0"),
                                  ("-j1", "-j2"), ("32", "512"),
                                  ("-no-emit-module-separately", "-experimental-emit-module-separately")):
            with self.subTest(flag=flag), self.assertRaises(ValueError):
                BUILD.validate_compilation([replacement if arg == flag else arg for arg in command])
        for extra in (["-wmo"], ["-whole-module-optimization"], ["-num-threads", "2"],
                      ["-driver-batch-count", "1"], ["-disable-batch-mode"],
                      ["-Xfrontend", "-experimental-skip-non-inlinable-function-bodies-without-types"]):
            with self.subTest(extra=extra), self.assertRaises(ValueError):
                BUILD.validate_compilation(command + extra)
        with self.assertRaisesRegex(ValueError, "-target"):
            BUILD.validate_compilation(command[:2] + command[4:])

    def test_prepared_full_build_never_rebuilds_imports_under_tracing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            with (patch.object(BUILD, "ROOT", root), patch.object(BUILD, "IMPORTS", root),
                  patch.object(BUILD, "prepare") as prepare,
                  patch.object(BUILD, "Commands") as checks):
                with self.assertRaisesRegex(ValueError, "Missing Swift imports"):
                    BUILD.full_build(prepared=True)
                (root / "ArcusisBrowser.swiftmodule").touch()
                BUILD.full_build(prepared=True)
                prepare.assert_not_called()
                checks.return_value.run.assert_called_once_with(
                    "full-build", [*BUILD.swift_build_arguments("build/swiftpm/codeql-full"), "--manifest-cache", "none"])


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
