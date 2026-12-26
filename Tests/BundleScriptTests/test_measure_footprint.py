# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import contextlib
import importlib.util
import io
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch


REPO = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "measure_footprint", REPO / "scripts" / "measure-footprint.py")
measure_footprint = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(measure_footprint)


def thread(total, frames, trailer=""):
    lines = [
        f"    {total} Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)",
        *frames,
    ]
    if trailer:
        lines.append(trailer)
    lines.append(f"    {total} Thread_2")
    lines.append("    + 4000 __workq_kernreturn  (in libsystem_kernel.dylib) + 8")
    return "\n".join(lines)


class MeasureFootprintSampleTests(unittest.TestCase):
    def test_tab_counts_include_thousand_and_ten_thousand_and_spaces_are_bounded(self):
        self.assertEqual(
            measure_footprint.parse_tab_counts("1,100,1000,10000"),
            [1, 100, 1000, 10000],
        )
        self.assertEqual(measure_footprint.positive_spaces("100"), 100)
        for value in ("0", "3", "many"):
            with self.subTest(value=value), self.assertRaises(
                measure_footprint.argparse.ArgumentTypeError
            ):
                measure_footprint.positive_spaces(value)

    def test_large_footprints_reject_live_modes_before_launch(self):
        for mode in ("--eager", "--sleeping", "--compare-sleeping"):
            with self.subTest(mode=mode), patch.object(
                measure_footprint.sys, "argv", ["measure", "--tab-counts", "100,1000,10000", mode]
            ), contextlib.redirect_stderr(io.StringIO()) as error, self.assertRaises(SystemExit):
                measure_footprint.main()
            self.assertIn("at most 100 live tabs", error.getvalue())

    def test_measurement_rejects_impossible_space_layouts_before_launch(self):
        for args in (["--tab-counts", "10"], ["--tab-counts", "10000", "--inspector"]):
            with self.subTest(args=args), patch.object(
                measure_footprint.sys, "argv", ["measure", "--spaces", "100", *args]
            ), contextlib.redirect_stderr(io.StringIO()) as error, self.assertRaises(SystemExit):
                measure_footprint.main()
            self.assertIn("each tab count must be divisible by --spaces", error.getvalue())

    def test_measurement_checks_the_requested_number_of_spaces_in_readiness(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            executable = root / "App/Contents/MacOS/ShaarVerification"
            ready = dict(tabs=10000, spaces=10, mode="lazy", liveTabs=1,
                         placeholders=9999, sleepingTabs=0)
            (root / "initial.json").write_text(json.dumps(ready))
            with patch.object(
                measure_footprint, "probe_directory", return_value=contextlib.nullcontext(root)
            ), patch.object(measure_footprint.subprocess, "Popen") as launch:
                launch.return_value.poll.side_effect = [None, 0]
                with self.assertRaisesRegex(RuntimeError, "unexpected readiness report"):
                    measure_footprint.measure_case(executable, 1234, 10000, 1, False, False, spaces=100)
                command = launch.call_args.args[0]
                self.assertEqual(command[command.index("--probe-measure-spaces") + 1], "100")

    def test_tab_counts_reject_duplicates_that_would_overwrite_comparison_results(self):
        for value in ("1,1", "50, 50"):
            with self.subTest(value=value), self.assertRaisesRegex(
                SystemExit, "tab count is duplicated"
            ):
                measure_footprint.parse_tab_counts(value)

    def test_report_writer_rejects_symlink_without_overwriting_target(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            target = root / "outside.json"
            target.write_text("preserve this", encoding="utf-8")
            output = root / "report.json"
            output.symlink_to(target)

            with self.assertRaisesRegex(ValueError, "performance report path must not be a symlink"):
                measure_footprint.write_report(output, {"schema": 3})

            self.assertEqual(target.read_text(encoding="utf-8"), "preserve this")

    def test_report_writer_rejects_symlinked_parent_without_writing_outside(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            outside = root / "outside"
            outside.mkdir()
            target = outside / "report.json"
            target.write_text("preserve this", encoding="utf-8")
            linked_directory = root / "linked-output"
            linked_directory.symlink_to(outside, target_is_directory=True)

            with self.assertRaisesRegex(ValueError, "performance report directory must not be a symlink"):
                measure_footprint.write_report(linked_directory / "report.json", {"schema": 3})

            self.assertEqual(target.read_text(encoding="utf-8"), "preserve this")

    def test_sample_copy_rejects_symlinked_file_without_overwriting_target(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            target = root / "outside.txt"
            target.write_text("preserve this", encoding="utf-8")
            output = root / "sample.txt"
            output.symlink_to(target)

            def create_sample(arguments, **_kwargs):
                Path(arguments[-1]).write_text(thread(1, ["    + 1 work  (in Shaar)"]))
                return subprocess.CompletedProcess(arguments, 0, stderr="")

            with patch.object(measure_footprint.subprocess, "run", side_effect=create_sample):
                result = measure_footprint.main_thread_sample(123, output)

            self.assertEqual(result["mainThreadSample"], "unavailable")
            self.assertIn("main-thread sample path must be a regular file", result["mainThreadSampleError"])
            self.assertEqual(target.read_text(encoding="utf-8"), "preserve this")

    def test_sample_copy_rejects_symlinked_directory_without_writing_outside(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            outside = root / "outside"
            outside.mkdir()
            link = root / "samples"
            link.symlink_to(outside, target_is_directory=True)

            def create_sample(arguments, **_kwargs):
                Path(arguments[-1]).write_text(thread(1, ["    + 1 work  (in Shaar)"]))
                return subprocess.CompletedProcess(arguments, 0, stderr="")

            with patch.object(measure_footprint.subprocess, "run", side_effect=create_sample):
                result = measure_footprint.main_thread_sample(123, link / "sample.txt")

            self.assertEqual(result["mainThreadSample"], "unavailable")
            self.assertIn("main-thread sample directory must not be a symlink", result["mainThreadSampleError"])
            self.assertEqual(list(outside.iterdir()), [])

    def test_sleeping_comparison_reports_rss_saved_per_tab_count(self):
        comparisons = measure_footprint.compare_sleeping_rss([
            {"tabs": 50, "mode": "eager", "processTreeRSSMiBMean": 900.0},
            {"tabs": 50, "mode": "sleeping", "processTreeRSSMiBMean": 540.0},
            {"tabs": 100, "mode": "eager", "processTreeRSSMiBMean": 1600.0},
            {"tabs": 100, "mode": "sleeping", "processTreeRSSMiBMean": 800.0},
        ])
        self.assertEqual(comparisons, [
            {
                "tabs": 50,
                "awakeProcessTreeRSSMiBMean": 900.0,
                "sleepingProcessTreeRSSMiBMean": 540.0,
                "processTreeRSSMiBSaved": 360.0,
                "processTreeRSSReductionPercent": 40.0,
            },
            {
                "tabs": 100,
                "awakeProcessTreeRSSMiBMean": 1600.0,
                "sleepingProcessTreeRSSMiBMean": 800.0,
                "processTreeRSSMiBSaved": 800.0,
                "processTreeRSSReductionPercent": 50.0,
            },
        ])

    def test_sleeping_comparison_omits_counts_without_both_modes(self):
        comparisons = measure_footprint.compare_sleeping_rss([
            {"tabs": 50, "mode": "eager", "processTreeRSSMiBMean": 900.0},
            {"tabs": 100, "mode": "sleeping", "processTreeRSSMiBMean": 800.0},
        ])
        self.assertEqual(comparisons, [])

    def test_sample_duration_must_be_positive_integer(self):
        self.assertEqual(measure_footprint.positive_seconds("15"), 15)
        for value in ("0", "-1", "1.5", "invalid"):
            with self.subTest(value=value), self.assertRaises(
                measure_footprint.argparse.ArgumentTypeError
            ):
                measure_footprint.positive_seconds(value)

    def test_busy_parent_outranks_a_smaller_child(self):
        parsed = measure_footprint.parse_main_thread_sample(thread(100, [
            "    + 100 doWork  (in Shaar)",
            "    +   60 mach_msg2_trap  (in libsystem_kernel.dylib)",
            "    +   25 realWork  (in Shaar)",
            "    +   15 otherWork  (in Shaar)",
        ]))
        self.assertEqual(parsed["mainThreadWaitSamples"], 60)
        self.assertEqual(parsed["mainThreadBusyPercent"], 40.0)
        self.assertFalse(parsed["mainThreadHang"])
        self.assertTrue(parsed["mainThreadTopFrame"].startswith("doWork"))

    def test_equal_busy_counts_prefer_the_deeper_frame(self):
        parsed = measure_footprint.parse_main_thread_sample(thread(100, [
            "    + 100 -[NSRunLoop run]  (in Foundation)",
            "    +   70 mach_msg2_trap  (in libsystem_kernel.dylib)",
            "    +   30 realWork  (in Shaar)",
        ]))
        self.assertEqual(parsed["mainThreadWaitSamples"], 70)
        self.assertTrue(parsed["mainThreadTopFrame"].startswith("realWork"))

    def test_start_symbol_match_keeps_startup_frames(self):
        parsed = measure_footprint.parse_main_thread_sample(thread(10, [
            "    + 10 start  (in dyld) + 6992",
            "    +   10 startupTask  (in Shaar)",
            "    +     6 mach_msg2_trap  (in libsystem_kernel.dylib)",
            "    +     4 startupTaskWork  (in Shaar)",
        ]))
        self.assertEqual(parsed["mainThreadWaitSamples"], 6)
        self.assertTrue(parsed["mainThreadTopFrame"].startswith("startupTaskWork"))
        self.assertNotIn("dyld", parsed["mainThreadTopFrame"])

    def test_newer_kernel_waits_count_and_a_busy_leaf_remains(self):
        traps = [
            "mach_msg_overwrite_trap",
            "semaphore_wait_signal_trap",
            "semaphore_timedwait_signal_trap",
            "__semwait_signal",
            "__semwait_signal_nocancel",
            "__psynch_rw_wrlock",
            "__psynch_rw_rdlock",
        ]
        frames = ["    + 8 doWork  (in Shaar)"]
        for trap in traps:
            frames.append(f"    +   1 {trap}  (in libsystem_kernel.dylib)")
        frames.append("    +   1 realWork  (in Shaar)")
        parsed = measure_footprint.parse_main_thread_sample(thread(8, frames))
        self.assertEqual(parsed["mainThreadSamples"], 8)
        self.assertEqual(parsed["mainThreadWaitSamples"], 7)
        self.assertEqual(parsed["mainThreadBusyPercent"], 12.5)
        self.assertFalse(parsed["mainThreadHang"])
        self.assertTrue(parsed["mainThreadTopFrame"].startswith("realWork"))

    def test_process_wide_sort_section_stays_out_of_the_main_thread(self):
        parsed = measure_footprint.parse_main_thread_sample(thread(
            10,
            ["    + 10 realWork  (in Shaar)"],
            trailer="\n".join([
                "Sort by top of stack",
                "    6548 kevent64  (in libsystem_kernel.dylib)",
                "    52371 mach_msg2_trap  (in libsystem_kernel.dylib)",
            ]),
        ))
        self.assertEqual(parsed["mainThreadSamples"], 10)
        self.assertEqual(parsed["mainThreadWaitSamples"], 0)
        self.assertTrue(parsed["mainThreadHang"])
        self.assertTrue(parsed["mainThreadTopFrame"].startswith("realWork"))

    def test_fully_idle_main_thread_has_no_top_frame(self):
        parsed = measure_footprint.parse_main_thread_sample(thread(4, [
            "    + 4 start  (in dyld)",
            "    +   4 mach_msg2_trap  (in libsystem_kernel.dylib)",
        ]))
        self.assertEqual(parsed["mainThreadWaitSamples"], 4)
        self.assertEqual(parsed["mainThreadBusyPercent"], 0.0)
        self.assertEqual(parsed["mainThreadTopFrame"], "")
        self.assertFalse(parsed["mainThreadHang"])


if __name__ == "__main__":
    unittest.main()
