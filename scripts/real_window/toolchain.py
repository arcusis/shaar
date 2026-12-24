# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Inspect a macOS app bundle and runner to record build and toolchain details."""

from __future__ import annotations

import json
from pathlib import Path
import plistlib
import re
import subprocess


UNKNOWN = "unknown"
KEY_LIBS = ("AppKit", "SwiftUI", "Foundation", "libSystem")


def engine_tag(pin: Path) -> str:
    """The engine release that a pin.json names. The app carries the one it was built with."""
    try:
        return str(json.loads(pin.read_text(encoding="utf-8"))["releaseTag"])
    except (OSError, ValueError, KeyError, TypeError):
        return UNKNOWN


def engine_number(tag: str) -> int | None:
    """70 for engine-157.0.8103.51-shaar.70. A test build has two more digits: 7150 belongs to engine 71."""
    found = re.search(r"-shaar\.(\d+)$", tag)
    if not found:
        return None
    number = int(found[1])
    return number // 100 if number >= 1000 else number


def tested_engine(build: dict | None) -> int | None:
    """The engine number of a build that inspect_bundle described. None when it is not known."""
    return engine_number(((build or {}).get("toolchain") or {}).get("engine", ""))


def _run(command: list[str]) -> tuple[int, str, str]:
    try:
        done = subprocess.run(command, capture_output=True, text=True, timeout=30)
        return done.returncode, done.stdout, done.stderr
    except (OSError, subprocess.SubprocessError):
        return 1, "", ""


def parse_vtool(output: str) -> dict[str, str]:
    """Parse `vtool -show-build` output for minos, sdk, and LD linker version."""
    result = {"minos": UNKNOWN, "sdk": UNKNOWN, "linker": UNKNOWN}
    in_ld = False
    for raw in output.splitlines():
        line = raw.strip()
        if line.startswith("minos "):
            result["minos"] = line.split(None, 1)[1].strip()
        elif line.startswith("sdk "):
            result["sdk"] = line.split(None, 1)[1].strip()
        elif line.startswith("tool "):
            in_ld = line.split(None, 1)[1].strip() == "LD"
        elif in_ld and line.startswith("version "):
            result["linker"] = line.split(None, 1)[1].strip()
            in_ld = False
    return result


def parse_otool_build(output: str) -> dict[str, str]:
    """Parse `otool -l` output for LC_BUILD_VERSION minos, sdk, and LD (tool 3) version."""
    result = {"minos": UNKNOWN, "sdk": UNKNOWN, "linker": UNKNOWN}
    in_build = False
    in_ld = False
    for raw in output.splitlines():
        line = raw.strip()
        if line.startswith("cmd "):
            in_build = line == "cmd LC_BUILD_VERSION"
            in_ld = False
            continue
        if not in_build:
            continue
        if line.startswith("minos "):
            result["minos"] = line.split(None, 1)[1].strip()
        elif line.startswith("sdk "):
            result["sdk"] = line.split(None, 1)[1].strip()
        elif line.startswith("tool "):
            in_ld = line.split(None, 1)[1].strip() in ("3", "LD")
        elif in_ld and line.startswith("version "):
            result["linker"] = line.split(None, 1)[1].strip()
            in_ld = False
    return result


def parse_otool_libs(output: str) -> dict[str, str]:
    """Parse `otool -L` output for current versions of key macOS system libraries."""
    result = {name: UNKNOWN for name in KEY_LIBS}
    patterns = {
        "AppKit": re.compile(r"/AppKit\s+\(.*?current version ([^,)]+)"),
        "SwiftUI": re.compile(r"/SwiftUI\s+\(.*?current version ([^,)]+)"),
        "Foundation": re.compile(r"/Foundation\s+\(.*?current version ([^,)]+)"),
        "libSystem": re.compile(r"/libSystem(?:\.B)?\.dylib\s+\(.*?current version ([^,)]+)"),
    }
    for line in output.splitlines():
        for name, pattern in patterns.items():
            if result[name] == UNKNOWN and (match := pattern.search(line)):
                result[name] = match.group(1).strip()
    return result


def parse_uuid(output: str) -> str:
    """Parse `otool -l` output for LC_UUID. The linker sets it, and signing again does not change it."""
    match = re.search(r"^\s*uuid ([0-9A-F-]{36})$", output, re.MULTILINE)
    return match[1] if match else UNKNOWN


def binary_uuid(binary: Path) -> str:
    """`-m`, because otool otherwise takes the brackets in a helper's name for the member of an archive."""
    code, output, _ = _run(["otool", "-m", "-l", str(binary)])
    return parse_uuid(output) if code == 0 else UNKNOWN


def parse_codesign(output: str) -> str:
    """Parse `codesign -dvv` stderr output for signing authority or adhoc status."""
    for raw in output.splitlines():
        line = raw.strip()
        if line.startswith("Authority="):
            return line.split("=", 1)[1].strip() or UNKNOWN
    for raw in output.splitlines():
        line = raw.strip()
        if line.startswith("Signature="):
            return line.split("=", 1)[1].strip() or UNKNOWN
    return UNKNOWN


def executable_path(app: Path) -> Path:
    """Resolve the main Mach-O executable inside an app bundle."""
    plist_path = app / "Contents/Info.plist"
    if plist_path.is_file():
        try:
            info = plistlib.loads(plist_path.read_bytes())
            if name := info.get("CFBundleExecutable"):
                candidate = app / "Contents/MacOS" / str(name)
                if candidate.is_file():
                    return candidate
        except Exception:
            pass
    for fallback in ("ArcusisBrowser", "Shaar"):
        candidate = app / "Contents/MacOS" / fallback
        if candidate.is_file():
            return candidate
    return app / "Contents/MacOS/Shaar"


def inspect_helper_plists(app: Path) -> dict[str, str]:
    """Read DTXcodeBuild and DTSDKBuild from embedded Chromium framework or helper Info.plists."""
    result = {"dt_xcode_build": UNKNOWN, "dt_sdk_build": UNKNOWN}
    frameworks = app / "Contents/Frameworks"
    if not frameworks.is_dir():
        return result
    candidates: list[Path] = [
        frameworks / "Chromium Framework.framework/Versions/Current/Resources/Info.plist",
    ]
    candidates.extend(sorted(frameworks.glob("Chromium Framework.framework/Versions/*/Resources/Info.plist")))
    candidates.extend(sorted(frameworks.glob("*.app/Contents/Info.plist")))
    candidates.extend(sorted(frameworks.glob("Chromium Framework.framework/Versions/*/Helpers/*.app/Contents/Info.plist")))
    for path in candidates:
        if not path.is_file():
            continue
        try:
            info = plistlib.loads(path.read_bytes())
        except Exception:
            continue
        if result["dt_xcode_build"] == UNKNOWN and info.get("DTXcodeBuild"):
            result["dt_xcode_build"] = str(info["DTXcodeBuild"])
        if result["dt_sdk_build"] == UNKNOWN and info.get("DTSDKBuild"):
            result["dt_sdk_build"] = str(info["DTSDKBuild"])
        if UNKNOWN not in result.values():
            break
    return result


def runner_os() -> dict[str, str]:
    """Read the runner macOS product and build versions via sw_vers."""
    rc_ver, out_ver, _ = _run(["sw_vers", "-productVersion"])
    rc_bld, out_bld, _ = _run(["sw_vers", "-buildVersion"])
    return {
        "runner_macos": out_ver.strip() if rc_ver == 0 and out_ver.strip() else UNKNOWN,
        "runner_macos_build": out_bld.strip() if rc_bld == 0 and out_bld.strip() else UNKNOWN,
    }


def inspect_bundle(app: Path) -> dict:
    """Collect Mach-O build metadata, linked libraries, helper plist versions, signing, and runner OS."""
    binary = executable_path(app)
    rc_vtool, out_vtool, _ = _run(["vtool", "-show-build", str(binary)])
    build_info = parse_vtool(out_vtool) if rc_vtool == 0 else {"minos": UNKNOWN, "sdk": UNKNOWN, "linker": UNKNOWN}
    if all(value == UNKNOWN for value in build_info.values()):
        rc_otool, out_otool, _ = _run(["otool", "-l", str(binary)])
        if rc_otool == 0:
            build_info = parse_otool_build(out_otool)

    rc_libs, out_libs, _ = _run(["otool", "-L", str(binary)])
    libs = parse_otool_libs(out_libs) if rc_libs == 0 else {name: UNKNOWN for name in KEY_LIBS}

    rc_sign, out_sign, err_sign = _run(["codesign", "-dvv", str(app)])
    signing = parse_codesign(err_sign or out_sign) if rc_sign == 0 else UNKNOWN

    engine = app / "Contents/Frameworks/Chromium Framework.framework/Versions/Current/Chromium Framework"

    helpers = inspect_helper_plists(app)
    host = runner_os()
    return {
        "minos": build_info["minos"],
        "sdk": build_info["sdk"],
        "linker": build_info["linker"],
        "libs": libs,
        "dt_xcode_build": helpers["dt_xcode_build"],
        "dt_sdk_build": helpers["dt_sdk_build"],
        "engine_uuid": binary_uuid(engine),
        "signing": signing,
        "engine": engine_tag(app / "Contents/Resources/ChromiumEngine/pin.json"),
        "runner_macos": host["runner_macos"],
        "runner_macos_build": host["runner_macos_build"],
    }


def format_toolchain_lines(build: dict | None) -> list[tuple[str, str]]:
    """Format build and toolchain metadata into compact (Field, Value) rows for Markdown tables."""
    if not isinstance(build, dict):
        return [("Status", UNKNOWN)]
    install = build.get("install") if isinstance(build.get("install"), dict) else {}
    tc = build.get("toolchain") if isinstance(build.get("toolchain"), dict) else {}
    libs = tc.get("libs") if isinstance(tc.get("libs"), dict) else {}

    source = install.get("source") or UNKNOWN
    version = build.get("version") or UNKNOWN
    number = build.get("number")
    version_text = f"{version} ({number})" if number else str(version)

    runner_ver = tc.get("runner_macos", UNKNOWN)
    runner_bld = tc.get("runner_macos_build", UNKNOWN)
    runner_text = f"{runner_ver} ({runner_bld})" if runner_bld != UNKNOWN else str(runner_ver)

    target_text = f"minos {tc.get('minos', UNKNOWN)}, sdk {tc.get('sdk', UNKNOWN)}, ld {tc.get('linker', UNKNOWN)}"
    libs_text = ", ".join(f"{name} {libs.get(name, UNKNOWN)}" for name in KEY_LIBS)
    helper_text = f"DTXcodeBuild {tc.get('dt_xcode_build', UNKNOWN)}, DTSDKBuild {tc.get('dt_sdk_build', UNKNOWN)}"

    rows: list[tuple[str, str]] = [
        ("Source", str(source)),
        ("Version", version_text),
        ("Engine", str(tc.get("engine", UNKNOWN))),
        ("Runner macOS", runner_text),
        ("Build target", target_text),
        ("Linked frameworks", libs_text),
        ("Helper Xcode / SDK", helper_text),
    ]
    metadata = install.get("metadata")
    if isinstance(metadata, dict) and metadata:
        parts = [f"{key}={value}" for key, value in metadata.items() if value]
        if parts:
            rows.append(("CI metadata", ", ".join(parts)))
    rows.append(("Signing", str(tc.get("signing", UNKNOWN))))
    return rows
