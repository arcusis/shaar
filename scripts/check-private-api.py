#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Fail when a macOS bundle uses private API.

The Mac App Store rejects binaries that load a PrivateFrameworks library or
import a symbol that no public SDK header declares. This script scans every
Mach-O file in a bundle and reports:

* ``private-framework``: a load command for a PrivateFrameworks library.
* ``private-framework-reference``: a path literal that points into
  PrivateFrameworks (a likely dlopen target).
* ``not-in-sdk``: an import that no SDK text stub (.tbd) exports.
* ``not-in-headers``: an import that an SDK text stub exports but that no
  public SDK header mentions.
* ``private-selector``: an Objective-C selector reference with a leading
  underscore that no public SDK header declares. Apple reserves these names,
  so a reference is a private call or an override of a private method.
* ``undeclared-selector``: any other selector reference that no public SDK
  header declares and no class, category or protocol in the bundle defines.
* ``private-override``: a method with a leading underscore that no public SDK
  header declares, defined by a bundle class that inherits from an SDK class.
* ``sdk-category-method``: a method that no public SDK header declares, added
  by a bundle category to a class outside the bundle. It replaces any private
  method of the same name.

Literal ``dlsym`` names get the same checks as imports unless a bundle binary
exports them.

Imports that resolve to libraries inside the bundle, Swift mangled names and
compiler-generated ABI symbols are not private API. An allowlist file may list
known findings, one ``kind:name`` entry per line (see ``ALLOWLIST_KINDS``).

Not covered: selectors that code builds at run time from strings
(``NSSelectorFromString``, ``sel_registerName``, key-value coding keys) have
no selector reference, and an override of a private method without a leading
underscore looks like any other subclass method. A clean result does not prove
the bundle is free of private API.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from collections.abc import Iterable, Iterator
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
# Selectors that the compiler emits or that Swift interop defines itself.
COMPILER_SELECTORS = frozenset({".cxx_construct", ".cxx_destruct"})
COMPILER_SELECTOR_PREFIXES = ("__swift_",)
# `llvm-objdump --macho --objc-meta-data` output. Relative method lists print
# offsets instead of names, so only the protocol list's absolute lists match
# OBJDUMP_METHOD_NAME; `dyld_info -objc` supplies class and category methods.
OBJDUMP_SECTION = re.compile(r"^Contents of \([^,]+,(?P<section>[^)]+)\) section")
OBJDUMP_SELECTOR_REFERENCE = re.compile(r"^\s+0x[0-9A-Fa-f]+\s+(?P<selector>\S+)\s*$")
OBJDUMP_METHOD_NAME = re.compile(r"^\s+name\s+0x[0-9A-Fa-f]+\s+(?P<selector>\S+)\s*$")
OBJDUMP_METHOD_TYPES = re.compile(r"^\s+types\s+0x")
# `dyld_info -objc` output: `@interface Class : Superclass <Protocols>` or
# `@interface Class(Category)`, then one `0xADDR  -[Class selector]` per method.
DYLD_CONTAINER = re.compile(
    r"^\s+@interface (?P<owner>[^\s(]+)(?:\((?P<category>[^)]*)\))?(?:\s*:\s*(?P<superclass>\S+))?")
DYLD_METHOD = re.compile(r"^\s+0x[0-9A-Fa-f]+\s+[-+]\[\S+ (?P<selector>[^\]\s]+)\]\s*$")
DYLD_SELREFS_SIZE = re.compile(r"^\s+0x[0-9A-Fa-f]+\s+__objc_selrefs\s+(?P<size>\d+)\s*$")
DLSYM_LINE = re.compile(r"^\s+\[dlsym\]\s+(?P<symbol>[^<\s]\S*)\s*$")
EXPORT_LINE = re.compile(r"^\s+0x[0-9A-Fa-f]+\s+(?P<symbol>\S+)")
# `dyld_info -objc` prints `(null)` for the superclass of a root class.
NO_SUPERCLASS = "(null)"
SWIFT_ROOT_CLASSES = frozenset({"_TtCs12_SwiftObject"})
POINTER_SIZE = 8
DYLD_INFO_MODES = ("-linked_dylibs", "-imports", "-exports", "-objc", "-dlsyms", "-segments")
PRIVATE_HEADER_DIRECTORY = "PrivateHeaders"
PRIVATE_MODULE_MAP_SUFFIX = ".private.modulemap"
# Allowlist entry kinds. Each entry names the finding it accepts:
#   import:_symbol               an import (not-in-sdk, not-in-headers)
#   dlsym:name                   a literal dlsym name
#   selector:name                a selector reference
#   override:SDKClass selector   a private-override finding
#   category:SDKClass selector   an sdk-category-method finding
ALLOWLIST_KINDS = frozenset({"import", "dlsym", "selector", "override", "category"})
DEFINITION_ALLOWLIST_KINDS = {"sdk-category-method": "category", "private-override": "override"}
# Objective-C declarations in SDK headers: methods start a line with - or +.
HEADER_METHOD = re.compile(r"^[ \t]*[-+][ \t]*\(", re.MULTILINE)
HEADER_PROPERTY = re.compile(r"^[ \t]*@property\b", re.MULTILINE)
HEADER_DECLARATION_END = re.compile(r"[;{]")
SELECTOR_KEYWORD = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)\s*:")
BLOCK_PROPERTY_NAME = re.compile(r"\^\s*([A-Za-z_][A-Za-z0-9_]*)\s*\)")
PROPERTY_ACCESSOR = re.compile(r"\b(?P<kind>getter|setter)\s*=\s*(?P<name>[A-Za-z_][A-Za-z0-9_:]*)")
# Availability, nullability and attribute macros that may follow a property
# name: an upper-case prefix and an underscore (NS_SWIFT_NAME, __attribute__).
DECLARATION_MACRO = re.compile(r"[A-Z_][A-Z0-9]*_\w*")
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
    selectors: frozenset[str] = frozenset()


@dataclass(frozen=True)
class ObjcContainer:
    """A class or category in `dyld_info -objc` output and the selectors it defines."""

    owner: str
    category: str | None
    superclass: str | None
    selectors: frozenset[str]


@dataclass(frozen=True)
class RuntimeNames:
    """Names one binary uses or provides outside its import table."""

    selectors: frozenset[str]
    protocol_methods: frozenset[str]
    containers: tuple[ObjcContainer, ...]
    dlsyms: frozenset[str]
    exports: frozenset[str]

    @property
    def methods(self) -> frozenset[str]:
        return self.protocol_methods.union(*(container.selectors for container in self.containers))


class ScanError(RuntimeError):
    """A tool failed or its output no longer matches the parser."""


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


def strip_parenthesized(text: str) -> str:
    """Drop every parenthesized group, nested ones included."""
    kept: list[str] = []
    depth = 0
    for character in text:
        if character == "(":
            depth += 1
            if depth == 1:
                kept.append(" ")
        elif character == ")":
            depth = max(0, depth - 1)
        elif depth == 0:
            kept.append(character)
    return "".join(kept)


def declaration_text(text: str, start: int) -> str:
    end = HEADER_DECLARATION_END.search(text, start)
    return text[start:end.start() if end else len(text)]


def method_selector(declaration: str) -> str | None:
    """Selector of `- (type)part:(type)arg part:(type)arg;`."""
    body = strip_parenthesized(declaration.lstrip()[1:])
    keywords = SELECTOR_KEYWORD.findall(body)
    if keywords:
        return "".join(f"{keyword}:" for keyword in keywords)
    name = IDENTIFIER.search(body)
    return name.group() if name else None


def property_name(declaration: str) -> str | None:
    block = BLOCK_PROPERTY_NAME.search(declaration)
    if block:
        return block.group(1)
    body = strip_parenthesized(declaration.split("@property", 1)[1])
    names = [name for name in IDENTIFIER.findall(body) if not DECLARATION_MACRO.fullmatch(name)]
    return names[-1] if names else None


def property_selectors(declaration: str) -> set[str]:
    """Getter and setter of `@property (attributes) type name;`."""
    name = property_name(declaration)
    if not name:
        return set()
    accessors = {match["kind"]: match["name"] for match in PROPERTY_ACCESSOR.finditer(declaration)}
    setter = accessors.get("setter", f"set{name[:1].upper()}{name[1:]}:")
    return {accessors.get("getter", name), setter}


def header_selectors(text: str) -> set[str]:
    selectors = {method_selector(declaration_text(text, match.start()))
                 for match in HEADER_METHOD.finditer(text)}
    for match in HEADER_PROPERTY.finditer(text):
        selectors |= property_selectors(declaration_text(text, match.start()))
    return {selector for selector in selectors if selector}


def public_header_paths(sdk: Path) -> Iterator[Path]:
    """Headers and module maps outside any PrivateHeaders directory."""
    for root in (sdk / "System/Library/Frameworks", sdk / "usr/include"):
        for directory, subdirectories, names in os.walk(root, followlinks=True):
            subdirectories[:] = [name for name in subdirectories if name != PRIVATE_HEADER_DIRECTORY]
            for name in names:
                if name.endswith((".h", ".modulemap")) and not name.endswith(PRIVATE_MODULE_MAP_SUFFIX):
                    yield Path(directory) / name


def scan_sdk_headers(sdk: Path) -> tuple[set[str], set[str]]:
    """Every identifier and every Objective-C selector the public SDK headers declare."""
    identifiers: set[str] = set()
    selectors: set[str] = set()
    for path in public_header_paths(sdk):
        text = path.read_text(errors="ignore")
        identifiers.update(IDENTIFIER.findall(text))
        if path.suffix == ".h":
            selectors |= header_selectors(text)
    return identifiers, selectors


def load_sdk_index(sdk: Path) -> SdkIndex:
    exports: set[str] = set()
    for stub in sdk_stub_paths(sdk):
        exports.update(parse_tbd_symbols(stub.read_text(errors="ignore")))
    identifiers, selectors = scan_sdk_headers(sdk)
    return SdkIndex(frozenset(exports), frozenset(identifiers), frozenset(selectors))


def allowlist_entry(kind: str, name: str) -> str:
    return f"{kind}:{name}"


def load_allowlist(path: Path | None) -> frozenset[str]:
    """`kind:name` entries; `#` starts a comment. An entry without a known kind is an error."""
    if path is None:
        return frozenset()
    entries: set[str] = set()
    for number, line in enumerate(path.read_text().splitlines(), start=1):
        entry = line.split("#", 1)[0].strip()
        if not entry:
            continue
        kind, separator, name = entry.partition(":")
        if not separator or kind not in ALLOWLIST_KINDS or not name.strip():
            kinds = ", ".join(sorted(ALLOWLIST_KINDS))
            raise ScanError(f"{path}:{number}: allowlist entry needs a kind prefix ({kinds}): {entry}")
        entries.add(allowlist_entry(kind, " ".join(name.split())))
    return frozenset(entries)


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


def classify_import(symbol: str, library: str, sdk: SdkIndex, allowlist: frozenset[str],
                    bundle_libraries: set[str]) -> str | None:
    """Return the finding kind for one import, or None when it is public."""
    if (allowlist_entry("import", symbol) in allowlist or is_compiler_abi_symbol(symbol)
            or library_is_internal(library, bundle_libraries)):
        return None
    return classify_sdk_symbol(symbol, library, sdk)


def classify_sdk_symbol(symbol: str, library: str, sdk: SdkIndex) -> str | None:
    """Finding kind for a symbol looked up in the system libraries, or None when it is public."""
    if symbol not in sdk.exports:
        return "not-in-sdk"
    if is_swift_symbol(symbol) or library.startswith(HEADERLESS_LIBRARY_PREFIXES):
        return None
    if not any(name in sdk.header_identifiers for name in header_name_candidates(symbol)):
        return "not-in-headers"
    return None


def parse_objc_metadata(text: str) -> tuple[list[str], set[str]]:
    """Selector references and protocol methods in `llvm-objdump --macho --objc-meta-data` output.

    References keep one entry per `__objc_selrefs` slot so the caller can check
    the count. In the protocol list, protocol and property names also print
    `name` lines, but only methods follow theirs with a `types` line.
    """
    references: list[str] = []
    protocol_methods: set[str] = set()
    section = ""
    pending = None
    for line in text.splitlines():
        header = OBJDUMP_SECTION.match(line)
        if header:
            section, pending = header["section"], None
        elif section == "__objc_selrefs":
            reference = OBJDUMP_SELECTOR_REFERENCE.match(line)
            if reference:
                references.append(reference["selector"])
        elif section == "__objc_protolist":
            if pending and OBJDUMP_METHOD_TYPES.match(line):
                protocol_methods.add(pending)
            method = OBJDUMP_METHOD_NAME.match(line)
            pending = method["selector"] if method else None
    return references, protocol_methods


def selector_reference_slots(segments: str) -> int:
    """Slots in the `__objc_selrefs` sections that `dyld_info -segments` lists, all architectures."""
    sizes = (int(match["size"]) for match in map(DYLD_SELREFS_SIZE.match, segments.splitlines()) if match)
    return sum(sizes) // POINTER_SIZE


def objc_container(header: re.Match[str], selectors: set[str]) -> ObjcContainer:
    superclass = header["superclass"]
    return ObjcContainer(header["owner"], header["category"],
                         None if superclass in (None, NO_SUPERCLASS) else superclass, frozenset(selectors))


def parse_dyld_objc(text: str) -> list[ObjcContainer]:
    """Classes and categories with their methods from `dyld_info -objc` output."""
    containers: list[ObjcContainer] = []
    header: re.Match[str] | None = None
    selectors: set[str] = set()
    for line in text.splitlines():
        method = DYLD_METHOD.match(line)
        if method:
            selectors.add(method["selector"])
            continue
        if header:
            containers.append(objc_container(header, selectors))
        header, selectors = DYLD_CONTAINER.match(line), set()
    if header:
        containers.append(objc_container(header, selectors))
    return containers


def parse_dlsyms(text: str) -> set[str]:
    return {match["symbol"] for match in map(DLSYM_LINE.match, text.splitlines()) if match}


def parse_exports(text: str) -> set[str]:
    return {match["symbol"] for match in map(EXPORT_LINE.match, text.splitlines()) if match}


def is_compiler_selector(selector: str) -> bool:
    return selector in COMPILER_SELECTORS or selector.startswith(COMPILER_SELECTOR_PREFIXES)


def is_declared_selector(selector: str, sdk: SdkIndex) -> bool:
    return selector in sdk.selectors or is_compiler_selector(selector)


def classify_selector(selector: str, sdk: SdkIndex, allowlist: frozenset[str],
                      bundle_methods: frozenset[str]) -> str | None:
    """Return the finding kind for one selector reference, or None when it is public."""
    if allowlist_entry("selector", selector) in allowlist or is_declared_selector(selector, sdk):
        return None
    if selector.startswith("_"):
        return "private-selector"
    if selector not in bundle_methods:
        return "undeclared-selector"
    return None


def classify_dlsym(name: str, sdk: SdkIndex, allowlist: frozenset[str],
                   bundle_exports: frozenset[str]) -> str | None:
    """Return the finding kind for a literal `dlsym` name, or None when it is public."""
    symbol = f"_{name}"
    if (allowlist_entry("dlsym", name) in allowlist or symbol in bundle_exports
            or is_compiler_abi_symbol(symbol)):
        return None
    return classify_sdk_symbol(symbol, "", sdk)


def bundle_classes(containers: Iterable[ObjcContainer]) -> dict[str, str | None]:
    """Superclass of every class the bundle defines (None for a root class)."""
    return {container.owner: container.superclass for container in containers if container.category is None}


def sdk_ancestor(owner: str, classes: dict[str, str | None]) -> str | None:
    """First class outside the bundle on the superclass chain, or None for a bundle root class."""
    seen: set[str] = set()
    current: str | None = owner
    while current in classes and current not in seen:
        seen.add(current)
        current = classes[current]
    return current


def definition_finding_kind(container: ObjcContainer, selector: str, sdk: SdkIndex,
                            classes: dict[str, str | None]) -> str | None:
    """Finding kind for a method the bundle defines on or under an SDK class, or None."""
    if is_declared_selector(selector, sdk):
        return None
    if container.owner not in classes:
        return "sdk-category-method"
    return "private-override" if selector.startswith("_") else None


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


def run_tool(command: list[str]) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(command, capture_output=True, text=True, check=False)
    except FileNotFoundError as error:
        raise ScanError(f"{command[0]} is not installed: {error}") from error


def check_tools() -> None:
    """Fail with a clear message when the selected Xcode lacks a mode the scan uses."""
    usage = run_tool(["xcrun", "dyld_info"])
    text = usage.stdout + usage.stderr
    missing = [mode for mode in DYLD_INFO_MODES
               if not re.search(rf"^\s+{re.escape(mode)}\s", text, re.MULTILINE)]
    if missing:
        raise ScanError(f"xcrun dyld_info does not support {' '.join(missing)}; "
                        f"select a newer Xcode with xcode-select. dyld_info said: {text.strip()[:200]}")
    objdump = run_tool(["xcrun", "llvm-objdump", "--help"])
    if "--objc-meta-data" not in objdump.stdout:
        raise ScanError("xcrun llvm-objdump does not support --objc-meta-data; select a newer Xcode "
                        f"with xcode-select. llvm-objdump said: {(objdump.stdout + objdump.stderr).strip()[:200]}")


def run_dyld_info(mode: str, binary: Path) -> str:
    result = run_tool(["xcrun", "dyld_info", mode, str(binary)])
    if result.returncode != 0:
        raise ScanError(f"dyld_info {mode} failed for {binary}: {result.stderr.strip()}")
    return result.stdout


def run_objc_metadata_dump(binary: Path) -> str:
    """`llvm-objdump --objc-meta-data` for every architecture.

    otool reads a path that ends in `Name (Alerts)` as an archive member, so the
    scan cannot use `otool -ov`.
    """
    result = run_tool(["xcrun", "llvm-objdump", "--macho", "--arch=all", "--objc-meta-data", str(binary)])
    if result.returncode != 0:
        raise ScanError(f"llvm-objdump failed for {binary}: {result.stderr.strip()}")
    return result.stdout


def read_objc_metadata(binary: Path) -> tuple[list[str], set[str]]:
    """Selector references and protocol methods; fails when the parse misses a reference."""
    references, protocol_methods = parse_objc_metadata(run_objc_metadata_dump(binary))
    slots = selector_reference_slots(run_dyld_info("-segments", binary))
    if len(references) != slots:
        raise ScanError(f"{binary}: __objc_selrefs holds {slots} selector references but the "
                        f"llvm-objdump output parsed to {len(references)}; the parser no longer "
                        "matches the tool's output format")
    return references, protocol_methods


def read_runtime_names(binary: Path) -> RuntimeNames:
    references, protocol_methods = read_objc_metadata(binary)
    return RuntimeNames(frozenset(references), frozenset(protocol_methods),
                        tuple(parse_dyld_objc(run_dyld_info("-objc", binary))),
                        frozenset(parse_dlsyms(run_dyld_info("-dlsyms", binary))),
                        frozenset(parse_exports(run_dyld_info("-exports", binary))))


def scan_definitions(name: str, containers: Iterable[ObjcContainer], sdk: SdkIndex,
                     allowlist: frozenset[str], classes: dict[str, str | None]) -> list[Finding]:
    """Methods one binary adds to an SDK class or overrides under one."""
    findings = []
    for container in containers:
        ancestor = sdk_ancestor(container.owner, classes)
        if ancestor is None or ancestor in SWIFT_ROOT_CLASSES:
            continue
        for selector in container.selectors:
            kind = definition_finding_kind(container, selector, sdk, classes)
            if kind and allowlist_entry(DEFINITION_ALLOWLIST_KINDS[kind],
                                        f"{ancestor} {selector}") not in allowlist:
                findings.append(Finding(name, kind, ancestor, selector))
    return findings


def scan_runtime_names(name: str, names: RuntimeNames, sdk: SdkIndex, allowlist: frozenset[str],
                       bundle_methods: frozenset[str], bundle_exports: frozenset[str]) -> list[Finding]:
    """Selector references and dlsym lookups of one binary."""
    findings = []
    for selector in names.selectors:
        kind = classify_selector(selector, sdk, allowlist, bundle_methods)
        if kind:
            findings.append(Finding(name, kind, "objc", selector))
    for symbol in names.dlsyms:
        kind = classify_dlsym(symbol, sdk, allowlist, bundle_exports)
        if kind:
            findings.append(Finding(name, kind, "dlsym", symbol))
    return findings


def scan_binary(binary: Path, bundle: Path, sdk: SdkIndex, allowlist: frozenset[str],
                bundle_libraries: set[str]) -> list[Finding]:
    """Import table and load command findings for one Mach-O file."""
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


def scan_bundle(bundle: Path, sdk: SdkIndex,
                allowlist: frozenset[str]) -> tuple[list[Path], list[Finding]]:
    binaries = find_machos(bundle)
    bundle_libraries = {library_stem(path) for path in binaries}
    runtime_names = {binary: read_runtime_names(binary) for binary in binaries}
    bundle_methods = frozenset().union(*(names.methods for names in runtime_names.values()))
    bundle_exports = frozenset().union(*(names.exports for names in runtime_names.values()))
    classes = bundle_classes(container for names in runtime_names.values() for container in names.containers)
    findings: list[Finding] = []
    for binary in binaries:
        name = str(binary.relative_to(bundle))
        names = runtime_names[binary]
        findings += scan_binary(binary, bundle, sdk, allowlist, bundle_libraries)
        findings += scan_runtime_names(name, names, sdk, allowlist, bundle_methods, bundle_exports)
        findings += scan_definitions(name, names.containers, sdk, allowlist, classes)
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
    parser.add_argument("--allowlist", type=Path,
                        help="file of known findings, one kind:name entry per line")
    parser.add_argument("--json", type=Path, dest="json_output", help="also write findings as JSON")
    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    args = parse_arguments(argv)
    if not args.bundle.is_dir():
        print(f"error: not a directory: {args.bundle}", file=sys.stderr)
        return 2
    try:
        allowlist = load_allowlist(args.allowlist)
        check_tools()
        sdk = load_sdk_index(args.sdk or default_sdk_path())
        binaries, findings = scan_bundle(args.bundle, sdk, allowlist)
    except ScanError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    if args.json_output:
        args.json_output.write_text(json.dumps([f.__dict__ for f in findings], indent=2) + "\n")
    print(f"scanned {len(binaries)} Mach-O files")
    if findings:
        report = format_findings(findings)
        print(report)
        print(f"FAIL: {len(report.splitlines())} distinct private API findings", file=sys.stderr)
        return 1
    print("OK: no private API imports, selectors or methods found")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
