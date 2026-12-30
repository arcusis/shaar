#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Compare the speed of two builds on the test Mac with alternating order and >= 10 rounds."""

from __future__ import annotations

import argparse
from dataclasses import asdict, dataclass, field
import json
from pathlib import Path
import shlex
import sys
import time
from typing import Callable, Sequence

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    from lab.common import (  # type: ignore[no-redef]
        HIGH_LOAD_THRESHOLD,
        LabError,
        LoadAverage,
        TimingSummary,
        assert_test_machine,
        default_host,
        env_allowed_hosts,
        parse_uptime_load,
        print_stderr,
        query_machine_snapshot,
        run_target_shell,
        summarize_timings,
    )
else:
    from .common import (
        HIGH_LOAD_THRESHOLD,
        LabError,
        LoadAverage,
        TimingSummary,
        assert_test_machine,
        default_host,
        env_allowed_hosts,
        parse_uptime_load,
        print_stderr,
        query_machine_snapshot,
        run_target_shell,
        summarize_timings,
    )


MIN_ROUNDS = 10


@dataclass(frozen=True)
class BenchConfig:
    """Configuration for an alternating A/B speed benchmark."""

    old_cmd: str
    new_cmd: str
    rounds: int = MIN_ROUNDS
    warmup: int = 1
    cooldown: float = 0.0
    host: str = field(default_factory=default_host)
    old_label: str = "old"
    new_label: str = "new"
    json_out: Path | None = None
    dry_run: bool = False
    allowed_hosts: tuple[str, ...] = field(default_factory=env_allowed_hosts)


@dataclass(frozen=True)
class RoundSample:
    """Measured timings and machine load for one paired round."""

    round_index: int
    order: tuple[str, str]
    old_seconds: float
    new_seconds: float
    load_before_1m: float | None
    load_after_1m: float | None


@dataclass(frozen=True)
class BenchReport:
    """Aggregated comparison statistics across all alternating rounds."""

    hostname: str
    rounds: int
    warmup: int
    old_label: str
    new_label: str
    old_summary: TimingSummary
    new_summary: TimingSummary
    median_delta_seconds: float
    median_delta_pct: float
    worst_delta_seconds: float
    worst_delta_pct: float
    new_wins: int
    old_wins: int
    ties: int
    max_load_1m: float | None
    high_load_warning: bool
    samples: tuple[RoundSample, ...]

    def to_dict(self) -> dict[str, object]:
        return {
            "hostname": self.hostname,
            "rounds": self.rounds,
            "warmup": self.warmup,
            "old_label": self.old_label,
            "new_label": self.new_label,
            "old": self.old_summary.to_dict(),
            "new": self.new_summary.to_dict(),
            "median_delta_seconds": self.median_delta_seconds,
            "median_delta_pct": self.median_delta_pct,
            "worst_delta_seconds": self.worst_delta_seconds,
            "worst_delta_pct": self.worst_delta_pct,
            "new_wins": self.new_wins,
            "old_wins": self.old_wins,
            "ties": self.ties,
            "max_load_1m": self.max_load_1m,
            "high_load_warning": self.high_load_warning,
            "samples": [asdict(sample) for sample in self.samples],
        }


def validate_rounds(rounds: int) -> int:
    """Enforce at least 10 rounds so median and worst-case timings are statistically meaningful."""
    if rounds < MIN_ROUNDS:
        raise ValueError(f"Benchmark requires at least {MIN_ROUNDS} rounds (got {rounds}).")
    return rounds


def round_order(round_index: int) -> tuple[str, str]:
    """Alternate execution order each round to cancel thermal and cache drift."""
    return ("old", "new") if round_index % 2 == 0 else ("new", "old")


def resolve_commands(
    *,
    old_cmd: str | None,
    new_cmd: str | None,
    old_target: str | None,
    new_target: str | None,
    cmd_template: str | None,
) -> tuple[str, str]:
    """Resolve explicit old/new commands or substitute `{target}` into a shared template."""
    if old_cmd and new_cmd:
        return old_cmd, new_cmd
    if cmd_template and old_target and new_target:
        if "{target}" not in cmd_template:
            raise ValueError("--cmd template must contain '{target}'")
        return (
            cmd_template.replace("{target}", shlex.quote(old_target)),
            cmd_template.replace("{target}", shlex.quote(new_target)),
        )
    raise ValueError("Provide either (--old-cmd and --new-cmd) or (--old, --new, and --cmd)")


def compute_bench_report(
    hostname: str,
    samples: Sequence[RoundSample],
    *,
    warmup: int,
    old_label: str = "old",
    new_label: str = "new",
) -> BenchReport:
    """Compute median, worst-case, delta, win-count, and load metrics from round samples."""
    if not samples:
        raise ValueError("Cannot compute benchmark report with zero samples")
    old_summary = summarize_timings([sample.old_seconds for sample in samples])
    new_summary = summarize_timings([sample.new_seconds for sample in samples])

    median_delta = new_summary.median - old_summary.median
    median_pct = (100.0 * median_delta / old_summary.median) if old_summary.median > 0 else 0.0
    worst_delta = new_summary.worst - old_summary.worst
    worst_pct = (100.0 * worst_delta / old_summary.worst) if old_summary.worst > 0 else 0.0

    new_wins = sum(1 for sample in samples if sample.new_seconds < sample.old_seconds)
    old_wins = sum(1 for sample in samples if sample.old_seconds < sample.new_seconds)
    ties = len(samples) - new_wins - old_wins

    loads = [
        value
        for sample in samples
        for value in (sample.load_before_1m, sample.load_after_1m)
        if value is not None
    ]
    max_load = max(loads) if loads else None

    return BenchReport(
        hostname=hostname,
        rounds=len(samples),
        warmup=warmup,
        old_label=old_label,
        new_label=new_label,
        old_summary=old_summary,
        new_summary=new_summary,
        median_delta_seconds=median_delta,
        median_delta_pct=median_pct,
        worst_delta_seconds=worst_delta,
        worst_delta_pct=worst_pct,
        new_wins=new_wins,
        old_wins=old_wins,
        ties=ties,
        max_load_1m=max_load,
        high_load_warning=bool(max_load is not None and max_load >= HIGH_LOAD_THRESHOLD),
        samples=tuple(samples),
    )


def format_bench_report(report: BenchReport) -> str:
    """Format a concise comparison table with median, worst-case, and machine load."""
    lines = [
        f"Lab A/B benchmark on {report.hostname} ({report.rounds} alternating rounds, {report.warmup} warmup)",
        f"  {report.old_label:<12} median={report.old_summary.median:.3f}s  worst={report.old_summary.worst:.3f}s  "
        f"best={report.old_summary.best:.3f}s  p95={report.old_summary.p95:.3f}s",
        f"  {report.new_label:<12} median={report.new_summary.median:.3f}s  worst={report.new_summary.worst:.3f}s  "
        f"best={report.new_summary.best:.3f}s  p95={report.new_summary.p95:.3f}s",
        f"  Delta median : {report.median_delta_seconds:+.3f}s ({report.median_delta_pct:+.1f}%)",
        f"  Delta worst  : {report.worst_delta_seconds:+.3f}s ({report.worst_delta_pct:+.1f}%)",
        f"  Paired wins  : {report.new_label}={report.new_wins}, {report.old_label}={report.old_wins}, ties={report.ties}",
    ]
    if report.max_load_1m is not None:
        lines.append(f"  Max 1m load  : {report.max_load_1m:.2f}")
    if report.high_load_warning:
        lines.append(
            f"  WARNING      : Machine load reached >= {HIGH_LOAD_THRESHOLD:.1f}; re-run when the test Mac is quiet."
        )
    return "\n".join(lines)


def _sample_load(host: str) -> LoadAverage | None:
    result = run_target_shell(host, "uptime", capture=True, check=False)
    if result.returncode != 0:
        return None
    return parse_uptime_load(result.stdout)


def _run_one(host: str, command: str) -> None:
    result = run_target_shell(host, command, capture=True, check=False)
    if result.returncode != 0:
        raise LabError(
            f"Benchmark command failed (exit {result.returncode}): {command}\n"
            f"stderr: {result.stderr.strip()}"
        )


def run_bench(
    config: BenchConfig,
    *,
    snapshot_fn: Callable[[str | None], object] = query_machine_snapshot,
    load_fn: Callable[[str], LoadAverage | None] = _sample_load,
    exec_fn: Callable[[str, str], None] = _run_one,
    clock: Callable[[], float] = time.perf_counter,
    sleep_fn: Callable[[float], None] = time.sleep,
) -> BenchReport:
    """Execute alternating warmup and measured rounds on the test Mac and return a BenchReport."""
    validate_rounds(config.rounds)
    if config.warmup < 0:
        raise ValueError(f"Warmup rounds must be >= 0 (got {config.warmup})")

    if config.dry_run:
        schedule = [f"r{i + 1}:{round_order(i)[0]}->{round_order(i)[1]}" for i in range(config.rounds)]
        print(
            f"Lab bench dry-run (host={config.host}, rounds={config.rounds}, warmup={config.warmup})\n"
            f"  {config.old_label}: {config.old_cmd}\n"
            f"  {config.new_label}: {config.new_cmd}\n"
            f"  Schedule: {', '.join(schedule)}"
        )
        dummy = RoundSample(0, ("old", "new"), 0.0, 0.0, None, None)
        return compute_bench_report(
            hostname=config.host,
            samples=[dummy],
            warmup=config.warmup,
            old_label=config.old_label,
            new_label=config.new_label,
        )

    snapshot = snapshot_fn(config.host)
    assert_test_machine(
        snapshot.hostname,
        allowed_hosts=config.allowed_hosts,
        authorized_marker=snapshot.authorized_marker,
    )
    commands = {"old": config.old_cmd, "new": config.new_cmd}

    for _ in range(config.warmup):
        for side in ("old", "new"):
            exec_fn(config.host, commands[side])
            if config.cooldown > 0:
                sleep_fn(config.cooldown)

    samples: list[RoundSample] = []
    for round_index in range(config.rounds):
        order = round_order(round_index)
        load_before = load_fn(config.host)
        timings: dict[str, float] = {}
        for side in order:
            started = clock()
            exec_fn(config.host, commands[side])
            timings[side] = clock() - started
            if config.cooldown > 0:
                sleep_fn(config.cooldown)
        load_after = load_fn(config.host)
        samples.append(
            RoundSample(
                round_index=round_index + 1,
                order=order,
                old_seconds=timings["old"],
                new_seconds=timings["new"],
                load_before_1m=load_before.one if load_before else None,
                load_after_1m=load_after.one if load_after else None,
            )
        )

    report = compute_bench_report(
        hostname=snapshot.hostname,
        samples=samples,
        warmup=config.warmup,
        old_label=config.old_label,
        new_label=config.new_label,
    )
    if config.json_out is not None:
        config.json_out.parent.mkdir(parents=True, exist_ok=True)
        config.json_out.write_text(json.dumps(report.to_dict(), indent=2) + "\n", encoding="utf-8")
    return report


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default=default_host(), help="Target test Mac SSH host or 'local' (env: SHAAR_LAB_HOST)")
    parser.add_argument("--old-cmd", default=None, help="Full shell command for the baseline build")
    parser.add_argument("--new-cmd", default=None, help="Full shell command for the candidate build")
    parser.add_argument("--old", dest="old_target", default=None, help="Baseline path substituted into --cmd {target}")
    parser.add_argument("--new", dest="new_target", default=None, help="Candidate path substituted into --cmd {target}")
    parser.add_argument("--cmd", dest="cmd_template", default=None, help="Shared command template containing {target}")
    parser.add_argument("--old-label", default="old", help="Display label for the baseline build")
    parser.add_argument("--new-label", default="new", help="Display label for the candidate build")
    parser.add_argument("--rounds", type=int, default=MIN_ROUNDS, help=f"Measured alternating rounds (>= {MIN_ROUNDS})")
    parser.add_argument("--warmup", type=int, default=1, help="Unmeasured warmup rounds before timing (default: 1)")
    parser.add_argument("--cooldown", type=float, default=0.0, help="Seconds to pause between individual runs")
    parser.add_argument("--json", dest="json_out", type=Path, default=None, help="Optional JSON output path")
    parser.add_argument("--dry-run", action="store_true", help="Print alternating schedule without running commands")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    options = build_parser().parse_args(argv)
    try:
        old_cmd, new_cmd = resolve_commands(
            old_cmd=options.old_cmd,
            new_cmd=options.new_cmd,
            old_target=options.old_target,
            new_target=options.new_target,
            cmd_template=options.cmd_template,
        )
        config = BenchConfig(
            old_cmd=old_cmd,
            new_cmd=new_cmd,
            rounds=options.rounds,
            warmup=options.warmup,
            cooldown=options.cooldown,
            host=options.host,
            old_label=options.old_label,
            new_label=options.new_label,
            json_out=options.json_out,
            dry_run=options.dry_run,
        )
        report = run_bench(config)
    except (LabError, ValueError) as error:
        print_stderr(f"Error: {error}")
        return 2
    if not options.dry_run:
        print(format_bench_report(report))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
