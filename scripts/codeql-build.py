#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Trace a fresh SwiftPM build or replay whole-module compilations for shipping sources."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shlex
import subprocess
import time

from ci_support import Commands, ROOT, SWIFT_SOURCE_ROOTS, swift_source_files, file_sha256
from swift_build_plan import manifest_commands, native_command_log, parallel_module_batches, prepare_inputs


PLAN = ROOT / "build/ci/codeql-swift/compile-plan.json"
SWIFT_COMPILER_CORES = 4


def source_hashes(root: Path, scope: str = "full", *, tracked: bool = True) -> dict[str, str]:
    return {name: file_sha256(root / name)
            for name in sorted(swift_source_files(root, scope, tracked=tracked))}


def command_sources(arguments: list[str], root: Path) -> set[str]:
    root = root.resolve()
    expanded = []
    for argument in arguments:
        if argument.startswith("@"):
            response = (root / argument[1:]).resolve()
            if not response.is_relative_to(root / "build") or response.stat().st_size > 1024 * 1024:
                raise ValueError("Unexpected Swift compiler response file")
            expanded.extend(shlex.split(response.read_text()))
        else:
            expanded.append(argument)
    sources = set()
    for argument in expanded:
        if argument.endswith(".swift"):
            path = (root / argument).resolve()
            if any(path.is_relative_to(root / directory) for directory in SWIFT_SOURCE_ROOTS):
                sources.add(path.relative_to(root).as_posix())
    return sources


def validate_compilation(arguments: list[str]) -> None:
    if ("-whole-module-optimization" not in arguments or arguments.count("-target") != 1
            or arguments[-1] == "-target"):
        raise ValueError("Swift analysis must freshly compile complete arm64 modules")
    target = arguments[arguments.index("-target") + 1]
    if not target.startswith("arm64-apple-macosx"):
        raise ValueError("Swift analysis must target the shipping arm64 architecture")


def compiler_threads(arguments: list[str], concurrent_modules: int) -> list[str]:
    if not 1 <= concurrent_modules <= SWIFT_COMPILER_CORES:
        raise ValueError("Swift module concurrency exceeds the CodeQL runner CPU budget")
    result = list(arguments)
    try:
        threads_index = result.index("-num-threads") + 1
        int(result[threads_index])
    except (ValueError, IndexError) as error:
        raise ValueError("Swift compiler command is missing its thread budget") from error
    result[threads_index] = str(SWIFT_COMPILER_CORES // concurrent_modules)
    return result


def compiler_commands(log: str, root: Path, compiler: Path, expected: set[str]) -> list[list[str]]:
    commands = []
    covered = set()
    for line in log.splitlines():
        if not line.startswith(str(compiler) + " "):
            continue
        arguments = shlex.split(line)
        if "-module-name" not in arguments or "-whole-module-optimization" not in arguments:
            continue
        validate_compilation(arguments)
        sources = command_sources(arguments, root)
        if not sources:
            continue
        if sources & covered:
            raise ValueError("Duplicate Swift module compiler invocation")
        if "-v" in arguments:
            arguments.remove("-v")
        commands.append(arguments)
        covered |= sources
    if not expected or covered != expected:
        raise ValueError(f"Native compiler plan omitted Swift sources: {sorted(expected - covered)}")
    return commands


def identity() -> dict:
    if "GITHUB_ACTIONS" not in os.environ and "GITHUB_SHA" not in os.environ:
        return {"revision": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
                "toolchain": subprocess.check_output(["swiftc", "--version"], text=True).strip()}
    return {"revision": os.environ["GITHUB_SHA"], "toolchain": os.environ["CI_TOOLCHAIN_ID"]}


def swift_build_arguments(scratch: str) -> list[str]:
    # The Intel runner traces the same arm64 target as the shipping app.
    return ["swift", "build", "--build-system", "native", "--jobs", "2", "--force-resolved-versions",
            "--scratch-path", scratch, "--arch", "arm64", "--disable-index-store", "--verbose",
            "-Xswiftc", "-whole-module-optimization", "-Xswiftc", "-Onone",
            "-Xswiftc", "-num-threads", "-Xswiftc", "2",
            "-Xswiftc", "-no-emit-module-separately-wmo"]


def prepare(scope: str) -> int:
    checks = Commands("codeql-prepare")
    compiler = Path(subprocess.check_output(["xcrun", "--find", "swiftc"], text=True).strip())
    if checks.run("clean", ["swift", "package", "--scratch-path", "build/swiftpm/codeql", "clean"]):
        return checks.finish()
    arguments = [*swift_build_arguments("build/swiftpm/codeql"), "--print-manifest-job-graph"]
    if checks.run("native-build-plan", arguments):
        return checks.finish()
    all_sources = source_hashes(ROOT)
    sources = all_sources if scope == "full" else source_hashes(ROOT, scope)
    scratch = ROOT / "build/swiftpm/codeql"
    manifest = manifest_commands(scratch / "debug.yaml")
    prepare_inputs(manifest, ROOT, scratch)
    commands = compiler_commands(native_command_log(manifest, compiler), ROOT, compiler, set(all_sources))
    commands = [command for command in commands if command_sources(command, ROOT) <= set(sources)]
    batches = parallel_module_batches(manifest, commands, max_parallel=2)
    PLAN.parent.mkdir(parents=True, exist_ok=True)
    plan = dict(identity(), scope=scope, compiler=str(compiler), compiler_sha256=file_sha256(compiler),
                sources=sources, batches=batches)
    PLAN.write_text(json.dumps(plan, indent=2) + "\n")
    return checks.finish()


def replay(scope: str = "full") -> int:
    started = time.monotonic()
    plan = json.loads(PLAN.read_text())
    if plan.get("scope") != scope:
        raise ValueError("Swift compiler plan analysis scope changed")
    if any(plan.get(key) != value for key, value in identity().items()) or plan["sources"] != source_hashes(ROOT, scope, tracked=False):
        raise ValueError("Swift compiler plan commit, toolchain or source content changed")
    source_validation = time.monotonic() - started
    compiler = Path(plan["compiler"])
    if not compiler.is_absolute() or file_sha256(compiler) != plan["compiler_sha256"]:
        raise ValueError("Swift compiler changed after planning")
    (PLAN.parent / "validation.json").write_text(json.dumps({
        "source_seconds": round(source_validation, 3),
        "compiler_seconds": round(time.monotonic() - started - source_validation, 3),
    }, indent=2) + "\n")
    checks = Commands("codeql-swift")
    covered = set()
    for batch in plan["batches"]:
        for arguments in batch:
            if arguments[0] != str(compiler):
                raise ValueError("Compiler plan executable changed")
            validate_compilation(arguments)
            covered |= command_sources(arguments, ROOT)
    if covered != set(plan["sources"]):
        raise ValueError("Compiler response files changed after planning")
    for batch in plan["batches"]:
        execution_batch = [compiler_threads(arguments, len(batch)) for arguments in batch]
        with ThreadPoolExecutor(max_workers=len(batch)) as pool:
            results = list(pool.map(lambda arguments: run_compiler(checks, arguments), execution_batch))
        for module, arguments, status, seconds, output in results:
            (checks.directory / f"{module}.log").write_text(output)
            print(f"::group::{module}", flush=True)
            print(output, end="" if output.endswith("\n") else "\n", flush=True)
            print("::endgroup::", flush=True)
            checks.results.append(dict(name=module, command=arguments, status=status, seconds=seconds))
        checks.write_reports()
        if any(status for _, _, status, _, _ in results):
            return checks.finish()
    return checks.finish()


def run_compiler(checks: Commands, arguments: list[str]) -> tuple[str, list[str], int, float, str]:
    module = arguments[arguments.index("-module-name") + 1]
    started = time.monotonic()
    try:
        process = subprocess.run(arguments, cwd=ROOT, text=True, stdout=subprocess.PIPE,
                                 stderr=subprocess.STDOUT, check=False)
        output = process.stdout
        status = process.returncode
    except OSError as error:
        output = str(error)
        status = 127
    return module, arguments, status, round(time.monotonic() - started, 3), output


def full_build() -> int:
    scratch = "build/swiftpm/codeql-full"
    if (ROOT / scratch).exists():
        raise ValueError("Full Swift analysis requires a fresh scratch directory")
    checks = Commands("codeql-swift")
    checks.run("full-build", [*swift_build_arguments(scratch), "--manifest-cache", "none"])
    return checks.finish()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("prepare", "replay", "full"))
    parser.add_argument("--scope", choices=("full", "shipping"), default="full")
    options = parser.parse_args()
    if options.mode == "full":
        return full_build()
    return prepare(options.scope) if options.mode == "prepare" else replay(options.scope)


if __name__ == "__main__":
    raise SystemExit(main())
