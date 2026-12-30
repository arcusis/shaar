# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Transfer one hosted verification bundle to independent probe shards."""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile

from ci_support import file_sha256, output_file
from engine_probe_runners import RUNNERS_BY_NAME


BUNDLE_NAME = "Shaar Verification.app"
FRAMEWORK = f"{BUNDLE_NAME}/Contents/Frameworks/Chromium Framework.framework"
ENGINE_SHARD_COUNT = 4
# Command receipts and full diagnostics share the same stage, run and attempt naming.
SHARD_EVIDENCE = re.compile(r"ci-engine-shard-(?P<shard>private-[0-9]+)-[0-9]+-(?P<attempt>[0-9]+)")

# Average observed job runtimes, in seconds, across the three recent full engine
# runs. These are scheduling hints only; every requested probe iteration is
# still assigned to exactly one shard.
ENGINE_PROBE_WEIGHTS_SECONDS = {
    "baseline": 484,
    "dev-mode": 55,
    "private-multitab": 54,
    "private-window": 90,
    "private-window-combined": 489,
    "quit-exit": 52,
    "session-recovery": 45,
}


def matching_pr_bundle_run_id(response: dict, pr_number: int, repository_full_name: str) -> str:
    """Select the newest successful same-repository PR run for an exact source SHA."""
    if not repository_full_name:
        return ""
    runs = [
        run
        for run in (response.get("workflow_runs") or [])
        if isinstance(run, dict)
        if run.get("conclusion") == "success"
        and (run.get("head_repository") or {}).get("full_name") == repository_full_name
        and any(pr.get("number") == pr_number
                for pr in (run.get("pull_requests") or []) if isinstance(pr, dict))
    ]
    if not runs:
        return ""
    return str(max(runs, key=lambda run: run.get("run_number", 0))["id"])


def private_window_checks(iterations: int) -> list[str]:
    """Names of every private-window repetition the shards must run, as commands.json records them."""
    return [f"private-window-{index}" for index in range(1, max(3, iterations) + 1)]


def _read_commands_file(path: Path, label: str) -> list[dict]:
    try:
        recorded = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        print(f"Unreadable shard results in {label}: {error}", file=sys.stderr)
        return []
    return [item for item in recorded if isinstance(item, dict)] if isinstance(recorded, list) else []


def latest_shard_commands(evidence: Path) -> list[dict]:
    """Command results of each shard's newest attempt; a re-run replaces that shard's earlier result."""
    latest: dict[str, tuple[int, Path]] = {}
    for directory in evidence.iterdir() if evidence.is_dir() else ():
        if not directory.is_dir():
            continue
        match = SHARD_EVIDENCE.fullmatch(directory.name)
        if match and int(match["attempt"]) > latest.get(match["shard"], (0, directory))[0]:
            latest[match["shard"]] = (int(match["attempt"]), directory)
    if latest:
        commands = []
        for _, directory in latest.values():
            commands += _read_commands_file(directory / "commands.json", directory.name)
        return commands
    # actions/download-artifact extracts a single matching pattern artifact directly into path
    # without creating a per-artifact subdirectory.
    direct = evidence / "commands.json"
    if not direct.is_symlink() and direct.is_file():
        return _read_commands_file(direct, direct.name)
    return []


def private_window_results(evidence: Path, iterations: int) -> dict[str, str]:
    """passed, failed or missing for every required repetition. Anything but passed blocks the merge."""
    statuses: dict[str, list] = {name: [] for name in private_window_checks(iterations)}
    for command in latest_shard_commands(evidence):
        if command.get("name") in statuses:
            statuses[command["name"]].append(command.get("status"))
    return {name: "missing" if not found else "passed" if found == [0] and type(found[0]) is int else "failed"
            for name, found in statuses.items()}


def private_window_verdict(evidence: Path, iterations: int) -> int:
    results = private_window_results(evidence, iterations)
    lines = [f"| {name} | {result} |" for name, result in results.items()]
    print("\n".join(lines))
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with output_file(Path(summary)).open("a") as output:
            output.write("### Private-window engine check\n\n| Repetition | Result |\n| --- | --- |\n"
                         + "\n".join(lines) + "\n")
    return int(any(result != "passed" for result in results.values()))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)
    select = subparsers.add_parser("select-pr-bundle-run")
    select.add_argument("runs_file", type=Path)
    select.add_argument("pr_number", type=int)
    select.add_argument("repository_full_name")
    verdict = subparsers.add_parser("private-window-verdict")
    verdict.add_argument("evidence", type=Path, help="directory holding the downloaded shard artifacts")
    verdict.add_argument("--iterations", type=int, choices=range(1, 11), default=1)
    arguments = parser.parse_args(argv)
    if arguments.command == "private-window-verdict":
        return private_window_verdict(arguments.evidence, arguments.iterations)
    if arguments.command == "select-pr-bundle-run":
        response = json.loads(arguments.runs_file.read_text())
        print(
            matching_pr_bundle_run_id(
                response, arguments.pr_number, arguments.repository_full_name
            )
        )
        return 0
    return 2


def engine_shards(iterations: int) -> list[str]:
    if not 1 <= iterations <= 10:
        raise ValueError("Engine iterations must be between 1 and 10")
    return [f"engine-{index}" for index in range(1, ENGINE_SHARD_COUNT + 1)]


def private_shards(iterations: int) -> list[str]:
    """Run the three mandatory private-only rounds on one Mac; fan out longer runs up to four Macs."""
    if not 1 <= iterations <= 10:
        raise ValueError("Engine iterations must be between 1 and 10")
    count = 1 if iterations <= 3 else min(4, (iterations + 2) // 3)
    return [f"private-{index}" for index in range(1, count + 1)]


def _engine_shard_assignments(
    iterations: int, *, include_combined_private: bool = False
) -> dict[str, list[tuple[str, int]]]:
    shards = engine_shards(iterations)
    assignments = {shard: [] for shard in shards}
    loads = {shard: 0 for shard in shards}
    repetitions = {
        "baseline": iterations,
        "dev-mode": iterations,
        "private-multitab": iterations,
        "quit-exit": max(3, iterations),
        "session-recovery": iterations,
    }
    if include_combined_private:
        repetitions["private-window-combined"] = 1
    probes = [
        (mode, index)
        for mode in repetitions
        for index in range(1, repetitions[mode] + 1)
    ]
    mode_order = {mode: index for index, mode in enumerate(ENGINE_PROBE_WEIGHTS_SECONDS)}
    probes.sort(key=lambda probe: (
        -ENGINE_PROBE_WEIGHTS_SECONDS[probe[0]], mode_order[probe[0]], probe[1]
    ))
    for mode, index in probes:
        shard = min(shards, key=lambda candidate: (loads[candidate], candidate))
        assignments[shard].append((mode, index))
        loads[shard] += ENGINE_PROBE_WEIGHTS_SECONDS[mode]
    return assignments


def shard_modes(
    shard: str, iterations: int, *, include_combined_private: bool = False
) -> list[tuple[str, range]]:
    private = private_shards(iterations)
    if shard in private:
        return [("private-window", range(private.index(shard) + 1, max(3, iterations) + 1, len(private)))]
    if shard not in engine_shards(iterations):
        raise ValueError(f"Unknown engine shard: {shard}")
    assigned = _engine_shard_assignments(
        iterations, include_combined_private=include_combined_private
    )[shard]
    # A baseline failure must not prevent this shard from proving Dev Mode.
    assigned.sort(key=lambda item: item[0] != "dev-mode")
    return [
        (mode, range(index, index + 1))
        for mode, index in assigned
    ]


def shard_runners(
    shard: str, iterations: int, runners: list[str], *, include_combined_private: bool = False
) -> list[str]:
    """Runners this shard executes: each goes to the shard with the least estimated load."""
    if shard in private_shards(iterations):
        if runners:
            raise ValueError("Standalone probes belong to the general engine shards")
        return []
    if shard not in engine_shards(iterations):
        raise ValueError(f"Unknown engine shard: {shard}")
    loads = {
        name: sum(ENGINE_PROBE_WEIGHTS_SECONDS[mode] for mode, _ in assigned)
        for name, assigned in _engine_shard_assignments(
            iterations, include_combined_private=include_combined_private
        ).items()
    }
    placed = {name: [] for name in loads}
    ordered = sorted(runners, key=lambda name: (-RUNNERS_BY_NAME[name].weight_seconds, name))
    for runner in ordered:
        target = min(loads, key=lambda candidate: (loads[candidate], candidate))
        placed[target].append(runner)
        loads[target] += RUNNERS_BY_NAME[runner].weight_seconds
    return placed[shard]


def bundle_toolchain() -> str:
    """The toolchain that built the bundle. A job on another macOS names the one of the build job."""
    return os.environ.get("CI_BUNDLE_TOOLCHAIN_ID") or os.environ["CI_TOOLCHAIN_ID"]


def context(root: Path) -> dict:
    pin = json.loads((root / "ThirdParty/ChromiumEngine/pin.json").read_text())
    # The Git tree hash covers every tracked file, so it also binds the build inputs.
    return {"sourceTree": os.environ["CI_SOURCE_TREE"],
            "toolchain": bundle_toolchain(),
            "engine": pin["sha256"]}


def validate_archive_outputs(directory: Path) -> None:
    if directory.is_symlink() or not directory.is_dir():
        raise ValueError(f"Verification archive output directory is not a regular directory: {directory}")
    for name in ("verification.tar.zst", "bundle.json"):
        path = directory / name
        if path.is_symlink():
            raise ValueError(f"Verification archive output must not be a symlink: {path}")
        if path.exists() and not path.is_file():
            raise ValueError(f"Verification archive output is not a regular file: {path}")


def archive_bundle(root: Path, directory: Path) -> None:
    validate_archive_outputs(directory)
    bundle = root / "build" / BUNDLE_NAME
    if not bundle.is_dir() or bundle.is_symlink():
        raise ValueError("Verification bundle is missing")
    archive = directory / "verification.tar.zst"
    # Python 3.13 tarfile has safe extraction filters but no zstd support.
    with tempfile.TemporaryFile() as raw:
        with tarfile.open(fileobj=raw, mode="w") as output:
            output.add(bundle, arcname=BUNDLE_NAME, filter=lambda item: None if item.name == FRAMEWORK else item)
        raw.seek(0)
        with archive.open("wb") as compressed:
            subprocess.run(["zstd", "-q", "-1", "-c"], stdin=raw, stdout=compressed, check=True)
    metadata = dict(context(root), sha256=file_sha256(archive))
    (directory / "bundle.json").write_text(json.dumps(metadata, indent=2) + "\n")


def validate_bundle_archive(root: Path, directory: Path) -> Path:
    validate_archive_outputs(directory)
    metadata_path = directory / "bundle.json"
    try:
        metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise ValueError(
            f"Verification bundle metadata is missing or invalid: {metadata_path}: {error}"
        ) from error
    if not isinstance(metadata, dict):
        raise ValueError(f"Verification bundle metadata must be a JSON object: {metadata_path}")
    if any(metadata.get(key) != value for key, value in context(root).items()):
        raise ValueError("Verification bundle source tree, toolchain or engine pin differs")
    archive = directory / "verification.tar.zst"
    if file_sha256(archive) != metadata.get("sha256"):
        raise ValueError("Verification bundle digest differs")
    return archive


def restore_bundle(root: Path, directory: Path, *, test_engine: bool = False) -> None:
    archive = validate_bundle_archive(root, directory)
    destination = root / "build"
    if destination.is_symlink() or not destination.is_dir():
        raise ValueError("Verification bundle destination is not a directory")
    bundle_destination = destination / BUNDLE_NAME
    if bundle_destination.exists() or bundle_destination.is_symlink():
        raise ValueError("Verification bundle destination already exists")
    with tempfile.TemporaryFile() as raw:
        subprocess.run(["zstd", "-q", "-dc", str(archive)], stdout=raw, check=True)
        raw.seek(0)
        with tarfile.open(fileobj=raw) as source:
            for member in source.getmembers():
                parts = Path(member.name).parts
                if not parts or parts[0] != BUNDLE_NAME or ".." in parts:
                    raise ValueError("Verification archive contains an unexpected root")
                if member.name == FRAMEWORK or member.name.startswith(FRAMEWORK + "/"):
                    raise ValueError("Verification archive contains a bundled engine")
            source.extractall(destination, filter="data")
    for path in (bundle_destination, bundle_destination / "Contents", bundle_destination / "Contents/Frameworks"):
        if path.is_symlink():
            raise ValueError("Verification framework destination contains a symlink")
    restage_engine(root, test_engine)


def restage_engine(root: Path, test_engine: bool) -> None:
    subprocess.run(["bash", "scripts/ci-restore-engine.sh", "test" if test_engine else "production"],
                   cwd=root, check=True)


if __name__ == "__main__":
    sys.exit(main())
