#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Sync a worktree to the test Mac, build incrementally, run changed-file tests, and compare coverage."""

from __future__ import annotations

import argparse
from dataclasses import dataclass, field
import importlib.util
from pathlib import Path
import shlex
import sys
from typing import Callable, Sequence

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    from lab.common import (  # type: ignore[no-redef]
        DEFAULT_PERSISTENT_ROOT,
        HIGH_LOAD_THRESHOLD,
        LabError,
        assert_test_machine,
        build_rsync_command,
        changed_files_in_worktree,
        default_host,
        env_allowed_hosts,
        format_command,
        is_local_host,
        print_stderr,
        query_machine_snapshot,
        remote_python_shell_snippet,
        remote_shell_path,
        run_shell,
        run_target_shell,
        sanitize_slot_name,
    )
else:
    from .common import (
        DEFAULT_PERSISTENT_ROOT,
        HIGH_LOAD_THRESHOLD,
        LabError,
        assert_test_machine,
        build_rsync_command,
        changed_files_in_worktree,
        default_host,
        env_allowed_hosts,
        format_command,
        is_local_host,
        print_stderr,
        query_machine_snapshot,
        remote_python_shell_snippet,
        remote_shell_path,
        run_shell,
        run_target_shell,
        sanitize_slot_name,
    )


ATOMIC_COVERAGE_FLAGS = (
    "-Xswiftc",
    "-Xllvm",
    "-Xswiftc",
    "-instrprof-atomic-counter-update-all",
    "-Xcc",
    "-fprofile-update=atomic",
)

SPLIT_TEST_TARGETS = (
    "BrowserCoreTests",
    "BrowserAppTests",
    "ShaarVerificationTests",
    "ShaarEngineABITests",
    "ShaarAgentProtocolTests",
    "ShaarCLITests",
)


@dataclass(frozen=True)
class TestSelection:
    """Resolved Python and Swift suites for a set of changed files."""

    python_full: bool
    python_suites: tuple[str, ...]
    run_lab_tests: bool
    swift_full: bool
    swift_suites: tuple[str, ...]

    @property
    def runs_python(self) -> bool:
        return self.python_full or bool(self.python_suites) or self.run_lab_tests

    @property
    def runs_swift(self) -> bool:
        return self.swift_full or bool(self.swift_suites)


@dataclass(frozen=True)
class VerifyConfig:
    """Configuration for one incremental verification run."""

    source_dir: Path
    host: str = field(default_factory=default_host)
    slot: str | None = None
    persistent_root: str = DEFAULT_PERSISTENT_ROOT
    base_ref: str = "HEAD"
    explicit_files: tuple[str, ...] = ()
    jobs: int = 3
    swift_jobs: int = 6
    all_tests: bool = False
    skip_sync: bool = False
    skip_swift: bool = False
    skip_python: bool = False
    coverage_baseline: str | None = None
    record_baseline: str | None = None
    dry_run: bool = False
    allowed_hosts: tuple[str, ...] = field(default_factory=env_allowed_hosts)


@dataclass(frozen=True)
class VerifyStep:
    """One named command step in a verification plan."""

    name: str
    kind: str  # "local" or "target"
    command: str | tuple[str, ...]


@dataclass(frozen=True)
class VerifyPlan:
    """Complete execution plan for incremental verification."""

    slot: str
    remote_src_dir: str
    remote_scratch_dir: str
    changed_files: tuple[str, ...]
    selection: TestSelection
    enable_coverage: bool
    steps: tuple[VerifyStep, ...]


def load_hook_selector(repo_root: Path):
    """Load `scripts/hook_test_selection.py` from `repo_root` without mutating sys.path."""
    selector_path = repo_root / "scripts" / "hook_test_selection.py"
    if not selector_path.is_file():
        raise LabError(f"Missing hook test selector: {selector_path}")
    spec = importlib.util.spec_from_file_location("_shaar_hook_test_selection", selector_path)
    if spec is None or spec.loader is None:
        raise LabError(f"Could not load hook test selector: {selector_path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def select_tests_for_files(
    changed_files: Sequence[str],
    repo_root: Path,
    *,
    all_tests: bool = False,
) -> TestSelection:
    """Map changed repo-relative paths to Python suites, lab unit tests, and Swift test suites."""
    if all_tests:
        return TestSelection(
            python_full=True,
            python_suites=(),
            run_lab_tests=True,
            swift_full=True,
            swift_suites=(),
        )

    normalized = [path.strip().lstrip("./") for path in changed_files if path.strip()]
    lab_files = [path for path in normalized if path == "scripts/lab" or path.startswith("scripts/lab/")]
    non_lab_files = [path for path in normalized if path not in lab_files]

    if not non_lab_files:
        return TestSelection(
            python_full=False,
            python_suites=(),
            run_lab_tests=bool(lab_files),
            swift_full=False,
            swift_suites=(),
        )

    selector = load_hook_selector(repo_root)
    chosen = selector.select_suites(non_lab_files)
    return TestSelection(
        python_full=bool(chosen.python_full),
        python_suites=tuple(chosen.python_suites),
        run_lab_tests=bool(lab_files),
        swift_full=bool(chosen.swift_full),
        swift_suites=tuple(chosen.swift_suites),
    )


def build_coverage_export_snippet(remote_src_dir: str, remote_scratch_dir: str, output_json: str) -> str:
    """Build a shell snippet exporting LLVM coverage JSON from the incremental scratch directory."""
    targets_space = " ".join(SPLIT_TEST_TARGETS)
    src_q = remote_shell_path(remote_src_dir)
    prof_q = remote_shell_path(f"{remote_scratch_dir}/debug/codecov/default.profdata")
    products_q = remote_shell_path(f"{remote_scratch_dir}/debug")
    out_q = remote_shell_path(output_json)
    return (
        f"cd {src_q} && "
        f"PROF={prof_q} && "
        'if [ ! -f "$PROF" ]; then echo "Missing coverage profile: $PROF" >&2; exit 2; fi && '
        f"PRODUCTS={products_q} && "
        "EXECS=() && "
        f"for T in {targets_space}; do "
        '  CAND="$PRODUCTS/$T.xctest/Contents/MacOS/$T"; '
        '  if [ -f "$CAND" ]; then EXECS+=("$CAND"); fi; '
        "done && "
        "if [ ${#EXECS[@]} -eq 0 ]; then "
        '  CAND="$PRODUCTS/ArcusisBrowserPackageTests.xctest/Contents/MacOS/ArcusisBrowserPackageTests"; '
        '  if [ ! -f "$CAND" ]; then echo "Missing test executable for coverage" >&2; exit 2; fi; '
        '  EXECS=("$CAND"); '
        "fi && "
        'COV_ARGS=("${EXECS[0]}") && '
        'for EXTRA in "${EXECS[@]:1}"; do COV_ARGS+=(-object "$EXTRA"); done && '
        f'mkdir -p "$(dirname {out_q})" && '
        f'xcrun llvm-cov export -summary-only -instr-profile "$PROF" "${{COV_ARGS[@]}}" > {out_q}'
    )


def build_verify_plan(config: VerifyConfig) -> VerifyPlan:
    """Construct the ordered sync, incremental Swift build/test, coverage, and Python test steps."""
    if config.coverage_baseline and config.record_baseline:
        raise ValueError("Cannot combine --coverage-baseline and --record-baseline in one run")

    source_dir = config.source_dir.resolve()
    slot = sanitize_slot_name(config.slot or source_dir.name)
    root = config.persistent_root.rstrip("/")
    remote_src_dir = (
        str(source_dir) if is_local_host(config.host) and config.skip_sync else f"{root}/worktrees/{slot}/src"
    )
    changed_files = tuple(
        config.explicit_files
        if config.explicit_files
        else changed_files_in_worktree(source_dir, base_ref=config.base_ref)
    )
    selection = select_tests_for_files(changed_files, source_dir, all_tests=config.all_tests)

    run_swift = (not config.skip_swift) and (
        selection.runs_swift or bool(config.coverage_baseline) or bool(config.record_baseline)
    )
    enable_coverage = run_swift and (bool(config.coverage_baseline) or bool(config.record_baseline))

    scratch_leaf = "scratch-cov" if enable_coverage else "scratch"
    remote_scratch_dir = f"{root}/worktrees/{slot}/{scratch_leaf}"
    coverage_dir = f"{root}/worktrees/{slot}/coverage"
    candidate_cov_json = f"{coverage_dir}/candidate.json"

    src_q = remote_shell_path(remote_src_dir)
    scratch_q = remote_shell_path(remote_scratch_dir)
    cov_dir_q = remote_shell_path(coverage_dir)

    steps: list[VerifyStep] = []

    if not config.skip_sync and not is_local_host(config.host):
        steps.append(
            VerifyStep(
                name="prepare-dirs",
                kind="target",
                command=f"mkdir -p {src_q} {scratch_q} {cov_dir_q}",
            )
        )
        steps.append(
            VerifyStep(
                name="sync-worktree",
                kind="local",
                command=tuple(build_rsync_command(source_dir, config.host, remote_src_dir)),
            )
        )
    else:
        steps.append(
            VerifyStep(
                name="prepare-dirs",
                kind="target",
                command=f"mkdir -p {scratch_q} {cov_dir_q}",
            )
        )

    py_select = remote_python_shell_snippet(remote_src_dir)

    if not config.skip_python and selection.run_lab_tests:
        steps.append(
            VerifyStep(
                name="python-lab-tests",
                kind="target",
                command=(
                    f"cd {src_q} && {py_select} && "
                    '"$PY" -m unittest discover -s scripts/lab/tests -v'
                ),
            )
        )

    if not config.skip_python and (selection.python_full or selection.python_suites):
        pattern_args = ""
        if not selection.python_full:
            patterns = [f"--pattern {shlex.quote(suite + '/*')}" for suite in selection.python_suites]
            pattern_args = " " + " ".join(patterns)
        steps.append(
            VerifyStep(
                name="python-tests",
                kind="target",
                command=(
                    f"cd {src_q} && {py_select} && "
                    f'"$PY" scripts/test-python.py --jobs {config.jobs}{pattern_args}'
                ),
            )
        )

    if run_swift:
        cov_flags = (
            " --enable-code-coverage " + " ".join(shlex.quote(flag) for flag in ATOMIC_COVERAGE_FLAGS)
            if enable_coverage
            else ""
        )
        common_swift_flags = (
            f"--scratch-path {scratch_q} --jobs {config.swift_jobs} "
            f"--force-resolved-versions{cov_flags}"
        )
        steps.append(
            VerifyStep(
                name="swift-build-tests",
                kind="target",
                command=f"cd {src_q} && swift build --build-tests {common_swift_flags}",
            )
        )

        filter_args = ""
        if not selection.swift_full and not enable_coverage and selection.swift_suites:
            swift_patterns = ["^" + suite + r"\." for suite in selection.swift_suites]
            filters = [f"--filter {shlex.quote(pattern)}" for pattern in swift_patterns]
            filter_args = " " + " ".join(filters)
        steps.append(
            VerifyStep(
                name="swift-test",
                kind="target",
                command=f"cd {src_q} && swift test --skip-build {common_swift_flags}{filter_args}",
            )
        )

    if enable_coverage:
        export_target = config.record_baseline or candidate_cov_json
        steps.append(
            VerifyStep(
                name="coverage-export",
                kind="target",
                command=build_coverage_export_snippet(remote_src_dir, remote_scratch_dir, export_target),
            )
        )
        if config.coverage_baseline:
            base_q = remote_shell_path(config.coverage_baseline)
            cand_q = remote_shell_path(candidate_cov_json)
            steps.append(
                VerifyStep(
                    name="coverage-compare",
                    kind="target",
                    command=(
                        f"cd {src_q} && {py_select} && "
                        f'"$PY" scripts/check-coverage.py --base {base_q} --candidate {cand_q}'
                    ),
                )
            )

    return VerifyPlan(
        slot=slot,
        remote_src_dir=remote_src_dir,
        remote_scratch_dir=remote_scratch_dir,
        changed_files=changed_files,
        selection=selection,
        enable_coverage=enable_coverage,
        steps=tuple(steps),
    )


def format_verify_plan(plan: VerifyPlan, host: str) -> str:
    """Format a human-readable summary of the verification plan."""
    lines = [
        f"Lab verify plan (host={host}, slot={plan.slot})",
        f"  Source dir : {plan.remote_src_dir}",
        f"  Scratch dir: {plan.remote_scratch_dir} (kept for incremental rebuilds)",
        f"  Changed    : {len(plan.changed_files)} file(s)",
        f"  Python     : {'full' if plan.selection.python_full else ', '.join(plan.selection.python_suites) or 'none'}"
        + (" + scripts/lab/tests" if plan.selection.run_lab_tests else ""),
        f"  Swift      : {'full' if plan.selection.swift_full else ', '.join(plan.selection.swift_suites) or 'none'}",
        f"  Coverage   : {'enabled' if plan.enable_coverage else 'disabled'}",
        f"  Steps ({len(plan.steps)}):",
    ]
    for index, step in enumerate(plan.steps, start=1):
        rendered = step.command if isinstance(step.command, str) else format_command(step.command)
        lines.append(f"    {index}. [{step.kind}] {step.name}: {rendered}")
    return "\n".join(lines)


def execute_verify_plan(
    plan: VerifyPlan,
    config: VerifyConfig,
    *,
    snapshot_fn: Callable[[str | None], object] = query_machine_snapshot,
) -> int:
    """Execute a prepared verification plan after verifying the target is an authorized test Mac."""
    print(format_verify_plan(plan, config.host))
    if config.dry_run:
        return 0

    snapshot = snapshot_fn(config.host)
    assert_test_machine(
        snapshot.hostname,
        allowed_hosts=config.allowed_hosts,
        authorized_marker=snapshot.authorized_marker,
    )
    if snapshot.load is not None:
        print(
            f"Target machine: {snapshot.hostname} "
            f"(load 1m={snapshot.load.one:.2f}, 5m={snapshot.load.five:.2f}, 15m={snapshot.load.fifteen:.2f})"
        )
        if snapshot.load.one >= HIGH_LOAD_THRESHOLD:
            print_stderr(
                f"Warning: 1-minute load on {snapshot.hostname} is {snapshot.load.one:.2f} "
                f"(>= {HIGH_LOAD_THRESHOLD:.1f}); timings may be noisy."
            )

    for step in plan.steps:
        print(f"\n==> [{step.name}]")
        if step.kind == "local":
            assert isinstance(step.command, tuple)
            result = run_shell(step.command, capture=False, check=False)
        else:
            assert isinstance(step.command, str)
            result = run_target_shell(config.host, step.command, capture=False, check=False)
        if result.returncode != 0:
            print_stderr(f"Step {step.name!r} failed with exit code {result.returncode}.")
            return result.returncode
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=Path.cwd(), help="Local worktree to sync and verify")
    parser.add_argument("--host", default=default_host(), help="Target test Mac SSH host or 'local' (env: SHAAR_LAB_HOST)")
    parser.add_argument("--slot", default=None, help="Persistent build slot name on test Mac (default: worktree dir name)")
    parser.add_argument("--persistent-root", default=DEFAULT_PERSISTENT_ROOT, help="Persistent lab root on test Mac")
    parser.add_argument("--base", default="HEAD", help="Git ref used to find changed files (default: HEAD)")
    parser.add_argument("--files", nargs="*", default=(), help="Explicit changed repo-relative paths (skips git diff)")
    parser.add_argument("--jobs", type=int, default=3, help="Parallel Python test workers (default: 3)")
    parser.add_argument("--swift-jobs", type=int, default=6, help="Swift build/test parallel jobs (default: 6)")
    parser.add_argument("--all-tests", action="store_true", help="Run full Python and Swift suites instead of changed-only")
    parser.add_argument("--skip-sync", action="store_true", help="Skip rsync (use existing directory on target)")
    parser.add_argument("--skip-swift", action="store_true", help="Skip Swift build and Swift tests")
    parser.add_argument("--skip-python", action="store_true", help="Skip Python tests")
    cov_group = parser.add_mutually_exclusive_group()
    cov_group.add_argument(
        "--coverage-baseline",
        default=None,
        help="Path to baseline coverage JSON on test Mac for comparison",
    )
    cov_group.add_argument(
        "--record-baseline",
        default=None,
        help="Export coverage JSON to this path on test Mac as a new baseline",
    )
    parser.add_argument("--dry-run", action="store_true", help="Print the sync/build/test/coverage plan without executing")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    options = build_parser().parse_args(argv)
    config = VerifyConfig(
        source_dir=options.source,
        host=options.host,
        slot=options.slot,
        persistent_root=options.persistent_root,
        base_ref=options.base,
        explicit_files=tuple(options.files),
        jobs=options.jobs,
        swift_jobs=options.swift_jobs,
        all_tests=options.all_tests,
        skip_sync=options.skip_sync,
        skip_swift=options.skip_swift,
        skip_python=options.skip_python,
        coverage_baseline=options.coverage_baseline,
        record_baseline=options.record_baseline,
        dry_run=options.dry_run,
    )
    try:
        plan = build_verify_plan(config)
        return execute_verify_plan(plan, config)
    except (LabError, ValueError) as error:
        print_stderr(f"Error: {error}")
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
