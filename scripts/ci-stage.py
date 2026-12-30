#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Run staged CI commands with durable command-level JUnit and log evidence."""

import argparse
import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tarfile
import time
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import NamedTuple

from ci_crash_reports import CrashReportCollector
from ci_retry import record_retry
from ci_scale import SIDEBAR_TABS, report_benchmarks
from ci_support import (
    ISOLATED_FOCUS_TEST, PARALLEL_SWIFT_TESTS, SERIAL_RUN, SERIAL_TIMING_FILTER, SERIAL_TIMING_TESTS,
    STALLED_STATUS, TEXT_READING_FILTER, TEXT_READING_TESTS, Commands, ROOT, output_file, started_processes,
)
from ci_engine import (
    BUNDLE_NAME, archive_bundle, engine_shards, private_shards, restore_bundle, shard_modes, shard_runners,
    validate_bundle_archive,
)
from engine_probe_runners import RUNNERS_BY_NAME, parse_runner_names
from sidebar_dnd_fixture import registered_sidebar_type


VISUAL_FILTERS = (
    "SidebarChromeLayoutTests", "SpaceEditorVisualTests", "ExtensionManagerVisualTests",
    "SpaceIconPickerVisualTests", "SidebarFoldersVisualTests", "CommandPanelVisualTests",
    "SettingsVisualTests", "SidebarScrollFadeVisualTests",
)
VISUAL_SHARDS = {
    "1": ("SidebarChromeLayoutTests", "SpaceEditorVisualTests", "SettingsVisualTests"),
    "2": ("ExtensionManagerVisualTests", "SpaceIconPickerVisualTests", "SidebarFoldersVisualTests",
          "CommandPanelVisualTests", "SidebarScrollFadeVisualTests"),
}
ENGINE_MODES = ("baseline", "dev-mode", "private-multitab", "private-window", "quit-exit", "session-recovery")
MINIMUM_REPETITIONS = {"private-window": 3, "quit-exit": 3}
SWIFT_TEST_CRASH_PROCESSES = ("swiftpm-testing-helper", "ArcusisBrowserPackageTests")
SWIFT_TEST_CRASH_SETTLE_SECONDS = 5
# A healthy hosted run goes at most about a minute without printing. A run silent for five minutes
# is deadlocked: sample its threads and fail now instead of at the 30-minute job timeout.
SWIFT_TEST_STALL_SECONDS = 300
# Into a pipe a program prints in blocks of 64 KiB. Under a sanitizer one block of test results took
# up to five minutes, which looked like a stall. With this, Foundation prints every line at once.
PRINT_AT_ONCE = {"NSUnbufferedIO": "YES"}
# The build system of Xcode 27.3 now and then stands still while it plans the modules, without
# using the processor. A healthy build of the tests was never silent for more than 90 seconds.
SWIFT_BUILD_STALL_SECONDS = 300
SWIFT_BUILD_PROCESSES = ("swift-build",)
# Swift Build keeps the index of a debug build in here.
SWIFT_BUILD_OUTPUT = ".build/out"
# One debug build of the tests serves every job that only runs a few of them.
DEBUG_TESTS_ARCHIVE = "debug-tests.tar.zst"
SWIFT_JOBS = str(min(os.cpu_count() or 1, 6))
DEBUG_TESTS_OPTIONS = ["--jobs", SWIFT_JOBS, "--force-resolved-versions"]
# Only the compiler reads these. Without them the archive is much smaller.
COMPILER_ONLY = ("*/debug/*.build", "*/debug/ModuleCache", "*/debug/index", "*/debug/Modules")
SPLIT_TEST_TARGETS = (
    "BrowserAppTests", "ShaarVerificationTests", "BrowserCoreTests", "ShaarEngineABITests",
    "ShaarAgentProtocolTests", "ShaarCLITests",
)


def require_hosted_mac() -> None:
    if os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_OS") != "macOS":
        raise RuntimeError("Native fixtures and visual captures require a hosted macOS CI job")


def prepare_coverage(cwd: Path, scratch: str) -> Path:
    filename = subprocess.check_output(
        ["swift", "test", "--scratch-path", scratch, "--show-codecov-path"], cwd=cwd, text=True).strip()
    path = Path(filename)
    if path.parent.name != "codecov" or not path.resolve().is_relative_to((cwd / scratch).resolve()):
        raise ValueError("Swift coverage path escaped its scratch directory")
    if path.parent.exists():
        shutil.rmtree(path.parent)
    return path


def run_swift_tests(checks: Commands, name: str, arguments: list[str], *, cwd: Path = ROOT, env=None) -> int:
    for report in (*checks.directory.glob("swift*.xml"), checks.directory / "xctest.xml"):
        report.unlink(missing_ok=True)
    started = time.time()
    env = {**(os.environ if env is None else env), **PRINT_AT_ONCE}

    def run(attempt: str) -> int:
        return checks.run(attempt, arguments, cwd=cwd, env=env, stall_seconds=SWIFT_TEST_STALL_SECONDS,
                          on_stall=lambda process: sample_stalled_tests(checks.directory, process))

    with registered_sidebar_type():
        status = run(name)
        attempt = name
        # Only a silent runner startup can be retried. Any test output, including a
        # partial run, could carry a failure. Exit code 124 by itself is insufficient.
        watchdog = f"No output for {SWIFT_TEST_STALL_SECONDS:g} seconds; stopping {name}.\n"
        if (status == STALLED_STATUS and (checks.directory / f"{name}.log").read_text() == watchdog
                and not any(checks.directory.glob("swift*.xml"))):
            checks.results.pop()
            attempt = f"{name}-again"
            status = run(attempt)
    log = checks.directory / f"{attempt}.log"
    if status and "unexpected signal code" in log.read_text():
        save_swift_test_crash_reports(checks.directory, attempt, started)
    reports = checks.run("test-reports", [sys.executable, str(ROOT / "scripts/ci-swift-reports.py"),
                        "--log", str(log), "--directory", str(checks.directory)])
    if attempt != name:
        record_retry(checks.directory, name, "Swift runner startup timeout", not (status or reports))
    return int(bool(status or reports))


def build_swift_tests(checks: Commands, name: str, options: list[str], *, cwd: Path = ROOT) -> int:
    """Build every test target. A build that stands still is stopped and started once more, with a
    warning. A build that fails is not repeated."""
    command = ["swift", "build", "--build-tests", *options]

    def build(attempt: str) -> int:
        return checks.run(attempt, command, cwd=cwd, stall_seconds=SWIFT_BUILD_STALL_SECONDS,
                          on_stall=lambda process: sample_stalled(
                              checks.directory, process, SWIFT_BUILD_PROCESSES, "swift-build-stall"))

    status = build(name)
    if status != STALLED_STATUS:
        return status
    # The second build decides. The log and the sample of the first one stay in the evidence.
    checks.results.pop()
    print(f"::warning title=The Swift build stood still::{name} was stopped and started once more.", flush=True)
    status = build(f"{name}-again")
    record_retry(checks.directory, name, "Swift build stalled", status == 0)
    return status


def sample_stalled_tests(directory: Path, process: subprocess.Popen) -> None:
    sample_stalled(directory, process, SWIFT_TEST_CRASH_PROCESSES, "swift-test-stall")


def sample_stalled(directory: Path, process: subprocess.Popen, names: tuple[str, ...], label: str) -> None:
    for pid in map(str, (process.pid, *started_processes(process.pid))):
        command = subprocess.run(["ps", "-o", "comm=", "-p", pid], capture_output=True, text=True).stdout
        if Path(command.strip()).name not in names:
            continue
        sample = output_file(directory / f"{label}-{pid}.txt")
        try:
            subprocess.run(["sample", pid, "3", "-file", str(sample)], check=False, timeout=120)
        except subprocess.TimeoutExpired:
            print(f"Thread sample of stalled process {pid} timed out", flush=True)
            continue
        print(f"Thread sample of stalled process {pid}: {sample.name}", flush=True)


def save_swift_test_crash_reports(directory: Path, name: str, started: float) -> None:
    """Several Swift test passes share one evidence directory, so each names its own reports."""
    collector = CrashReportCollector(directory, prefixes=SWIFT_TEST_CRASH_PROCESSES, since=started,
                                     label=f"{name}-crash-report")
    collector.settle([], SWIFT_TEST_CRASH_SETTLE_SECONDS)
    print(f"Swift Testing crash reports captured: {len(collector.entries)}", flush=True)


# The scale benchmarks run separately with optimization enabled.
BENCHMARK_FILTER = "Benchmark"
# Plain profile counters are a non-atomic load, add and store, so parallel tests lose increments.
# llvm-cov derives some region counts by subtraction, so one lost increment can mark a line that
# never ran as covered (#3851). Atomic updates keep every count exact.
ATOMIC_COVERAGE_COUNTERS = ["-Xswiftc", "-Xllvm", "-Xswiftc", "-instrprof-atomic-counter-update-all",
                            "-Xcc", "-fprofile-update=atomic"]


class SwiftPass(NamedTuple):
    name: str
    report_prefix: str
    selection: list[str]
    expected_cases: tuple[str, ...] | None = None
    environment: tuple[tuple[str, str], ...] = ()


def swift_test_passes(serial_timing_tests: tuple[str, ...] = SERIAL_TIMING_TESTS) -> tuple[SwiftPass, ...]:
    serial_filter = "|".join(serial_timing_tests)
    main_skip = ["--skip", ISOLATED_FOCUS_TEST, "--skip", BENCHMARK_FILTER, "--skip", TEXT_READING_FILTER]
    if serial_filter:
        main_skip[2:2] = ["--skip", serial_filter]
    passes = [
        SwiftPass("tests", "suite-", main_skip, environment=tuple(PARALLEL_SWIFT_TESTS.items())),
        SwiftPass("isolated-focus", "isolated-focus-", [SERIAL_RUN, "--filter", ISOLATED_FOCUS_TEST],
                  (ISOLATED_FOCUS_TEST.split(".")[-1],)),
    ]
    if serial_timing_tests:
        # Wall-clock ratio assertions are opt-in; only the pass that runs them alone asks for them.
        passes.append(
            SwiftPass("serial-timing", "serial-timing-", [SERIAL_RUN, "--filter", serial_filter],
                      serial_timing_tests, (("SPEEDUP_BENCHMARK", "1"),)))
    return tuple(passes)


TEST_PASSES = swift_test_passes()

# Partition discovered cases across three Macs by measured test duration using
# disjoint regex slices and their exact complement so new suites (including free
# functions and new modules) can never fall between shards.
UNIT_SHARDS = ("1", "2", "3")
UNIT_FILTER_1 = r"^BrowserAppTests[./][A-H]"
UNIT_FILTER_2 = r"^BrowserAppTests[./][I-R]"
UNIT_FILTER_1_OR_2 = r"^BrowserAppTests[./][A-R]"


def unit_passes(shard: str) -> tuple[SwiftPass, ...]:
    main, focus, timing = TEST_PASSES
    if shard == "1":
        return main._replace(selection=[*main.selection, "--filter", UNIT_FILTER_1]), focus
    if shard == "2":
        return main._replace(selection=[*main.selection, "--filter", UNIT_FILTER_2]), timing
    if shard == "3":
        return (main._replace(selection=[*main.selection, "--skip", UNIT_FILTER_1_OR_2]),)
    raise ValueError(f"Unknown unit shard: {shard}")


def manifest_test_targets(root: Path) -> tuple[str, ...]:
    """Read `.testTarget(name: ...)` declarations from `Package.swift` for coverage export."""
    manifest = (root / "Package.swift").read_text(encoding="utf-8")
    return tuple(re.findall(r'\.testTarget\(\s*name:\s*"([^"]+)"', manifest))


def present_serial_timing_tests(root: Path) -> tuple[str, ...]:
    """Return serial timing tests defined in `root/Tests` (an older base may not have newer ones)."""
    sources = "\n".join(path.read_text(encoding="utf-8") for path in (root / "Tests").rglob("*.swift"))
    return tuple(name for name in SERIAL_TIMING_TESTS if re.search(rf"\bfunc {re.escape(name)}\(", sources))


def test_commands(
    checks: Commands,
    *,
    cwd: Path = ROOT,
    scratch: str = ".build",
    split_targets: tuple[str, ...] = SPLIT_TEST_TARGETS,
    serial_timing_tests: tuple[str, ...] = SERIAL_TIMING_TESTS,
    shard: str = "all",
) -> int:
    flags = ["--scratch-path", scratch, "--jobs", SWIFT_JOBS, "--force-resolved-versions", "--enable-code-coverage",
             *ATOMIC_COVERAGE_COUNTERS]
    xunit = ["--xunit-output", str(checks.directory / "swift.xml")]
    if build_swift_tests(checks, "build", flags, cwd=cwd):
        return 1
    coverage_path = prepare_coverage(cwd, scratch)
    earlier_profiles = []
    passes = swift_test_passes(serial_timing_tests) if shard == "all" else unit_passes(shard)
    for test_pass in passes:
        command = ["swift", "test", "--skip-build", *flags, *test_pass.selection, *xunit]
        env = {**os.environ, **dict(test_pass.environment)} if test_pass.environment else None
        status = run_swift_tests(checks, test_pass.name, command, cwd=cwd, env=env)
        if status:
            return status
        if test_pass.expected_cases:
            require_exact_test_cases(checks.directory, test_pass.expected_cases)
        preserve_test_reports(checks.directory, test_pass.report_prefix)
        if shard != "all" or test_pass is not passes[-1]:
            earlier_profiles.append(checks.directory / f"{test_pass.name}.profdata")
            shutil.copyfile(coverage_path.parent / "default.profdata", earlier_profiles[-1])
    if shard == "all":
        merge_test_coverage(coverage_path, *earlier_profiles, split_targets=split_targets)
        shutil.copyfile(coverage_path, checks.directory / "coverage.json")
    else:
        stage_unit_profiles(checks.directory, shard, coverage_executables(coverage_path.parent.parent))
    return checks.run("resolved-pins", ["git", "diff", "--exit-code", "--", "Package.resolved"])


def preserve_test_reports(directory: Path, prefix: str) -> None:
    for report in (*directory.glob("swift*-swift-testing.xml"), directory / "xctest.xml"):
        report.rename(directory / f"{prefix}{report.name}")


def require_exact_test_cases(directory: Path, names: tuple[str, ...]) -> None:
    reports = (directory / "swift-swift-testing.xml", directory / "xctest.xml")
    cases = sorted(case.get("name").removesuffix("()") for report in reports if report.is_file()
                   for case in ET.parse(report).iter("testcase") if case.find("skipped") is None)
    if cases != sorted(names):
        raise RuntimeError(f"Swift tests did not run exactly once each: {', '.join(names)}")


def coverage_executables(
    products: Path, *, split_targets: tuple[str, ...] = SPLIT_TEST_TARGETS
) -> list[Path]:
    # Swift Build produces one bundle per target, classic SwiftPM one per package.
    # Never silently export a subset of the targets or combine both layouts.
    split = any((products / f"{name}.xctest").exists() for name in split_targets)
    targets = split_targets if split else ("ArcusisBrowserPackageTests",)
    executables = [products / f"{name}.xctest" / "Contents/MacOS" / name for name in targets]
    for executable in executables:
        if not executable.is_file():
            raise RuntimeError(f"Missing test executable for coverage: {executable}")
    return executables


def merge_test_coverage(
    coverage_path: Path,
    *earlier_profiles: Path,
    split_targets: tuple[str, ...] = SPLIT_TEST_TARGETS,
) -> None:
    products = coverage_executables(coverage_path.parent.parent, split_targets=split_targets)
    export_coverage(coverage_path, [*earlier_profiles, coverage_path.parent / "default.profdata"], products)


def export_coverage(coverage_path: Path, profiles: list[Path], products: list[Path]) -> None:
    merged_profile = coverage_path.parent / "combined.profdata"
    executable, *additional = products
    objects = [argument for path in additional for argument in ("-object", str(path))]
    subprocess.run(["xcrun", "llvm-profdata", "merge", "-sparse",
                    *map(str, profiles), "-o", str(merged_profile)], check=True)
    with coverage_path.open("w") as output:
        subprocess.run(["xcrun", "llvm-cov", "export", "-summary-only", "-instr-profile", str(merged_profile),
                        str(executable), *objects], stdout=output, check=True)


def unit_metadata(shard: str, products: list[str]) -> dict:
    return dict(revision=os.environ["GITHUB_SHA"], toolchain=os.environ["CI_TOOLCHAIN_ID"],
                source=str(ROOT), shard=shard, products=products,
                passes=[item.name for item in unit_passes(shard)])


def stage_unit_profiles(directory: Path, shard: str, products: list[Path]) -> None:
    transfer = directory / "profiles"
    transfer.mkdir()
    for item in unit_passes(shard):
        profile = directory / f"{item.name}.profdata"
        shutil.copyfile(profile, transfer / profile.name)
    if shard == "1":
        # Extract LLVM's coverage sections only. The merge runner never executes
        # downloaded binaries and needs no compiler objects or SwiftPM checkout.
        for product in products:
            subprocess.run(["xcrun", "llvm-cov", "convert-for-testing", str(product),
                            "-o", str(transfer / f"{product.name}.covmap")], check=True)
    metadata = unit_metadata(shard, [product.name for product in products])
    (transfer / "metadata.json").write_text(json.dumps(metadata))


def merge_unit_profiles(directory: Path) -> None:
    shards = directory / "shards"
    first = load_coverage_metadata(shards / "1/metadata.json", "shard 1")
    products = first.get("products")
    if products not in (list(SPLIT_TEST_TARGETS), ["ArcusisBrowserPackageTests"]):
        raise ValueError("Incomplete set of coverage products")
    profiles = []
    for shard in UNIT_SHARDS:
        metadata = load_coverage_metadata(shards / shard / "metadata.json", f"shard {shard}")
        if metadata != unit_metadata(shard, products):
            raise ValueError(f"Coverage metadata mismatch for shard {shard}")
        profiles.extend(shards / shard / f"{item.name}.profdata" for item in unit_passes(shard))
    maps = [shards / "1" / f"{name}.covmap" for name in products]
    for path in profiles + maps:
        if path.is_symlink() or not path.is_file() or not path.stat().st_size:
            raise ValueError(f"Missing or invalid coverage input: {path.name}")
    export_coverage(directory / "coverage.json", profiles, maps)


def build_base_coverage(checks: Commands) -> None:
    base_sha = os.environ.get("CI_BASE_SHA", "")
    if not re.fullmatch(r"[0-9a-f]{40}", base_sha):
        raise ValueError("Coverage baseline requires an immutable 40-character CI_BASE_SHA")
    base = ROOT / "build/ci/base-source"
    base.mkdir(parents=True, exist_ok=False)
    archive = checks.directory / "base-source.tar"
    with archive.open("wb") as output:
        subprocess.run(["git", "archive", base_sha], cwd=ROOT, stdout=output, check=True)
    with tarfile.open(archive) as source:
        source.extractall(base, filter="data")
    archive.unlink()
    if test_commands(
        checks,
        cwd=base,
        scratch=str(ROOT / "build/swiftpm/coverage-base"),
        split_targets=manifest_test_targets(base),
        serial_timing_tests=present_serial_timing_tests(base),
    ):
        raise RuntimeError("Baseline coverage build/tests failed")


def load_coverage_metadata(path: Path, label: str) -> dict:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise ValueError(f"Cannot read {label} coverage metadata {path}: {error}") from error


def compare_coverage(checks: Commands) -> None:
    candidate = ROOT / "build/ci/unit"
    baseline = ROOT / "build/ci/coverage-base"
    candidate_metadata = load_coverage_metadata(candidate / "metadata.json", "candidate")
    baseline_metadata = load_coverage_metadata(baseline / "metadata.json", "base")
    if (not candidate_metadata.get("toolchain")
            or candidate_metadata["toolchain"] != baseline_metadata.get("toolchain")):
        raise ValueError("Coverage baseline and candidate toolchains differ")
    revision = os.environ.get("GITHUB_SHA")
    if (not revision or candidate_metadata.get("revision") != revision
            or baseline_metadata.get("revision") != os.environ.get("CI_BASE_SHA")):
        raise ValueError("Coverage reports came from different CI revisions")
    checks.run("coverage-no-regression", [sys.executable, "scripts/check-coverage.py",
               "--base", str(baseline / "coverage.json"),
               "--candidate", str(candidate / "coverage.json")])


def run_engine(checks: Commands, mode: str, iterations: int) -> None:
    require_hosted_mac()
    if checks.run("verification-build", ["bash", "scripts/bundle-app.sh", "--with-engine", "--verification"]):
        return
    for selected in ENGINE_MODES if mode == "all" else (mode,):
        repetitions = max(iterations, MINIMUM_REPETITIONS.get(selected, 1))
        run_probe_iterations(checks, selected, range(1, repetitions + 1))


def restore_shared_verification_bundle(*, test_engine: bool = False) -> bool:
    directory = ROOT / "build/ci/engine-build"
    if not (directory / "bundle.json").is_file():
        return False
    restore_bundle(ROOT, directory, test_engine=test_engine)
    return True


def discard_shared_verification_bundle() -> None:
    directory = ROOT / "build/ci/engine-build"
    for name in ("bundle.json", "verification.tar.zst"):
        (directory / name).unlink(missing_ok=True)
    bundle = ROOT / "build" / BUNDLE_NAME
    if bundle.is_symlink() or bundle.is_file():
        bundle.unlink()
    elif bundle.exists():
        shutil.rmtree(bundle)


def take_shared_verification_bundle(*, test_engine: bool = False) -> bool:
    """False when the job has to build the bundle itself."""
    try:
        return restore_shared_verification_bundle(test_engine=test_engine)
    except (OSError, ValueError, tarfile.TarError, subprocess.CalledProcessError, EOFError) as error:
        print(f"Shared verification bundle could not be restored; rebuilding it: {error}")
        discard_shared_verification_bundle()
        return False


def prepare_shaar_engine_bundle(checks: Commands) -> None:
    """The verification bundle with the pinned Shaar test engine in place of the shipping engine."""
    require_hosted_mac()
    if take_shared_verification_bundle(test_engine=True):
        checks.run("test-engine-signature", ["codesign", "--verify", "--deep", "--strict", f"build/{BUNDLE_NAME}"])
        return
    checks.run("verification-build",
               ["bash", "scripts/bundle-app.sh", "--configuration", "release", "--with-engine", "--verification"],
               env=dict(os.environ, SHAAR_TEST_SHAAR_ENGINE="1"))


def run_basic_browsing(checks: Commands, *, reuse_local: bool = False) -> None:
    require_hosted_mac()
    if reuse_local:
        if checks.run("verification-signature", ["codesign", "--verify", "--deep", "--strict", f"build/{BUNDLE_NAME}"]):
            return
    elif not take_shared_verification_bundle() and checks.run(
        "verification-build", ["bash", "scripts/bundle-app.sh", "--with-engine", "--verification"]
    ):
        return
    checks.run("normal-window-browsing", [sys.executable, "scripts/engine_fixture.py", "--basic-browsing"])


def run_probe_iterations(checks: Commands, mode: str, iterations: range) -> None:
    environment = dict(os.environ, SHAAR_PROBE_TIMEOUT_SCALE="3", ARCUSIS_PRIVATE_WINDOW_CI="1")
    for iteration in iterations:
        if mode == "baseline":
            flags = []
        elif mode == "private-window":
            flags = ["--private-window", "--private-only"]
        elif mode == "private-window-combined":
            flags = ["--private-window"]
        else:
            flags = [f"--{mode}"]
        is_private = mode in {"private-window", "private-window-combined"}
        proof = ROOT / "build/private-window-evidence"
        if is_private and proof.exists():
            shutil.rmtree(proof)
        # Only the normal Find setup inside the fixture may retry, never a probe iteration.
        name = f"{mode}-{iteration}"
        checks.run(name, [sys.executable, "scripts/engine_fixture.py", *flags],
                   env=dict(environment, SHAAR_RETRY_DIRECTORY=str(checks.directory), SHAAR_RETRY_PROBE=name))
        if is_private and proof.is_dir():
            shutil.copytree(proof, checks.directory / f"{mode}-{iteration}")


def publish_engine_shards(iterations: int) -> None:
    with output_file(Path(os.environ["GITHUB_OUTPUT"])).open("a") as output:
        output.write(f"shards={json.dumps(engine_shards(iterations))}\n")
        output.write(f"private_shards={json.dumps(private_shards(iterations))}\n")


def build_engine_bundle(checks: Commands, iterations: int) -> None:
    require_hosted_mac()
    if (checks.directory / "bundle.json").is_file():
        try:
            validate_bundle_archive(ROOT, checks.directory)
        except (OSError, ValueError, tarfile.TarError) as error:
            print(f"Discarding unusable verification bundle cache and rebuilding: {error}")
            (checks.directory / "bundle.json").unlink(missing_ok=True)
            (checks.directory / "verification.tar.zst").unlink(missing_ok=True)
        else:
            checks.results.append({
                "name": "verification-bundle-cache-validation",
                "command": ["validate cached source tree and archive digest"],
                "status": 0,
                "seconds": 0.0,
            })
            publish_engine_shards(iterations)
            checks.results.append(dict(name="cached-verification-bundle", command=[],
                                        status=0, seconds=0.0))
            print("Reusing integrity-checked verification bundle for this exact source tree")
            return
    if checks.run("verification-build", ["bash", "scripts/bundle-app.sh", "--with-engine", "--verification"]):
        return
    archive_bundle(ROOT, checks.directory)
    publish_engine_shards(iterations)


def run_probe_runner(checks: Commands, name: str) -> None:
    runner = RUNNERS_BY_NAME[name]
    command = runner.command(sys.executable, ROOT / "build" / BUNDLE_NAME, checks.directory)
    # Every runner is evaluated; an earlier runner failure never skips a later one.
    checks.run(f"runner-{name}", command)


def run_engine_shard(
    checks: Commands, shard: str, iterations: int, runners: list[str] | None = None,
    *, include_combined_private: bool = False,
) -> None:
    require_hosted_mac()
    modes = shard_modes(shard, iterations, include_combined_private=include_combined_private)
    assigned_runners = shard_runners(
        shard, iterations, runners or [], include_combined_private=include_combined_private
    )
    restore_bundle(ROOT, ROOT / "build/ci/engine-build")
    if checks.run("verification-signature", ["codesign", "--verify", "--deep", "--strict", "--verbose=2",
                                            f"build/{BUNDLE_NAME}"]):
        return
    crashes = CrashReportCollector(checks.directory)
    for mode, repetitions in modes:
        run_probe_iterations(checks, mode, repetitions)
        crashes.collect(checks.results)
    # Give ReportCrash time to finish writing reports from the modes before standalone
    # runners take their own snapshots of the crash directory.
    if modes and assigned_runners:
        crashes.settle(checks.results)
    for name in assigned_runners:
        run_probe_runner(checks, name)
        crashes.collect(checks.results)
    crashes.settle(checks.results)


def build_debug_tests(checks: Commands, name: str) -> int:
    return build_swift_tests(checks, name, DEBUG_TESTS_OPTIONS)


def pack_debug_tests(checks: Commands) -> None:
    if build_debug_tests(checks, "build"):
        return
    excluded = [argument for pattern in COMPILER_ONLY for argument in ("--exclude", pattern)]
    checks.run("pack", ["tar", "--zstd", *excluded, "-cf", str(output_file(checks.directory / DEBUG_TESTS_ARCHIVE)),
                        ".build"])


def unpack_debug_tests(directory: Path) -> None:
    metadata = json.loads((directory / "metadata.json").read_text(encoding="utf-8"))
    expected = {"revision": os.environ["GITHUB_SHA"], "toolchain": os.environ["CI_TOOLCHAIN_ID"]}
    if metadata != expected:
        raise ValueError("it has another commit or toolchain")
    subprocess.run(["tar", "-xf", str(directory / DEBUG_TESTS_ARCHIVE)], cwd=ROOT, check=True)


def prepare_debug_tests(checks: Commands, name: str) -> int:
    """Take the debug build that the job debug-tests made for all, or build the tests here."""
    try:
        unpack_debug_tests(ROOT / "build/ci/debug-tests")
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"::warning title=The shared build of the tests is not usable::{error}. This job builds them itself.")
        shutil.rmtree(ROOT / ".build", ignore_errors=True)
        return build_debug_tests(checks, name)
    return 0


def run_visuals(checks: Commands, shard: str) -> None:
    require_hosted_mac()
    if prepare_debug_tests(checks, "visual-build"):
        return
    environment = dict(os.environ, ARCUSIS_SIDEBAR_VISUAL_CI="1")
    filters = VISUAL_FILTERS if shard == "all" else VISUAL_SHARDS[shard]
    for name in filters:
        run_swift_tests(
            checks, name,
            ["swift", "test", "--skip-build", "--jobs", SWIFT_JOBS, "--filter", name,
             "--xunit-output", str(checks.directory / "swift.xml")],
            env=environment,
        )


def run_text_reading_tests(checks: Commands) -> None:
    """The tests that the job on the newest macOS leaves out. Every one of them has to run here."""
    if prepare_debug_tests(checks, "text-build"):
        return
    if not run_swift_tests(checks, "text", [
            "swift", "test", "--skip-build", *DEBUG_TESTS_OPTIONS, "--filter", TEXT_READING_FILTER,
            "--xunit-output", str(checks.directory / "swift.xml")]):
        require_exact_test_cases(checks.directory, TEXT_READING_TESTS)


def run_localization_captures(checks: Commands) -> None:
    require_hosted_mac()
    if prepare_debug_tests(checks, "localization-build"):
        return
    checks.run("localization-captures", [sys.executable, "scripts/test-localization.py"])


def run_localization_engine(checks: Commands) -> None:
    require_hosted_mac()
    if not restore_shared_verification_bundle():
        raise RuntimeError("Localization engine probe requires the shared verification bundle")
    checks.run("localization-engine", [sys.executable, "scripts/localization-fixture.py", "--skip-build"])


def run_sanitizer(checks: Commands, sanitizer: str) -> None:
    options = [*DEBUG_TESTS_OPTIONS, "--scratch-path", f"build/swiftpm/{sanitizer}", "--sanitize", sanitizer]
    if build_swift_tests(checks, f"{sanitizer}-build", options):
        return
    # A sanitizer takes its library out of the environment (strip_env). A test that starts a child
    # process needs it there: a child without it aborts before the test begins.
    sanitizer_options = "halt_on_error=1:strip_env=0"
    environment = dict(os.environ, ASAN_OPTIONS=sanitizer_options, TSAN_OPTIONS=sanitizer_options)
    run_swift_tests(
        checks, sanitizer,
        ["swift", "test", "--skip-build", *options, SERIAL_RUN,
         "--skip", TEXT_READING_FILTER, "--skip", BENCHMARK_FILTER, "--skip", SERIAL_TIMING_FILTER,
         "--xunit-output", str(checks.directory / "swift.xml")],
        env=environment,
    )


def run_scale_benchmark(checks: Commands) -> None:
    options = [*DEBUG_TESTS_OPTIONS, "--scratch-path", "build/swiftpm/scale-benchmark", "-Xswiftc", "-O"]
    if build_swift_tests(checks, "scale-build", options):
        return
    environment = dict(os.environ, SIDEBAR_BENCHMARK_TABS=str(SIDEBAR_TABS), COMMAND_SEARCH_BENCHMARK="1")
    if not run_swift_tests(checks, "benchmarks", [
            "swift", "test", "--skip-build", *options, SERIAL_RUN,
            "--filter", "SidebarWorkBenchmark|commandSearchReleaseBenchmarkWhenRequested",
            "--xunit-output", str(checks.directory / "swift.xml")], env=environment):
        report_benchmarks(checks.directory)


# DistributionChannelTests.swift declares free functions, so a filter on the filename selects none.
DISTRIBUTION_TESTS = (
    "onlyDeveloperIDBuildsIncludeAnUpdater", "onlyDeveloperIDBuildsIncludeAIControl",
    "channelNamesMatchTheBuildEnvironmentValues", "compiledChannelFollowsTheAppStoreCompilationCondition",
)


def verify_appstore_bundle(bundle: Path) -> None:
    contents = bundle / "Contents"
    with (contents / "Info.plist").open("rb") as source:
        info = plistlib.load(source)
    forbidden = sorted(key for key in info if key.startswith("SU") or key == "ShaarUseMockKeychain")
    if forbidden:
        raise ValueError(f"Unexpected App Store Info.plist keys: {', '.join(forbidden)}")
    if not (contents / "MacOS/ArcusisBrowser").is_file():
        raise ValueError("Missing App Store shell executable")
    if any(path.name.casefold() == "shaar" for path in (contents / "MacOS").iterdir()):
        raise ValueError("App Store shell contains the shaar CLI")


def appstore_shell_allowlist(directory: Path) -> Path:
    """Account for the framework omitted from the shell, only for this scan.

    The full release scan resolves these names from the bundled engine's exports and methods.
    """
    exports = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/shaar_engine.exports"
    entries = [f"dlsym:{name[1:]}" for name in exports.read_text().splitlines()
               if re.fullmatch(r"_shaar_(?!test_)[a-z0-9_]+", name)]
    entries += [
        # ChromiumShaarBackend forwards keyboard events to Chromium's CommandDispatcher.
        "selector:commandDispatcher",
        "selector:isEventBeingRedispatched:",
        "selector:preSendEvent:",
        # ChromiumPictureInPicture configures a Chromium NativeWidgetMac window.
        "selector:setActivationIndependence:",
    ]
    path = output_file(directory / "shell-engine-api.txt")
    path.write_text("\n".join(entries) + "\n")
    return path


def run_appstore(checks: Commands) -> None:
    environment = dict(os.environ, SHAAR_DISTRIBUTION="appstore")
    bundle = "build/Shaar Shell App Store.app"
    try:
        if checks.run("appstore-build", ["bash", "scripts/bundle-app.sh"], env=environment):
            return
        verify_appstore_bundle(ROOT / bundle)
        allowlist = appstore_shell_allowlist(checks.directory)
        if checks.run("private-api", [sys.executable, "scripts/check-private-api.py", bundle,
                                      "--allowlist", str(allowlist)]):
            return
        # Restrict the build as well as the filter to avoid recompiling the app and engine tests.
        if not run_swift_tests(checks, "distribution-channel", [
                "swift", "test", "--test-product", "BrowserCoreTests", "--jobs", SWIFT_JOBS,
                "--manifest-cache", "none", "--disable-automatic-resolution",
                "--scratch-path", "build/swiftpm/appstore", "--filter", "|".join(DISTRIBUTION_TESTS),
                "--xunit-output", str(checks.directory / "swift.xml")], env=environment):
            require_exact_test_cases(checks.directory, DISTRIBUTION_TESTS)
    finally:
        checks.run("resolved-pins", ["git", "diff", "--exit-code", "HEAD", "--", "Package.resolved"])


def run_dead_code(checks: Commands) -> None:
    if build_debug_tests(checks, "dead-code-build"):
        return
    checks.run("periphery", [
        "periphery", "scan", "--disable-update-check", "--index-store-path", str(ROOT / SWIFT_BUILD_OUTPUT),
        "--retain-public", "--retain-objc-accessible", "--retain-swift-ui-previews",
        "--retain-codable-properties", "--format", "json",
        "--write-results", str(checks.directory / "periphery.json"),
    ])


def record_stage_error(checks: Commands, error: Exception) -> None:
    message = str(error)
    error_report = output_file(checks.directory / "error.txt")
    stage_log = output_file(checks.directory / "stage-error.log")
    error_report.write_text(message + "\n")
    stage_log.write_text(message + "\n")
    checks.results.append(dict(name="stage-error", command=["report CI stage exception"],
                               status=1, seconds=0.0))
    print(message, file=sys.stderr)


def exit_on_terminate(signum: int, _frame) -> None:
    # A cancelled job sends SIGTERM. Exiting through Python lets a running Swift test command stop
    # its own process group instead of leaving the test processes behind.
    raise SystemExit(128 + signum)


def main() -> int:
    signal.signal(signal.SIGTERM, exit_on_terminate)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=(
        "swift-compile", "unit", "coverage-merge", "coverage-base", "coverage-compare", "abi-contract", "engine", "engine-build",
        "engine-shard", "basic-browsing", "debug-tests", "visual", "text", "localization",
        "localization-captures", "shaar-engine-simulation", "shipping", "appstore", "sanitize",
        "scale-benchmark", "dead-code"))
    parser.add_argument("--reuse-local-bundle", dest="reuse_local", action="store_true")
    parser.add_argument("--shard", choices=engine_shards(10) + private_shards(10), default="engine-1")
    parser.add_argument("--unit-shard", choices=("all", *UNIT_SHARDS), default="all")
    parser.add_argument("--visual-shard", choices=("all", *VISUAL_SHARDS), default="all")
    parser.add_argument("--mode", choices=("all", *ENGINE_MODES), default="all")
    parser.add_argument("--iterations", type=int, choices=range(1, 11), default=1)
    parser.add_argument("--runners", type=parse_runner_names, default=[],
                        help="comma separated standalone probe runners selected by changed paths")
    parser.add_argument("--include-combined-private", action="store_true",
                        help="Also schedule the combined private-plus-general probe (nightly)")
    parser.add_argument("--sanitizer", choices=("address", "thread"), default="address")
    parser.add_argument("--skip-relaunch-probe", action="store_true",
                        help="Skip relaunch-test-build and sparkle-relaunch while keeping sparkle-update")
    options = parser.parse_args()
    suffix = f"-{options.mode}" if options.stage == "engine" and options.mode != "all" else ""
    if options.stage == "engine-shard":
        suffix = f"-{options.shard}"
    if options.stage == "visual" and options.visual_shard != "all":
        suffix = f"-{options.visual_shard}"
    suffix += f"-{options.sanitizer}" if options.stage == "sanitize" else ""
    if options.stage == "coverage-merge":
        merge_unit_profiles(ROOT / "build/ci/unit")
        return 0
    checks = Commands(options.stage + suffix)
    try:
        if options.stage == "swift-compile":
            build_debug_tests(checks, "build")
        elif options.stage == "unit":
            if not test_commands(checks, shard=options.unit_shard) and options.unit_shard in ("all", "3"):
                checks.run("sidebar-dnd-restart", [sys.executable, "scripts/sidebar-dnd-probe.py",
                           "--skip-build", "--enable-code-coverage"])
        elif options.stage == "abi-contract":
            checks.run("engine-abi-contract", [sys.executable, "scripts/check-engine-abi-contract.py"])
        elif options.stage == "coverage-base":
            build_base_coverage(checks)
        elif options.stage == "coverage-compare":
            compare_coverage(checks)
        elif options.stage == "engine":
            run_engine(checks, options.mode, options.iterations)
        elif options.stage == "engine-build":
            build_engine_bundle(checks, options.iterations)
        elif options.stage == "engine-shard":
            run_engine_shard(
                checks, options.shard, options.iterations, options.runners,
                include_combined_private=options.include_combined_private,
            )
        elif options.stage == "basic-browsing":
            run_basic_browsing(checks, reuse_local=getattr(options, "reuse_local", False))
        elif options.stage == "debug-tests":
            pack_debug_tests(checks)
        elif options.stage == "visual":
            run_visuals(checks, options.visual_shard)
        elif options.stage == "text":
            run_text_reading_tests(checks)
        elif options.stage == "shaar-engine-simulation":
            prepare_shaar_engine_bundle(checks)
        elif options.stage == "localization":
            run_localization_engine(checks)
        elif options.stage == "localization-captures":
            run_localization_captures(checks)
        elif options.stage == "sanitize":
            run_sanitizer(checks, options.sanitizer)
        elif options.stage == "scale-benchmark":
            run_scale_benchmark(checks)
        elif options.stage == "appstore":
            run_appstore(checks)
        elif options.stage == "dead-code":
            run_dead_code(checks)
        elif options.stage == "shipping":
            if not checks.run("shipping-build", ["bash", "scripts/bundle-app.sh", "--with-engine"]):
                checks.run("signature", ["codesign", "--verify", "--deep", "--strict", "--verbose=2", "build/Shaar.app"])
                checks.run("sbom", [sys.executable, "scripts/ci-sbom.py"])
                checks.run("sbom-validation", [sys.executable, "-m", "spdx_tools.spdx.clitools.pyspdxtools",
                                               "--infile", str(checks.directory / "sbom.spdx.json")])
                if not any(item["status"] for item in checks.results):
                    checks.run("sparkle-update", [sys.executable, "scripts/ci-sparkle.py"])
                    # Report-only until every case has several green hosted runs, before-unload
                    # included (#3917). The budget keeps the 40-minute shipping job safe. See
                    # Notebook/Verification/Sparkle_Relaunch_Probe.md. Its test app is built last, when the
                    # candidate is already archived.
                    if not options.skip_relaunch_probe and not checks.run(
                        "relaunch-test-build", ["bash", "scripts/build-relaunch-test-app.sh"]
                    ):
                        checks.run("sparkle-relaunch", [
                            sys.executable, "scripts/probe-sparkle-relaunch.py",
                            "--evidence", str(checks.directory / "sparkle-relaunch"),
                            "--budget", "480", "--report-only"])
    except Exception as error:
        record_stage_error(checks, error)
        checks.finish()
        return 1
    return checks.finish()


if __name__ == "__main__":
    raise SystemExit(main())
