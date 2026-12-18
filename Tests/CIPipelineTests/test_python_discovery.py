# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from contextlib import redirect_stderr, redirect_stdout
import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("test_python_runner", ROOT / "scripts/test-python.py")
RUNNER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RUNNER)


def run_runner(repository, *arguments):
    errors = io.StringIO()
    original_sys_path = RUNNER.sys.path[:]
    try:
        with (patch.object(RUNNER, "REPOSITORY_ROOT", repository),
              patch.object(RUNNER, "TESTS_ROOT", repository / "Tests"),
              patch.object(RUNNER.sys, "argv", ["test-python.py", *arguments]),
              redirect_stdout(io.StringIO()),
              redirect_stderr(errors)):
            result = RUNNER.main()
    finally:
        RUNNER.sys.path[:] = original_sys_path
    return result, errors.getvalue()


class PythonTestDiscoveryTests(unittest.TestCase):

    def test_symlinked_test_directory_is_rejected_before_import(self):
        with tempfile.TemporaryDirectory() as temporary, tempfile.TemporaryDirectory() as outside:
            repository = Path(temporary)
            tests = repository / "Tests"
            tests.mkdir()
            external = Path(outside)
            marker = external / "imported"
            module = external / "test_external.py"
            module.write_text(f"from pathlib import Path\nPath({str(marker)!r}).write_text('ran')\n")
            (tests / "External").symlink_to(external, target_is_directory=True)

            result, error = run_runner(repository)

            self.assertEqual(result, 1)
            self.assertIn("Python test directory must not be a symlink", error)
            self.assertFalse(marker.exists())

    def test_symlinked_test_file_is_rejected_before_import(self):
        with tempfile.TemporaryDirectory() as temporary, tempfile.TemporaryDirectory() as outside:
            repository = Path(temporary)
            suite = repository / "Tests" / "Suite"
            suite.mkdir(parents=True)
            external = Path(outside)
            marker = external / "imported"
            module = external / "test_external.py"
            module.write_text(f"from pathlib import Path\nPath({str(marker)!r}).write_text('ran')\n")
            (suite / "test_external.py").symlink_to(module)

            result, error = run_runner(repository)

            self.assertEqual(result, 1)
            self.assertIn("Python test file must not be a symlink", error)
            self.assertFalse(marker.exists())


PASSING = "import unittest\nclass Passing(unittest.TestCase):\n    def test_passes(self):\n        pass\n"
FAILING = "import unittest\nclass Failing(unittest.TestCase):\n    def test_fails(self):\n        self.fail('boom')\n"


class ParallelRunnerTests(unittest.TestCase):
    def write_suite(self, repository: Path, directory: str, **modules: str) -> None:
        suite = repository / "Tests" / directory
        suite.mkdir(parents=True)
        for name, source in modules.items():
            (suite / f"{name}.py").write_text(source)

    def run_parallel(self, repository: Path, *arguments: str) -> tuple[int, ET.Element]:
        report = repository / "python.xml"
        result, _ = run_runner(repository, "--jobs", "2", "--junit", str(report), *arguments)
        return result, ET.parse(report).getroot()

    def test_directories_run_in_separate_workers_and_reports_merge(self):
        with tempfile.TemporaryDirectory() as temporary:
            repository = Path(temporary)
            self.write_suite(repository, "AlphaTests", test_alpha=PASSING)
            self.write_suite(repository, "BetaTests", test_beta=FAILING)

            result, report = self.run_parallel(repository)

            self.assertEqual(result, 1)
            self.assertEqual((report.get("tests"), report.get("failures"), report.get("errors")), ("2", "1", "0"))
            names = sorted(case.get("name") for case in report.findall("testcase"))
            self.assertEqual(names, ["test_alpha.Passing.test_passes", "test_beta.Failing.test_fails"])

    def test_patterns_still_filter_modules_inside_each_worker(self):
        with tempfile.TemporaryDirectory() as temporary:
            repository = Path(temporary)
            self.write_suite(repository, "AlphaTests", test_alpha=PASSING, test_slow=FAILING)
            self.write_suite(repository, "BetaTests", test_beta=PASSING)

            result, report = self.run_parallel(repository, "--pattern", "test_alpha", "--pattern", "BetaTests/*")

            self.assertEqual(result, 0)
            self.assertEqual((report.get("tests"), report.get("failures")), ("2", "0"))

    def test_a_worker_without_a_report_is_recorded_as_an_error(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary) / "AlphaTests"
            report = RUNNER.directory_report(directory, Path(temporary) / "missing.xml", -9)
            merged = RUNNER.merge_reports([report])
            self.assertEqual((merged.get("tests"), merged.get("errors")), ("1", "1"))
            self.assertIn("exited -9 without a report", merged.find("testcase/error").text)

    def test_jobs_must_be_positive(self):
        with self.assertRaises(RUNNER.argparse.ArgumentTypeError):
            RUNNER.job_count("0")


if __name__ == "__main__":
    unittest.main()
