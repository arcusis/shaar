#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Fail when a macOS bundle imports private API.

The Mac App Store rejects binaries that load a PrivateFrameworks library or
import a symbol that no public SDK header declares. This script scans every
Mach-O file in a bundle and reports:

* ``private-framework``: a load command for a PrivateFrameworks library.
* ``private-framework-reference``: a path literal that points into
  PrivateFrameworks (a likely dlopen target).
* ``not-in-sdk``: an import that no SDK text stub (.tbd) exports.
* ``not-in-headers``: an import that an SDK text stub exports but that no
  public SDK header mentions.

Imports that resolve to libraries inside the bundle, Swift mangled names and
compiler-generated ABI symbols are not private API. A site-specific allowlist
file may list further symbols, one per line.

Private Objective-C selectors are not visible in the import table, so a clean
result does not prove their absence.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path


MACHO_MAGICS = {
    bytes.fromhex("feedfacf"),
    bytes.fromhex("cffaedfe"),
    bytes.fromhex("cafebabe"),
    bytes.fromhex("bebafeca"),
}
PRIVATE_FRAMEWORK_PATH = b"/PrivateFrameworks/"

IMPORT_LINE = re.compile(
    r"^\s+(?:0x[0-9A-Fa-f]+\s+)?(?P<symbol>\S+)\s+(?:\[[^\]]*\]\s+)?\(from (?P<library>[^)]*)\)")
DEPENDENT_LINE = re.compile(r"^\s+(?:[a-z][a-z-]*\s+)?(?P<path>[/@]\S.*?)\s*$")
IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z0-9_$]*")
TBD_SYMBOL_LISTS = re.compile(
    r"(?P<kind>symbols|weak-symbols|thread-local-symbols|objc-classes|objc-eh-types|objc-ivars)"
    r":\s*\[(?P<body>[^\]]*)\]")
OBJC_PREFIXES = {
    "objc-classes": ("_OBJC_CLASS_$_", "_OBJC_METACLASS_$_"),
    "objc-eh-types": ("_OBJC_EHTYPE_$_",),
    "objc-ivars": ("_OBJC_IVAR_$_",),
}
OBJC_SYMBOL_PREFIXES = ("OBJC_CLASS_$_", "OBJC_METACLASS_$_", "OBJC_EHTYPE_$_", "OBJC_IVAR_$_")
SWIFT_SYMBOL_PREFIXES = ("_$s", "$s", "_$S", "$S")
# Libraries whose exports are not declared in C headers: the C++ runtime
# exports mangled names, Swift runtimes export mangled Swift names and clang
# emits calls to the Objective-C runtime's ARC entry points on its own.
HEADERLESS_LIBRARY_PREFIXES = ("libc++", "libswift", "libobjc")
# `<weak-def-coalesce>` names weak symbols that the image defines itself.
INTERNAL_LIBRARIES = {"main-executable", "flat-namespace", "self", "<weak-def-coalesce>"}
# Compiler and linker generated names that the SDK declares in no header.
COMPILER_ABI_SYMBOLS = frozenset({
    "dyld_stub_binder", "___stack_chk_fail", "___stack_chk_guard", "___chkstk_darwin", "___bzero",
    "___CFConstantStringClassReference", "___kCFBooleanTrue", "___kCFBooleanFalse",
    "___NSArray0__struct", "___NSDictionary0__struct",
    "__NSConcreteGlobalBlock", "__NSConcreteStackBlock", "__NSConcreteMallocBlock",
    "__Block_object_assign", "__Block_object_dispose",
    "__availability_version_check", "___isPlatformVersionAtLeast", "___isOSVersionAtLeast",
    "_dispatch_queue_create_with_target$V2", "__os_log_default",
    "_OBJC_CLASS_$_OS_dispatch_queue", "_OBJC_CLASS_$_OS_os_log",
    "_OBJC_CLASS_$_NSConstantArray", "_OBJC_CLASS_$_NSConstantDictionary",
    "_OBJC_CLASS_$_NSConstantIntegerNumber", "_OBJC_CLASS_$_NSConstantDoubleNumber",
    "_OBJC_CLASS_$_NSConstantFloatNumber",
})
COMPILER_ABI_PATTERNS = (
    re.compile(r"^___(?:memcpy|memmove|memset|strcpy|strcat|strncpy|strncat|snprintf|vsnprintf|"
               r"sprintf|vsprintf|memccpy|strlcpy|strlcat)_chk$"),
    re.compile(r"^__Unwind_"),
    re.compile(r"^___gxx_personality_v0$"),
    re.compile(r".+\$(?:NOCANCEL|DARWIN_EXTSN|INODE64|UNIX2003|V2)$"),
)


@dataclass(frozen=True)
class Finding:
    binary: str
    kind: str
    library: str
    symbol: str


@dataclass(frozen=True)
class SdkIndex:
    """Public symbols per SDK text stub plus every identifier in SDK headers."""

    exports: frozenset[str]
    header_identifiers: frozenset[str]


def is_macho(path: Path) -> bool:
    if path.is_symlink() or not path.is_file():
        return False
    with path.open("rb") as handle:
        return handle.read(4) in MACHO_MAGICS


def find_machos(bundle: Path) -> list[Path]:
    return sorted(path for path in bundle.rglob("*") if is_macho(path))


def parse_imports(text: str) -> list[tuple[str, str]]:
    imports = []
    for line in text.splitlines():
        match = IMPORT_LINE.match(line)
        if match:
            imports.append((match["symbol"], match["library"].strip()))
    return imports


def parse_dependents(text: str) -> list[str]:
    paths = []
    for line in text.splitlines():
        match = DEPENDENT_LINE.match(line)
        if match:
            paths.append(match["path"])
    return paths


def parse_tbd_symbols(text: str) -> set[str]:
    symbols: set[str] = set()
    for match in TBD_SYMBOL_LISTS.finditer(text):
        prefixes = OBJC_PREFIXES.get(match["kind"], ("",))
        for raw in match["body"].replace("\n", " ").split(","):
            name = raw.strip().strip("'\"")
            if name:
                symbols.update(prefix + name for prefix in prefixes)
    return symbols


def sdk_stub_paths(sdk: Path) -> list[Path]:
    frameworks = sdk / "System/Library/Frameworks"
    patterns = (
        (frameworks, "*.framework/*.tbd"),
        (frameworks, "*.framework/Versions/*/*.tbd"),
        (sdk / "usr/lib", "*.tbd"),
        (sdk / "usr/lib/system", "*.tbd"),
        (sdk / "usr/lib/swift", "*.tbd"),
    )
    return [path for root, pattern in patterns for path in root.glob(pattern)]


def sdk_header_identifiers(sdk: Path) -> set[str]:
    identifiers: set[str] = set()
    for root in (sdk / "System/Library/Frameworks", sdk / "usr/include"):
        for directory, _, names in os.walk(root, followlinks=True):
            for name in names:
                if name.endswith((".h", ".modulemap")):
                    text = (Path(directory) / name).read_text(errors="ignore")
                    identifiers.update(IDENTIFIER.findall(text))
    return identifiers


def load_sdk_index(sdk: Path) -> SdkIndex:
    exports: set[str] = set()
    for stub in sdk_stub_paths(sdk):
        exports.update(parse_tbd_symbols(stub.read_text(errors="ignore")))
    return SdkIndex(frozenset(exports), frozenset(sdk_header_identifiers(sdk)))


def load_allowlist(path: Path | None) -> set[str]:
    if path is None:
        return set()
    entries = (line.split("#", 1)[0].strip() for line in path.read_text().splitlines())
    return {entry for entry in entries if entry}


def is_compiler_abi_symbol(symbol: str) -> bool:
    return symbol in COMPILER_ABI_SYMBOLS or any(
        pattern.match(symbol) for pattern in COMPILER_ABI_PATTERNS)


def header_name_candidates(symbol: str) -> list[str]:
    """Names under which a header could declare the imported symbol."""
    bare = symbol[1:] if symbol.startswith("_") else symbol
    for prefix in OBJC_SYMBOL_PREFIXES:
        if bare.startswith(prefix):
            return [bare[len(prefix):]]
    return [symbol, bare]


def is_swift_symbol(symbol: str) -> bool:
    return symbol.startswith(SWIFT_SYMBOL_PREFIXES)


def library_is_internal(library: str, bundle_libraries: set[str]) -> bool:
    return library in INTERNAL_LIBRARIES or library in bundle_libraries


def classify_import(symbol: str, library: str, sdk: SdkIndex, allowlist: set[str],
                    bundle_libraries: set[str]) -> str | None:
    """Return the finding kind for one import, or None when it is public."""
    if (symbol in allowlist or is_compiler_abi_symbol(symbol)
            or library_is_internal(library, bundle_libraries)):
        return None
    if symbol not in sdk.exports:
        return "not-in-sdk"
    if is_swift_symbol(symbol) or library.startswith(HEADERLESS_LIBRARY_PREFIXES):
        return None
    if not any(name in sdk.header_identifiers for name in header_name_candidates(symbol)):
        return "not-in-headers"
    return None


def library_stem(path: Path) -> str:
    """Name `dyld_info` prints for a library, derived from its install name."""
    name = path.name
    return name[:-len(".dylib")] if name.endswith(".dylib") else name


def private_framework_loads(paths: Iterable[str]) -> list[str]:
    return [path for path in paths if PRIVATE_FRAMEWORK_PATH.decode() in path]


def private_framework_references(data: bytes) -> list[str]:
    """Path literals that point into PrivateFrameworks (dlopen targets)."""
    pattern = re.compile(rb"/System/Library/PrivateFrameworks/[ -~]*")
    return sorted({match.group().decode("ascii", "replace") for match in pattern.finditer(data)})


def run_dyld_info(mode: str, binary: Path) -> str:
    result = subprocess.run(["xcrun", "dyld_info", mode, str(binary)],
                            capture_output=True, text=True, check=False)
    if result.returncode != 0:
        raise RuntimeError(f"dyld_info {mode} failed for {binary}: {result.stderr.strip()}")
    return result.stdout


def scan_binary(binary: Path, bundle: Path, sdk: SdkIndex, allowlist: set[str],
                bundle_libraries: set[str]) -> list[Finding]:
    name = str(binary.relative_to(bundle))
    findings = [Finding(name, "private-framework", path, "")
                for path in private_framework_loads(parse_dependents(run_dyld_info("-linked_dylibs", binary)))]
    findings += [Finding(name, "private-framework-reference", path, "")
                 for path in private_framework_references(binary.read_bytes())]
    for symbol, library in parse_imports(run_dyld_info("-imports", binary)):
        kind = classify_import(symbol, library, sdk, allowlist, bundle_libraries)
        if kind:
            findings.append(Finding(name, kind, library, symbol))
    return findings


def scan_bundle(bundle: Path, sdk: SdkIndex, allowlist: set[str]) -> tuple[list[Path], list[Finding]]:
    binaries = find_machos(bundle)
    bundle_libraries = {library_stem(path) for path in binaries}
    findings: list[Finding] = []
    for binary in binaries:
        findings += scan_binary(binary, bundle, sdk, allowlist, bundle_libraries)
    return binaries, sorted(set(findings), key=lambda f: (f.kind, f.library, f.symbol, f.binary))


def default_sdk_path() -> Path:
    result = subprocess.run(["xcrun", "--show-sdk-path"], capture_output=True, text=True, check=True)
    return Path(result.stdout.strip())


def format_findings(findings: list[Finding]) -> str:
    """One row per distinct finding, listing the binaries that contain it."""
    binaries: dict[tuple[str, str, str], list[str]] = {}
    for f in findings:
        binaries.setdefault((f.kind, f.library, f.symbol), []).append(f.binary)
    return "\n".join(f"{kind}\t{library}\t{symbol}\t{', '.join(names)}"
                     for (kind, library, symbol), names in binaries.items())


def parse_arguments(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("bundle", type=Path, help="app, framework or directory to scan")
    parser.add_argument("--sdk", type=Path, help="SDK path (default: xcrun --show-sdk-path)")
    parser.add_argument("--allowlist", type=Path, help="file of extra allowed symbols, one per line")
    parser.add_argument("--json", type=Path, dest="json_output", help="also write findings as JSON")
    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    args = parse_arguments(argv)
    if not args.bundle.is_dir():
        print(f"error: not a directory: {args.bundle}", file=sys.stderr)
        return 2
    sdk = load_sdk_index(args.sdk or default_sdk_path())
    binaries, findings = scan_bundle(args.bundle, sdk, load_allowlist(args.allowlist))
    if args.json_output:
        args.json_output.write_text(json.dumps([f.__dict__ for f in findings], indent=2) + "\n")
    print(f"scanned {len(binaries)} Mach-O files")
    if findings:
        report = format_findings(findings)
        print(report)
        print(f"FAIL: {len(report.splitlines())} distinct private API findings", file=sys.stderr)
        return 1
    print("OK: no private API imports found")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
