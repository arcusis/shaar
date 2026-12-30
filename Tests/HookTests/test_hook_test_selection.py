# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import importlib.util
import fnmatch
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import git_content
import hook_test_selection as selection

SPEC = importlib.util.spec_from_file_location("test_python_runner", ROOT / "scripts/test-python.py")
RUNNER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RUNNER)


def tracked_files() -> list[str]:
    output = git_content.git(ROOT, "ls-files", "-z", "--cached", "--others", "--exclude-standard")
    return [name for name in output.decode().split("\0") if name]


class SelectionTests(unittest.TestCase):
    def select(self, *paths: str) -> selection.Selection:
        return selection.select_suites(list(paths))

    def test_documentation_only_changes_select_no_tests(self):
        chosen = self.select("Notebook/Release_And_CI/Commit_Gates.md", "README.md", "website/src/styles.css", "marketing/app-preview/atlas.py")
        self.assertFalse(chosen.runs_python)
        self.assertFalse(chosen.runs_swift)
        self.assertEqual(chosen.describe(), "Python tests: none. Swift tests: none.")

    def test_a_hook_script_selects_only_the_hook_suite(self):
        chosen = self.select("scripts/hook_support.py", "scripts/leak_check.py", ".githooks/run.sh", "scripts/leak-allowlist.json")
        self.assertEqual((chosen.python_full, chosen.python_suites), (False, ("HookTests",)))
        self.assertEqual(chosen.python_patterns, ["HookTests/*"])
        self.assertFalse(chosen.runs_swift)

    def test_editing_a_python_suite_selects_that_suite(self):
        chosen = self.select("Tests/BundleScriptTests/test_bundle_app.py", "Tests/NotebookTests/helper.py")
        self.assertEqual(chosen.python_suites, ("BundleScriptTests", "NotebookTests"))
        self.assertFalse(chosen.python_full)

    def test_slow_bundle_suite_is_not_selected_by_unrelated_scripts(self):
        for path in ("scripts/release_feed.py", "scripts/check-localization.py", "Sources/ArcusisBrowser/BrowserStore.swift"):
            with self.subTest(path=path):
                suites = self.select(path).python_suites
                self.assertEqual("BundleScriptTests" in suites, path == "scripts/release_feed.py")

    def test_renderer_contracts_select_only_the_python_suites_that_read_them(self):
        chosen = self.select("Tests/InspectorContractTests/install-browser.cjs", "Tests/InspectorContractTests/package.json")
        self.assertEqual((chosen.python_full, chosen.python_suites), (False, ("CIPipelineTests", "EngineFixtureTests")))
        self.assertFalse(chosen.runs_swift)

    def test_shared_python_code_falls_back_to_the_full_suite(self):
        for path in ("scripts/ci_support.py", "scripts/ci-checks.py", "scripts/git_content.py", "scripts/test-python.py",
                     ".python-version", "Package.swift", "Package.resolved", "Plugins/CompileLocalizations/plugin.swift"):
            with self.subTest(path=path):
                self.assertTrue(self.select(path).python_full)

    def test_unmapped_paths_fall_back_to_the_full_suites(self):
        for path in ("scripts/brand-new-tool.py", "Tests/NewKindOfTests/case.swift", "Sources/NewTarget/File.swift", "top-level.toml"):
            with self.subTest(path=path):
                chosen = self.select(path)
                self.assertTrue(chosen.python_full)
        self.assertTrue(self.select("Sources/NewTarget/File.swift").swift_full)
        self.assertFalse(self.select("scripts/brand-new-tool.py").swift_full)

    def test_swift_sources_select_the_targets_that_link_them(self):
        cases = {
            "Sources/BrowserCore/Tabs.swift": ("BrowserAppTests", "BrowserCoreTests", "ShaarVerificationTests"),
            "Sources/ArcusisBrowser/BrowserStore.swift": ("BrowserAppTests", "ShaarVerificationTests"),
            "Sources/InspectorScripts/InspectorAuditScript.swift": ("BrowserAppTests",),
            "Sources/ShaarEngineABI/Downloads.swift": ("BrowserAppTests", "ShaarEngineABITests", "ShaarVerificationTests"),
            "Sources/ShaarVerification/EngineProbe.swift": ("ShaarVerificationTests",),
            "Sources/ShaarAgentProtocol/JSONValue.swift": ("ShaarAgentProtocolTests", "ShaarCLITests"),
            "Sources/ShaarCLI/ToolArguments.swift": ("ShaarCLITests",),
            "Tests/ShaarCLITests/ToolArgumentsTests.swift": ("ShaarCLITests",),
            "Tests/BrowserCoreTests/TabTests.swift": ("BrowserCoreTests",),
            "Tests/BrowserAppTests/StoreTests.swift": ("BrowserAppTests",),
            "Tests/TestSupport/Support.swift": ("BrowserAppTests", "BrowserCoreTests", "ShaarVerificationTests"),
            "Sources/Shaar/main.swift": (),
        }
        for path, suites in cases.items():
            with self.subTest(path=path):
                chosen = self.select(path)
                self.assertEqual((chosen.swift_full, chosen.swift_suites), (False, suites))

    def test_inspector_scripts_select_only_app_swift_tests_and_no_python_suites(self):
        chosen = self.select("Sources/InspectorScripts/InspectorAuditScript.swift")
        self.assertEqual((chosen.swift_full, chosen.swift_suites), (False, ("BrowserAppTests",)))
        self.assertEqual((chosen.python_full, chosen.python_suites), (False, ()))
        self.assertFalse(chosen.runs_python)

    def test_shared_swift_inputs_select_every_swift_suite(self):
        for path in ("Package.swift", "Package.resolved", "Sources/CSQLite/module.modulemap"):
            with self.subTest(path=path):
                chosen = self.select(path)
                self.assertTrue(chosen.swift_full)
                self.assertEqual(chosen.swift_arguments, [])
                self.assertTrue(chosen.runs_swift)

    def test_swift_arguments_filter_by_target_name(self):
        chosen = self.select("Sources/ArcusisBrowser/A.swift", "Tests/BrowserCoreTests/B.swift")
        self.assertEqual(chosen.swift_arguments, ["--filter", r"^BrowserAppTests\.", "--filter", r"^BrowserCoreTests\.",
                                                  "--filter", r"^ShaarVerificationTests\."])

    def test_mixed_changes_take_the_union_and_full_wins(self):
        union = self.select("scripts/hook_support.py", "scripts/check-notebook-links.py", "Notebook/x.md")
        self.assertEqual(union.python_suites, ("HookTests", "NotebookTests"))
        self.assertTrue(self.select("scripts/hook_support.py", "scripts/ci_support.py").python_full)

    def test_deleted_and_empty_changes(self):
        self.assertEqual(self.select(), selection.Selection())
        self.assertEqual(self.select("scripts/release_feed.py").python_suites[0], "BundleScriptTests")


class MapIntegrityTests(unittest.TestCase):
    def test_python_suite_list_matches_the_directories_that_hold_python_tests(self):
        on_disk = sorted(path.parent.name for path in (ROOT / "Tests").glob("*/test_*.py"))
        self.assertEqual(sorted(set(on_disk)), sorted(selection.PYTHON_SUITES))

    def test_rules_only_name_known_suites(self):
        for rule in selection.RULES + (selection.FALLBACK,):
            for suites, known in ((rule.python, selection.PYTHON_SUITES), (rule.swift, selection.SWIFT_SUITES)):
                if suites != selection.FULL:
                    self.assertTrue(set(suites) <= set(known), (rule.paths, suites))

    def test_swift_suites_are_the_package_test_targets(self):
        manifest = (ROOT / "Package.swift").read_text()
        declared = {name for name in selection.SWIFT_SUITES if f'name: "{name}"' in manifest}
        self.assertEqual(declared, set(selection.SWIFT_SUITES))
        self.assertEqual(manifest.count(".testTarget("), len(selection.SWIFT_SUITES))

    def test_every_rule_matches_a_file_in_the_repository(self):
        files = tracked_files()
        for rule in selection.RULES:
            for pattern in rule.paths:
                with self.subTest(pattern=pattern):
                    self.assertTrue(any(fnmatch.fnmatchcase(name, pattern) for name in files),
                                    f"{pattern} matches no file; remove the stale rule entry")

    def test_every_selected_python_suite_pattern_runs_tests(self):
        for suite in selection.PYTHON_SUITES:
            with self.subTest(suite=suite):
                pattern = selection.Selection(python_suites=(suite,)).python_patterns[0]
                files = sorted((ROOT / "Tests" / suite).glob("test_*.py"))
                self.assertTrue(files)
                self.assertTrue(all(RUNNER.matches_any_pattern(path, [pattern]) for path in files))

    def test_every_tracked_python_test_file_selects_its_own_suite(self):
        for name in tracked_files():
            parts = name.split("/")
            if len(parts) == 3 and parts[0] == "Tests" and parts[2].startswith("test_") and name.endswith(".py"):
                self.assertEqual(selection.select_suites([name]).python_suites, (parts[1],), name)

    def test_every_tracked_path_is_classified_without_error(self):
        for name in tracked_files():
            self.assertIsInstance(selection.rule_for(name), selection.Rule)


class PatternRunnerTests(unittest.TestCase):
    def test_repeated_patterns_select_the_union_and_none_selects_all(self):
        hook = ROOT / "Tests/HookTests/test_hooks.py"
        notebook = ROOT / "Tests/NotebookTests/test_notebook_links.py"
        other = ROOT / "Tests/LicenseHeaderTests"
        self.assertTrue(RUNNER.matches_any_pattern(hook, None))
        self.assertTrue(RUNNER.matches_any_pattern(hook, []))
        self.assertTrue(RUNNER.matches_any_pattern(hook, ["HookTests/*", "NotebookTests/*"]))
        self.assertTrue(RUNNER.matches_any_pattern(notebook, ["HookTests/*", "NotebookTests/*"]))
        self.assertFalse(RUNNER.matches_any_pattern(hook, ["NotebookTests/*", "test_other"]))
        self.assertTrue(other.is_dir())


if __name__ == "__main__":
    unittest.main()
