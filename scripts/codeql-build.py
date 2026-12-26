#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Trace fresh Swift object builds in bounded batches, with imports prepared before tracing."""

import argparse
import json
import os
from pathlib import Path
import shlex
import subprocess
import time

from ci_support import Commands, ROOT, SWIFT_SOURCE_ROOTS, swift_source_files, file_sha256
from swift_build_plan import manifest_commands, module_emission, native_command_log, ordered_modules, prepare_inputs


PLAN = ROOT / "build/ci/codeql-swift/compile-plan.json"
SCRATCH = "build/swiftpm/codeql"
FULL_SCRATCH = "build/swiftpm/codeql-full"
IMPORTS = ROOT / SCRATCH / "arm64-apple-macosx/debug/Modules"
BATCH_SIZE = 32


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
    def option(flag: str) -> str:
        if arguments.count(flag) != 1 or arguments[-1] == flag:
            raise ValueError(f"Expected one Swift compiler value for {flag}")
        return arguments[arguments.index(flag) + 1]

    if not option("-target").startswith("arm64-apple-macosx"):
        raise ValueError("Swift analysis must target the shipping arm64 architecture")
    required = {"-c", "-enable-batch-mode", "-no-emit-module-separately", "-Onone", "-gnone"}
    forbidden = {"-whole-module-optimization", "-wmo", "-disable-batch-mode",
                 "-driver-batch-count", "-num-threads", "-experimental-emit-module-separately",
                 "-experimental-skip-non-inlinable-function-bodies",
                 "-experimental-skip-non-inlinable-function-bodies-without-types"}
    jobs = [arg for arg in arguments if arg.startswith("-j")]
    if (not required.issubset(arguments) or forbidden.intersection(arguments) or jobs != ["-j1"]
            or option("-driver-batch-size-limit") != str(BATCH_SIZE)):
        raise ValueError("Swift analysis requires serial, bounded primary-file batches")


def compiler_commands(log: str, root: Path, compiler: Path, expected: set[str]) -> list[list[str]]:
    commands = []
    covered = set()
    for line in log.splitlines():
        if not line.startswith(str(compiler) + " "):
            continue
        arguments = shlex.split(line)
        if "-module-name" not in arguments or "-c" not in arguments:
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
    # CodeQL extracts every primary file in a frontend invocation. WMO and a
    # separate emit-module job both hand it the entire browser in one process.
    # In batch mode -j1 serializes the frontends. -num-threads is for WMO.
    arguments = ["swift", "build", "--build-system", "native", "--jobs", "1",
                 "--force-resolved-versions", "--scratch-path", scratch, "--arch", "arm64",
                 "--disable-index-store", "--verbose", "-Xswiftc", "-Onone", "-Xswiftc", "-gnone",
                 "-Xswiftc", "-enable-batch-mode", "-Xswiftc", "-driver-batch-size-limit",
                 "-Xswiftc", str(BATCH_SIZE), "-Xswiftc", "-no-emit-module-separately"]
    if scratch == FULL_SCRATCH:
        arguments.extend(["-Xswiftc", "-I", "-Xswiftc", str(IMPORTS)])
    return arguments


def prepare(scope: str, *, emit_imports: bool = False) -> int:
    checks = Commands("codeql-prepare")
    compiler = Path(subprocess.check_output(["xcrun", "--find", "swiftc"], text=True).strip())
    if checks.run("clean", ["swift", "package", "--scratch-path", SCRATCH, "clean"]):
        return checks.finish()
    arguments = [*swift_build_arguments(SCRATCH), "--print-manifest-job-graph"]
    if checks.run("native-build-plan", arguments):
        return checks.finish()
    all_sources = source_hashes(ROOT)
    sources = all_sources if scope == "full" else source_hashes(ROOT, scope)
    scratch = ROOT / SCRATCH
    manifest = manifest_commands(scratch / "debug.yaml")
    prepare_inputs(manifest, ROOT, scratch)
    commands = compiler_commands(native_command_log(manifest, compiler), ROOT, compiler, set(all_sources))
    commands = [command for command in commands if command_sources(command, ROOT) <= set(sources)]
    modules = ordered_modules(manifest, commands)
    if emit_imports:
        # With separate module emission disabled the traced compiler may
        # produce only partial modules. Build the imports first, without objects.
        for arguments in modules:
            name = arguments[arguments.index("-module-name") + 1]
            if checks.run(f"import-{name}", module_emission(arguments)):
                return checks.finish()
    PLAN.parent.mkdir(parents=True, exist_ok=True)
    plan = dict(identity(), scope=scope, compiler=str(compiler), compiler_sha256=file_sha256(compiler),
                sources=sources, modules=modules)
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
    for arguments in plan["modules"]:
        if arguments[0] != str(compiler):
            raise ValueError("Compiler plan executable changed")
        validate_compilation(arguments)
        covered |= command_sources(arguments, ROOT)
    if covered != set(plan["sources"]):
        raise ValueError("Compiler response files changed after planning")
    for arguments in plan["modules"]:
        module = arguments[arguments.index("-module-name") + 1]
        if checks.run(module, arguments):
            break
    return checks.finish()


def full_build(*, prepared: bool = False) -> int:
    if (ROOT / FULL_SCRATCH).exists():
        raise ValueError("Full Swift analysis requires a fresh scratch directory")
    # The shipping guard runs this command standalone, outside CodeQL.
    if not prepared and prepare("full", emit_imports=True):
        return 1
    if not (IMPORTS / "ArcusisBrowser.swiftmodule").is_file():
        raise ValueError("Missing Swift imports from before CodeQL initialization")
    checks = Commands("codeql-swift")
    checks.run("full-build", [*swift_build_arguments(FULL_SCRATCH), "--manifest-cache", "none"])
    return checks.finish()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("prepare", "replay", "full"))
    parser.add_argument("--scope", choices=("full", "shipping"), default="full")
    parser.add_argument("--emit-imports", action="store_true", help="Emit Swift modules before tracing")
    parser.add_argument("--prepared", action="store_true", help="Use imports built before tracing")
    options = parser.parse_args()
    if options.mode == "prepare":
        return prepare(options.scope, emit_imports=options.emit_imports)
    if options.mode == "full":
        return full_build(prepared=options.prepared)
    return replay(options.scope)


if __name__ == "__main__":
    raise SystemExit(main())
