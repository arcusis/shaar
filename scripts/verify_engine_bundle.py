#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Verify local engine bundle integrity without changing bundle or trust state."""

from __future__ import annotations

import argparse
from functools import partial
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import runpy
import selectors
import stat
import subprocess
import sys
import tempfile
import time
from typing import Any

SCHEMA_VERSION = 1
SCRIPT_REPO = Path(__file__).resolve().parents[1]
SYSTEM_DIRECTORY_SYMLINKS = {
    Path("/var"): Path("/private/var"),
    Path("/tmp"): Path("/private/tmp"),
}
MAX_PIN_BYTES = 64 * 1024
MAX_METADATA_BYTES = 8 * 1024 * 1024
MAX_TOOL_OUTPUT = 32 * 1024
TOOL_TIMEOUT_SECONDS = 30
TOOL_ENV = {"PATH": "/usr/bin:/bin", "LANG": "C", "LC_ALL": "C"}
PIN_KEYS = {"schemaVersion", "sourceKind", "releaseTag", "asset", "sha256"}
HEX64 = re.compile(r"^[0-9a-f]{64}$")
APP_ID = "com.arcusis.browser"
APP_EXECUTABLE = "ArcusisBrowser"
CLI_ID = "com.arcusis.browser.cli"
CLI_EXECUTABLE = "shaar"
FRAMEWORK_ID = "com.arcusis.shaar.framework"
LOCAL_NETWORK_USAGE_DESCRIPTIONS = {
    "en": (
        "Allow Shaar to connect to devices and services on your local network, "
        "such as printers and local web servers."
    ),
    "he": (
        "לאפשר ל-Shaar להתחבר להתקנים ולשירותים ברשת המקומית, "
        "כמו מדפסות ושרתי אינטרנט מקומיים."
    ),
}
LOCAL_NETWORK_USAGE_DESCRIPTION = LOCAL_NETWORK_USAGE_DESCRIPTIONS["en"]
SHAAR_ICON = SCRIPT_REPO / "Resources/Branding/Shaar.icns"
HELPER_PREFIXES = ("Shaar Helper", "Chromium Helper")
HELPERS = {
    "Shaar Helper.app": ("com.arcusis.shaar.helper", "Shaar Helper"),
    "Shaar Helper (GPU).app": ("com.arcusis.shaar.helper.gpu", "Shaar Helper (GPU)"),
    "Shaar Helper (Renderer).app": ("com.arcusis.shaar.helper.renderer", "Shaar Helper (Renderer)"),
    "Shaar Helper (Alerts).app": ("com.arcusis.shaar.helper.alerts", "Shaar Helper (Alerts)"),
    "Shaar Helper (Aperitif).app": ("com.arcusis.shaar.helper.aperitif", "Shaar Helper (Aperitif)"),
    "Shaar Helper (Aperitif GPU).app": ("com.arcusis.shaar.helper.aperitif.gpu", "Shaar Helper (Aperitif GPU)"),
    "Shaar Helper (Aperitif Renderer).app": ("com.arcusis.shaar.helper.aperitif.renderer", "Shaar Helper (Aperitif Renderer)"),
    "Shaar Helper (Aperitif Alerts).app": ("com.arcusis.shaar.helper.aperitif.alerts", "Shaar Helper (Aperitif Alerts)"),
}
# bundle-app.sh gives only these notification services the product name and app.icns.
# The normal helper name/icon contract remains strict for every other bundle.
ALERT_SERVICE_HELPERS = {
    "Shaar Helper (Alerts).app": "com.arcusis.shaar.helper.alerts",
    "Shaar Helper (Aperitif Alerts).app": "com.arcusis.shaar.helper.aperitif.alerts",
}
# Undocumented Apple Info.plist key read by usernoted for modern UNUserNotificationCenter
# clients; applied ONLY to the two Alerts helpers so persistent web notifications stay on screen (#4627).
ALERT_NOTIFICATION_CENTER_SETTINGS = {
    "UNDefaultSettings": {
        "UNSettingAlerts": True,
        "UNSettingBadges": True,
        "UNSettingSounds": True,
        "UNSettingNotificationCenter": True,
        "UNSettingLockScreen": True,
        "UNSettingModalAlertStyle": True,
    },
}
PLAIN_APERITIF_HELPERS = {
    "Chromium Helper (Aperitif).app",
    "Shaar Helper (Aperitif).app",
}


def _helpers_for_prefix(prefix: str) -> tuple[dict[str, tuple[str, str]], dict[str, str]]:
    if prefix == "Shaar Helper":
        return HELPERS, ALERT_SERVICE_HELPERS
    helpers = {
        name.replace("Shaar Helper", prefix, 1): (
            identifier,
            executable.replace("Shaar Helper", prefix, 1),
        )
        for name, (identifier, executable) in HELPERS.items()
    }
    alerts = {
        name.replace("Shaar Helper", prefix, 1): identifier
        for name, identifier in ALERT_SERVICE_HELPERS.items()
    }
    return helpers, alerts


def _helper_display_name(name: str) -> str:
    if name in PLAIN_APERITIF_HELPERS:
        return "Shaar Helper"
    return name.removesuffix(".app").replace("Chromium", "Shaar", 1)
STANDALONE_HELPERS = ("app_mode_loader", "chrome_crashpad_handler", "web_app_shortcut_copier")
COCOA_NOTICES = ("cocoa-display-LICENSE", "cocoa-display-NOTICE")
# mac-arm64 component authenticated by stage-widevine-cdm.py's pinned Google
# CRX3 key. Re-audit the complete file set for any component update.
WIDEVINE_VERSION = "4.10.3112.0"
WIDEVINE_LIBRARY = "_platform_specific/mac_arm64/libwidevinecdm.dylib"
WIDEVINE_HASHES = {
    "LICENSE": "20de375707692099b3132084695377ce5fec0aec05813dedcce094b8eda44386",
    "manifest.json": "693df3e4c5b65c146b73a5d5aa2d70dece0f9afd7100e30e3fc338561bb3d609",
    "_metadata/verified_contents.json": "37dd5d4807aa5ec886435e6844faf7a09a54a406bf63410abac083f482fd1476",
    WIDEVINE_LIBRARY: "e1e9f6b0c77f4251542a2f49dda419c85eda88c5d9ef2721d5d594dc195a6e5f",
    WIDEVINE_LIBRARY + ".sig": "9dab250626861166790d0b3ba36817c8839dd9056814de3da9bab600abac4cf5",
}
# Standard macOS CodeResources rules for the pinned framework and its helpers.
# Compare the serialized plist to distinguish e.g. optional=true from weight=1.
LOCALIZATION_RULES = {
    r"^Resources/.*\.lproj/": {"optional": True, "weight": 1000.0},
    r"^Resources/.*\.lproj/locversion.plist$": {"omit": True, "weight": 1100.0},
    r"^Resources/Base\.lproj/": {"weight": 1010.0},
}
SEAL_RULES = {"^Resources/": True, "^version.plist$": True, **LOCALIZATION_RULES}
SEAL_RULES2 = {
    **LOCALIZATION_RULES,
    r".*\.dSYM($|/)": {"weight": 11.0},
    r"^(.*/)?\.DS_Store$": {"omit": True, "weight": 2000.0},
    "^(Frameworks|SharedFrameworks|PlugIns|Plug-ins|XPCServices|Helpers|MacOS|Library/(Automator|Spotlight|LoginItems))/":
        {"nested": True, "weight": 10.0},
    "^.*": True,
    r"^Info\.plist$": {"omit": True, "weight": 20.0},
    "^PkgInfo$": {"omit": True, "weight": 20.0},
    "^Resources/": {"weight": 20.0},
    "^[^/]+$": {"nested": True, "weight": 10.0},
    r"^embedded\.provisionprofile$": {"weight": 20.0},
    r"^version\.plist$": {"weight": 20.0},
}


class VerifyError(Exception):
    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


def _read_regular(path: Path, limit: int, owner: int | None = None) -> bytes:
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except OSError as error:
        raise VerifyError("input_unavailable_or_unsafe") from error
    try:
        before = os.fstat(fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size > limit:
            raise VerifyError("input_not_supported")
        if owner is not None and before.st_uid != owner:
            raise VerifyError("bundle_input_not_user_owned")
        with os.fdopen(fd, "rb", closefd=False) as stream:
            data = stream.read(limit + 1)
        after = os.fstat(fd)
        if len(data) > limit:
            raise VerifyError("input_exceeds_size_limit")
        if (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns) != (
            after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns
        ) or len(data) != before.st_size:
            raise VerifyError("input_changed_during_read")
        return data
    finally:
        os.close(fd)


def _hash_regular(path: Path, limit: int, owner: int | None = None) -> str:
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except OSError as error:
        raise VerifyError("input_unavailable_or_unsafe") from error
    digest = hashlib.sha256()
    try:
        before = os.fstat(fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size > limit:
            raise VerifyError("input_not_supported")
        if owner is not None and before.st_uid != owner:
            raise VerifyError("bundle_input_not_user_owned")
        size = 0
        with os.fdopen(fd, "rb", closefd=False) as stream:
            while block := stream.read(1024 * 1024):
                size += len(block)
                if size > limit:
                    raise VerifyError("input_exceeds_size_limit")
                digest.update(block)
        after = os.fstat(fd)
        if (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns) != (
            after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns
        ) or size != before.st_size:
            raise VerifyError("input_changed_during_read")
        return digest.hexdigest()
    finally:
        os.close(fd)


def _check_regular(path: Path, limit: int, owner: int | None = None) -> None:
    try:
        info = path.lstat()
    except OSError as error:
        raise VerifyError("input_unavailable_or_unsafe") from error
    if not stat.S_ISREG(info.st_mode) or info.st_size > limit:
        raise VerifyError("input_not_supported")
    if owner is not None and info.st_uid != owner:
        raise VerifyError("bundle_input_not_user_owned")


def _check_dir(path: Path, owner: int) -> None:
    try:
        info = path.lstat()
    except OSError as error:
        raise VerifyError("bundle_structure_invalid") from error
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != owner:
        raise VerifyError("bundle_structure_invalid")


def _stop_process(process: subprocess.Popen) -> None:
    if process.poll() is None:
        try:
            process.kill()
        except OSError:
            pass
    process.wait()


def _load_pin(repo: Path) -> tuple[dict[str, str], bytes]:
    raw = _read_regular(repo / "ThirdParty/ChromiumEngine/pin.json", MAX_PIN_BYTES)
    try:
        pin = json.loads(raw.decode("utf-8"))
    except (UnicodeError, json.JSONDecodeError) as error:
        raise VerifyError("pin_malformed") from error
    if not isinstance(pin, dict) or set(pin) != PIN_KEYS or pin.get("schemaVersion") != 1 or pin.get("sourceKind") != "shaar":
        raise VerifyError("pin_schema_invalid")
    if not isinstance(pin["sha256"], str) or not HEX64.fullmatch(pin["sha256"]):
        raise VerifyError("pin_digest_invalid")
    tag = pin["releaseTag"]
    asset = pin["asset"]
    if (not isinstance(tag, str) or not isinstance(asset, str)
            or not re.fullmatch(r"engine-[1-9][0-9]*\.0\.[1-9][0-9]*\.[1-9][0-9]*-shaar\.[1-9][0-9]*", tag)
            or asset != f"ShaarEngine-{tag.removeprefix('engine-')}.tar.xz"):
        raise VerifyError("pin_version_invalid")
    return pin, raw


def _load_payload_module(repo: Path):
    module_path = repo / "scripts/engine_payload.py"
    spec = importlib.util.spec_from_file_location("_engine_payload_for_verifier", module_path)
    if spec is None or spec.loader is None:
        raise VerifyError("payload_helper_unavailable")
    module = importlib.util.module_from_spec(spec)
    try:
        sys.modules[spec.name] = module
        spec.loader.exec_module(module)
    except (OSError, ImportError, SyntaxError) as error:
        raise VerifyError("payload_helper_unavailable") from error
    return module


def _bounded_run(argv: list[str]) -> tuple[int, bytes]:
    try:
        process = subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   env=TOOL_ENV, shell=False, close_fds=True)
    except OSError as error:
        raise VerifyError("codesign_unavailable") from error
    assert process.stdout is not None and process.stderr is not None
    selector = selectors.DefaultSelector()
    output = bytearray()
    try:
        for stream in (process.stdout, process.stderr):
            os.set_blocking(stream.fileno(), False)
            selector.register(stream, selectors.EVENT_READ)
        deadline = time.monotonic() + TOOL_TIMEOUT_SECONDS
        while selector.get_map():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                _stop_process(process)
                raise VerifyError("codesign_timeout")
            for key, _ in selector.select(min(remaining, 0.25)):
                chunk = os.read(key.fileobj.fileno(), 4096)
                if not chunk:
                    selector.unregister(key.fileobj)
                    continue
                if len(output) + len(chunk) > MAX_TOOL_OUTPUT:
                    _stop_process(process)
                    raise VerifyError("codesign_output_exceeds_limit")
                output.extend(chunk)
        returncode = process.wait(timeout=max(0.01, deadline - time.monotonic()))
        return returncode, bytes(output)
    except subprocess.TimeoutExpired as error:
        _stop_process(process)
        raise VerifyError("codesign_timeout") from error
    finally:
        _stop_process(process)
        selector.close()
        process.stdout.close()
        process.stderr.close()


def _codesign(path: Path, operation: str, expected_identifier: str) -> dict[str, str]:
    if operation == "verify":
        argv = ["/usr/bin/codesign", "--verify", "--strict", "--deep", "--verbose=2", str(path)]
    elif operation == "display":
        argv = ["/usr/bin/codesign", "--display", "--verbose=4", "-r-", str(path)]
    else:
        raise VerifyError("internal_operation_invalid")
    status, raw = _bounded_run(argv)
    if status != 0:
        raise VerifyError("codesign_verification_failed" if operation == "verify" else "codesign_identity_failed")
    if operation == "verify":
        return {"verified": "true"}
    fields: dict[str, str] = {}
    authorities: list[str] = []
    try:
        lines = raw.decode("utf-8", "strict").splitlines()
    except UnicodeError as error:
        raise VerifyError("signature_data_unrecognized") from error
    for line in lines:
        if line.startswith("designated => "):
            if "designated" in fields:
                raise VerifyError("signature_data_contradictory")
            fields["designated"] = line.removeprefix("designated => ")
            continue
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        value = value.strip()
        if key == "Authority":
            authorities.append(value)
        elif key in {"Identifier", "TeamIdentifier", "Signature", "CDHash"}:
            if key in fields:
                raise VerifyError("signature_data_contradictory")
            fields[key] = value
    if fields.get("Identifier") != expected_identifier:
        raise VerifyError("signature_identifier_mismatch")
    team = fields.get("TeamIdentifier")
    cdhash = fields.get("CDHash", "").lower()
    if team is None or not re.fullmatch(r"[0-9a-f]{40}", cdhash):
        raise VerifyError("signature_data_unrecognized")
    signature = fields.get("Signature")
    if signature == "adhoc" and team == "not set" and not authorities:
        kind, signer = "adhoc", "adhoc"
    elif signature is None and team != "not set" and len(authorities) == 3:
        first = authorities[0]
        match = re.fullmatch(r"Developer ID Application: .+ \(([A-Z0-9]{10})\)", first)
        if (not match or match.group(1) != team or authorities[1:] !=
                ["Developer ID Certification Authority", "Apple Root CA"]):
            raise VerifyError("signature_data_unrecognized")
        if len(set(authorities)) != 3:
            raise VerifyError("signature_data_contradictory")
        kind = "developer_id"
        signer = hashlib.sha256((team + "\n" + "\n".join(authorities)).encode()).hexdigest()
    else:
        raise VerifyError("signature_data_unrecognized")
    return {"kind": kind, "signer": signer, "cdhash": cdhash, "designated": fields.get("designated", ""),
            "team": team, "authority": authorities[0] if authorities else ""}


def _contained_framework_links(framework: Path) -> None:
    expected = {
        "Chromium Framework": "Versions/Current/Chromium Framework",
        "Helpers": "Versions/Current/Helpers",
        "Libraries": "Versions/Current/Libraries",
        "Resources": "Versions/Current/Resources",
    }
    for name, target in expected.items():
        link = framework / name
        try:
            info = link.lstat()
        except OSError as error:
            raise VerifyError("framework_structure_invalid") from error
        if not stat.S_ISLNK(info.st_mode) or os.readlink(link) != target:
            raise VerifyError("framework_structure_invalid")
        resolved = link.resolve(strict=True)
        if not resolved.is_relative_to(framework.resolve(strict=True)):
            raise VerifyError("framework_link_escapes")
    current = framework / "Versions/Current"
    try:
        current_info = current.lstat()
        version = os.readlink(current)
    except OSError as error:
        raise VerifyError("framework_structure_invalid") from error
    if not stat.S_ISLNK(current_info.st_mode) or not re.fullmatch(r"[0-9]+(?:\.[0-9]+){2,3}", version):
        raise VerifyError("framework_structure_invalid")
    if not (framework / "Versions" / version).is_dir():
        raise VerifyError("framework_structure_invalid")


def _check_bundle_tree(app: Path, framework: Path, owner: int) -> None:
    app_root = app.resolve(strict=True)
    for parent, directories, files in os.walk(app, followlinks=False):
        for name in directories + files:
            path = Path(parent) / name
            try:
                info = path.lstat()
            except OSError as error:
                raise VerifyError("bundle_structure_invalid") from error
            if info.st_uid != owner:
                raise VerifyError("bundle_input_not_user_owned")
            if stat.S_ISLNK(info.st_mode):
                try:
                    path.resolve(strict=True).relative_to(app_root)
                except (OSError, ValueError) as error:
                    raise VerifyError("bundle_link_escapes") from error
            elif not (stat.S_ISDIR(info.st_mode) or stat.S_ISREG(info.st_mode)):
                raise VerifyError("bundle_input_not_regular")


def _contains_bytes(path: Path, needle: bytes) -> bool:
    overlap = b""
    with path.open("rb") as stream:
        while block := stream.read(1024 * 1024):
            data = overlap + block
            if needle in data:
                return True
            overlap = data[-(len(needle) - 1):]
    return False


def _check_runtime_bundle_names(binary: Path, versioned: Path) -> str:
    if not all(_contains_bytes(binary, name) for name in (
        b"Chromium Framework.framework",
        b"Chromium Framework",
    )):
        raise VerifyError("runtime_bundle_name_mismatch")
    matched_prefixes = [
        prefix for prefix in HELPER_PREFIXES
        if _contains_bytes(
            binary,
            f"{prefix}.app/Contents/MacOS/{prefix}".encode("ascii"),
        )
    ]
    if len(matched_prefixes) != 1:
        raise VerifyError("runtime_bundle_name_mismatch")
    helper_prefix = matched_prefixes[0]
    framework_binary = versioned / "Chromium Framework"
    helper_binary = versioned / f"Helpers/{helper_prefix}.app/Contents/MacOS/{helper_prefix}"
    if not framework_binary.is_file() or not helper_binary.is_file():
        raise VerifyError("runtime_bundle_artifact_missing")
    if not _contains_bytes(helper_binary, b"../../../../Chromium Framework"):
        raise VerifyError("runtime_helper_framework_name_mismatch")
    return helper_prefix


def _bundle_metadata(app: Path) -> tuple[Path, Path, list[tuple[Path, str]], str]:
    owner = os.getuid()
    try:
        app_info = app.lstat()
    except OSError as error:
        raise VerifyError("bundle_unavailable") from error
    if not stat.S_ISDIR(app_info.st_mode) or app_info.st_uid != owner:
        raise VerifyError("bundle_not_user_owned")
    contents = app / "Contents"
    _check_dir(contents, owner)
    _check_dir(contents / "MacOS", owner)
    _check_dir(contents / "Resources", owner)
    plist_path = contents / "Info.plist"
    plist_raw = _read_regular(plist_path, MAX_METADATA_BYTES, owner)
    try:
        info = plistlib.loads(plist_raw)
    except (plistlib.InvalidFileException, ValueError) as error:
        raise VerifyError("bundle_plist_invalid") from error
    if info.get("CFBundleIdentifier") != APP_ID or info.get("CFBundleExecutable") != APP_EXECUTABLE:
        raise VerifyError("bundle_identity_mismatch")
    executable = contents / "MacOS" / APP_EXECUTABLE
    _check_regular(executable, 512 * 1024 * 1024, owner)
    framework = app / "Contents/Frameworks/Chromium Framework.framework"
    _check_dir(contents / "Frameworks", owner)
    framework_info = framework.lstat()
    if not stat.S_ISDIR(framework_info.st_mode) or framework_info.st_uid != owner:
        raise VerifyError("framework_structure_invalid")
    _contained_framework_links(framework)
    _check_bundle_tree(app, framework, owner)
    versioned = framework / "Versions" / os.readlink(framework / "Versions/Current")
    helper_prefix = _check_runtime_bundle_names(versioned / "Chromium Framework", versioned)
    expected_helpers, alert_service_helpers = _helpers_for_prefix(helper_prefix)
    framework_plist = _read_regular(versioned / "Resources/Info.plist", MAX_METADATA_BYTES, owner)
    try:
        engine_info = plistlib.loads(framework_plist)
    except (plistlib.InvalidFileException, ValueError) as error:
        raise VerifyError("framework_plist_invalid") from error
    if (engine_info.get("CFBundleIdentifier"), engine_info.get("CFBundleDisplayName")) != (
        FRAMEWORK_ID, "Shaar Engine"
    ):
        raise VerifyError("framework_identity_mismatch")
    helper_root = versioned / "Helpers"
    _check_dir(versioned, owner)
    _check_dir(helper_root, owner)
    helper_paths: list[tuple[Path, str]] = []
    actual = {p.name for p in helper_root.iterdir() if p.name.endswith(".app")}
    if actual != set(expected_helpers):
        raise VerifyError("helper_set_mismatch")
    for name, (identifier, executable_name) in sorted(expected_helpers.items()):
        helper = helper_root / name
        _check_dir(helper, owner)
        _check_dir(helper / "Contents", owner)
        _check_dir(helper / "Contents/MacOS", owner)
        helper_info = _read_regular(helper / "Contents/Info.plist", MAX_METADATA_BYTES, owner)
        try:
            values = plistlib.loads(helper_info)
        except (plistlib.InvalidFileException, ValueError) as error:
            raise VerifyError("helper_plist_invalid") from error
        alert_identifier = alert_service_helpers.get(name)
        if alert_identifier is not None and identifier != alert_identifier:
            raise VerifyError("helper_identity_mismatch")
        alert_service = alert_identifier is not None
        plain_aperitif = name in PLAIN_APERITIF_HELPERS
        display_name = "Shaar" if alert_service else _helper_display_name(name)
        icon_name = "app.icns" if alert_service else "Shaar.icns"
        if (values.get("CFBundleIdentifier"), values.get("CFBundleExecutable"),
                values.get("CFBundleDisplayName"), values.get("CFBundleName"),
                values.get("CFBundleIconFile")) != (
                identifier, executable_name, display_name, display_name, icon_name):
            raise VerifyError("helper_identity_mismatch")
        if alert_service:
            if values.get("UNUserNotificationCenter") != ALERT_NOTIFICATION_CENTER_SETTINGS:
                raise VerifyError("helper_identity_mismatch")
        elif "UNUserNotificationCenter" in values:
            raise VerifyError("helper_identity_mismatch")
        local_network = values.get("NSLocalNetworkUsageDescription")
        if plain_aperitif:
            if local_network != LOCAL_NETWORK_USAGE_DESCRIPTIONS["en"]:
                raise VerifyError("helper_identity_mismatch")
        elif local_network is not None and local_network != LOCAL_NETWORK_USAGE_DESCRIPTIONS["en"]:
            raise VerifyError("helper_identity_mismatch")
        resources_dir = helper / "Contents/Resources"
        _check_dir(resources_dir, owner)
        seen_lprojs: set[str] = set()
        for lproj in sorted(resources_dir.glob("*.lproj")):
            strings_path = lproj / "InfoPlist.strings"
            if not strings_path.exists() and not strings_path.is_symlink():
                continue
            _check_dir(lproj, owner)
            strings_raw = _read_regular(strings_path, MAX_METADATA_BYTES, owner)
            try:
                localized_values = plistlib.loads(strings_raw)
            except (plistlib.InvalidFileException, ValueError) as error:
                raise VerifyError("helper_plist_invalid") from error
            if not isinstance(localized_values, dict):
                raise VerifyError("helper_plist_invalid")
            lang = lproj.name.removesuffix(".lproj").lower()
            seen_lprojs.add(lang)
            expected_local_network = LOCAL_NETWORK_USAGE_DESCRIPTIONS.get(
                lang, LOCAL_NETWORK_USAGE_DESCRIPTIONS["en"]
            )
            if plain_aperitif:
                if (localized_values.get("CFBundleDisplayName") != display_name
                        or localized_values.get("CFBundleName") != display_name):
                    raise VerifyError("helper_identity_mismatch")
            else:
                for key in ("CFBundleDisplayName", "CFBundleName"):
                    if key in localized_values and localized_values[key] != display_name:
                        raise VerifyError("helper_identity_mismatch")
            localized_local_network = localized_values.get("NSLocalNetworkUsageDescription")
            if plain_aperitif and lang in LOCAL_NETWORK_USAGE_DESCRIPTIONS:
                if localized_local_network != expected_local_network:
                    raise VerifyError("helper_identity_mismatch")
            elif localized_local_network is not None and (
                not isinstance(localized_local_network, str)
                or "Chromium" in localized_local_network
                or localized_local_network != expected_local_network
            ):
                raise VerifyError("helper_identity_mismatch")
        if plain_aperitif and not set(LOCAL_NETWORK_USAGE_DESCRIPTIONS).issubset(seen_lprojs):
            raise VerifyError("helper_identity_mismatch")
        icon = resources_dir / icon_name
        if _hash_regular(icon, 2 * 1024 * 1024, owner) != hashlib.sha256(SHAAR_ICON.read_bytes()).hexdigest():
            raise VerifyError("helper_icon_mismatch")
        _check_regular(helper / "Contents/MacOS" / executable_name, 512 * 1024 * 1024, owner)
        helper_paths.append((helper, identifier))
    return framework, executable, helper_paths, helper_prefix


def _resource_seal(payload, framework: Path, inventory: dict, root: str, nested: dict) -> dict:
    """Recompute each sealed resource from bytes also checked against the pinned payload."""
    legacy, current = {}, dict(nested)
    for path, entry in inventory.items():
        if entry["kind"] != "file" or not path.startswith(root + "/"):
            continue
        name = path.removeprefix(root + "/")
        if not name.startswith(("Resources/", "Libraries/")):
            continue
        optional = ".lproj/" in name and not name.startswith("Resources/Base.lproj/")
        if name.startswith("Resources/"):
            sha1 = bytes.fromhex(payload._hash_framework_file(framework, path, "sha1"))
            legacy[name] = {"hash": sha1, "optional": True} if optional else sha1
        current[name] = {"hash2": bytes.fromhex(payload._hash_framework_file(framework, path))}
        if optional:
            current[name]["optional"] = True
    return {"files": legacy, "files2": current, "rules": SEAL_RULES, "rules2": SEAL_RULES2}


def _widevine_additions(payload, framework: Path, inventory: dict, base: str) -> dict[str, str | None]:
    root = f"{base}/Libraries/WidevineCdm"
    if root not in inventory:
        return {}
    expected = {f"{root}/{name}": digest for name, digest in WIDEVINE_HASHES.items()}
    for directory in ("", "/_metadata", "/_platform_specific", "/_platform_specific/mac_arm64"):
        expected[root + directory] = None
    actual = {path for path in inventory if path == root or path.startswith(root + "/")}
    if actual != expected.keys():
        raise VerifyError("widevine_inventory_mismatch")
    for path, digest in expected.items():
        if inventory[path]["kind"] != ("directory" if digest is None else "file"):
            raise VerifyError("widevine_inventory_mismatch")
        if digest is not None and payload._hash_framework_file(framework, path) != digest:
            raise VerifyError("widevine_hash_mismatch")
    library = framework / root / WIDEVINE_LIBRARY
    _codesign(library, "verify", "libwidevinecdm")
    identity = _codesign(library, "display", "libwidevinecdm")
    if (identity["kind"] != "developer_id" or identity["team"] != "EQHXZ8M8AV"
            or identity["authority"] != "Developer ID Application: Google LLC (EQHXZ8M8AV)"):
        raise VerifyError("widevine_signature_mismatch")
    return expected



def _changed_texts(inventory: dict, resources: str) -> dict:
    """The engine texts that name Shaar, changed by the same code as in the build."""
    rebrand = runpy.run_path(str(SCRIPT_REPO / "scripts/rebrand-engine-framework.py"))
    return {
        path: partial(rebrand["rebranded_texts"], texts=texts)
        for name, texts in rebrand["ENGINE_TEXTS"].items()
        if (path := f"{resources}/{name}") in inventory
    }


def _signed_packaging(payload, framework: Path, version: str, nested: dict,
                      helper_prefix: str = "Shaar Helper"):
    """Replay rebrand-engine-framework.py and bundle-app.sh's Alerts customization."""
    expected_helpers, alert_service_helpers = _helpers_for_prefix(helper_prefix)
    inventory = payload._framework_inventory(framework)
    base = f"Versions/{version}"
    additions = _widevine_additions(payload, framework, inventory, base)
    files = {}
    removed = set()
    localized = {}
    info = {f"{base}/Resources/Info.plist": {
        "CFBundleIdentifier": FRAMEWORK_ID, "CFBundleName": "Shaar Engine", "CFBundleDisplayName": "Shaar Engine",
    }}
    icon = _read_regular(SHAAR_ICON, 2 * 1024 * 1024)
    for name in COCOA_NOTICES:
        files[f"{base}/Resources/ThirdPartyNotices/{name}"] = _read_regular(
            SCRIPT_REPO / "ThirdParty/ChromiumEngine/notices" / name, MAX_METADATA_BYTES)
    roots = [base]
    for name, (identifier, executable) in expected_helpers.items():
        contents = f"{base}/Helpers/{name}/Contents"
        roots.append(contents)
        resources = f"{contents}/Resources"
        alert = name in alert_service_helpers
        plain_aperitif = name in PLAIN_APERITIF_HELPERS
        helper_name = _helper_display_name(name)
        display_name = "Shaar" if alert else helper_name
        icon_name = "app.icns" if alert else "Shaar.icns"
        helper_plist_info = {
            "CFBundleIdentifier": identifier, "CFBundleName": display_name,
            "CFBundleDisplayName": display_name, "CFBundleIconFile": icon_name,
        }
        if plain_aperitif:
            helper_plist_info["NSLocalNetworkUsageDescription"] = LOCAL_NETWORK_USAGE_DESCRIPTIONS["en"]
        if alert:
            helper_plist_info["UNUserNotificationCenter"] = ALERT_NOTIFICATION_CENTER_SETTINGS
        info[f"{contents}/Info.plist"] = helper_plist_info
        files[f"{resources}/{icon_name}"] = icon
        removed.add(f"{resources}/Assets.car")
        if alert:
            removed.add(f"{resources}/Shaar.icns")
        if plain_aperitif:
            for lang, description in LOCAL_NETWORK_USAGE_DESCRIPTIONS.items():
                files[f"{resources}/{lang}.lproj/InfoPlist.strings"] = plistlib.dumps({
                    "CFBundleDisplayName": display_name,
                    "CFBundleName": display_name,
                    "NSLocalNetworkUsageDescription": description,
                })
        for path in inventory:
            if path in files:
                continue
            if path.startswith(resources + "/") and re.fullmatch(
                    r"[^/]+\.lproj/InfoPlist\.strings", path.removeprefix(resources + "/")):
                localized[path] = display_name
    # CodeResources may be new (unsigned input) or replaced. Bind the exact
    # bytes only after checking all rules, resource hashes and nested signatures.
    for root in roots:
        path = f"{root}/_CodeSignature/CodeResources"
        raw = payload._read_framework_bytes(framework, path, payload.MAX_CODE_RESOURCES_SIZE)
        expected = _resource_seal(payload, framework, inventory, root, nested if root == base else {})
        try:
            actual = plistlib.loads(raw, dict_type=payload._UniqueKeyDict)
            if plistlib.dumps(actual) != plistlib.dumps(expected):
                raise VerifyError("payload_mismatch")
        except (plistlib.InvalidFileException, TypeError, ValueError, OverflowError, RecursionError) as error:
            raise VerifyError("payload_mismatch") from error
        files[path] = raw
    texts = _changed_texts(inventory, f"{base}/Resources")
    return payload.SignedPackaging(files, removed, info, localized, additions, texts)


def _base_report() -> dict[str, Any]:
    return {
        "schemaVersion": SCHEMA_VERSION, "verification": "failed", "reason": "verification_not_completed",
        "inputPinVerified": False, "packagedLicensesVerified": False, "archivePinVerified": False,
        "bundleIdentityVerified": False, "payloadMatch": False, "signatureVerified": False,
        "signatureKind": "unverified", "signatureIdentitiesSha256": {},
        "signatureIdentitySha256": None,
        "sourceProvenanceVerified": False, "notarizationVerified": False, "releaseReady": False,
        "pinSha256": None, "licenseSha256": {}, "archiveSha256": None,
        "payload": {"memberCount": 0, "mismatchCount": 0, "sha256": None},
    }


def verify(repo: Path, app: Path, archive: Path) -> dict[str, Any]:
    report = _base_report()
    try:
        pin, pin_raw = _load_pin(repo)
        report["pinSha256"] = hashlib.sha256(pin_raw).hexdigest()
        packaged = app / "Contents/Resources/ChromiumEngine"
        _check_dir(packaged, os.getuid())
        if _read_regular(packaged / "pin.json", MAX_PIN_BYTES, os.getuid()) != pin_raw:
            raise VerifyError("packaged_pin_mismatch")
        report["inputPinVerified"] = True
        license_hashes: dict[str, str] = {}
        license_bytes: dict[str, bytes] = {}
        for name in ("LICENSE", "NOTICE", "THIRD_PARTY_NOTICES.md"):
            source = _read_regular(repo / name, MAX_METADATA_BYTES)
            bundle = _read_regular(packaged / name, MAX_METADATA_BYTES, os.getuid())
            if source != bundle:
                raise VerifyError("packaged_license_mismatch")
            license_bytes[name] = source
            license_hashes[name] = hashlib.sha256(source).hexdigest()
        report["licenseSha256"] = dict(sorted(license_hashes.items()))
        report["packagedLicensesVerified"] = True
        framework, executable, helpers, helper_prefix = _bundle_metadata(app)
        report["bundleIdentityVerified"] = True
        payload_module = _load_payload_module(SCRIPT_REPO)
        archive_hash = _hash_regular(archive, payload_module.MAX_ARCHIVE_SIZE, os.getuid())
        report["archiveSha256"] = archive_hash
        if archive_hash != pin["sha256"]:
            raise VerifyError("archive_pin_mismatch")
        report["archivePinVerified"] = True
        try:
            receipt_check = subprocess.run(
                [sys.executable, str(repo / "scripts/engine_patches.py"), "--verify-archive", str(archive)],
                capture_output=True, timeout=30, check=False)
        except (OSError, subprocess.TimeoutExpired) as error:
            raise VerifyError("archive_patch_receipt_invalid") from error
        if receipt_check.returncode:
            raise VerifyError("archive_patch_receipt_invalid")
        version = os.readlink(framework / "Versions/Current")
        helper_root = framework / "Versions" / version / "Helpers"
        signed = [(app, APP_ID), (framework, FRAMEWORK_ID), *helpers]
        for name in STANDALONE_HELPERS:
            _check_regular(helper_root / name, 512 * 1024 * 1024, os.getuid())
            signed.append((helper_root / name, name))
        cli = app / "Contents/MacOS" / CLI_EXECUTABLE
        # release.sh checks whether the tool has to be there; here it must be right if it is.
        if os.path.lexists(cli):
            _check_regular(cli, 512 * 1024 * 1024, os.getuid())
            signed.append((cli, CLI_ID))
        nested = {}
        identity_hashes: dict[str, str] = {}
        kinds: set[str] = set()
        signer_hashes: set[str] = set()
        for path, identifier in signed:
            _codesign(path, "verify", identifier)
            identity = _codesign(path, "display", identifier)
            if path.parent == helper_root:
                requirement = identity["designated"]
                if identity["kind"] == "adhoc":
                    requirement = f'cdhash H"{identity["cdhash"]}"'
                if not requirement:
                    raise VerifyError("signature_requirement_missing")
                nested[f"Helpers/{path.name}"] = {
                    "cdhash": bytes.fromhex(identity["cdhash"]), "requirement": requirement,
                }
            kinds.add(identity["kind"])
            signer_hashes.add(identity["signer"])
            identity_hashes[identifier + ":" + path.name] = hashlib.sha256(
                (identity["kind"] + "\n" + identifier + "\n" + identity["signer"] + "\n" + identity["cdhash"]).encode()
            ).hexdigest()
        if len(kinds) != 1 or len(signer_hashes) != 1:
            raise VerifyError("signature_identity_mismatch")
        report["signatureIdentitiesSha256"] = dict(sorted(identity_hashes.items()))
        report["signatureKind"] = next(iter(kinds))
        report["signatureIdentitySha256"] = hashlib.sha256(json.dumps(
            report["signatureIdentitiesSha256"], sort_keys=True, separators=(",", ":")
        ).encode()).hexdigest()
        try:
            packaging = _signed_packaging(payload_module, framework, version, nested, helper_prefix)
        except payload_module.PayloadError as error:
            raise VerifyError("payload_mismatch") from error
        report["signatureVerified"] = True
        payload = payload_module.compare_payload(archive, framework, pin, packaging=packaging)
        members = payload.get("members", [])
        report["payload"] = {"memberCount": len(members), "mismatchCount": sum(
            item.get("status") != "match" for item in members
        )}
        payload_identity = [{key: item[key] for key in sorted(item) if key in {
            "path", "status", "archive_kind", "framework_kind", "archive_target", "framework_target",
            "archive_sha256", "framework_sha256", "archive_size", "framework_size", "normalization",
        }} for item in members]
        report["payload"]["sha256"] = hashlib.sha256(json.dumps(
            payload_identity, sort_keys=True, separators=(",", ":")
        ).encode()).hexdigest()
        report["payloadMatch"] = bool(payload.get("archive_metadata_verified") and payload.get("payload_match"))
        if not report["payloadMatch"]:
            raise VerifyError("payload_mismatch")
        if packaging.additions:
            report["widevineVersion"] = WIDEVINE_VERSION
        # Bind source inputs again after all external tools and payload parsing.
        if hashlib.sha256(_read_regular(repo / "ThirdParty/ChromiumEngine/pin.json", MAX_PIN_BYTES)).hexdigest() != report["pinSha256"]:
            raise VerifyError("input_changed_during_verification")
        if _read_regular(packaged / "pin.json", MAX_PIN_BYTES, os.getuid()) != pin_raw:
            raise VerifyError("input_changed_during_verification")
        for name, original in license_bytes.items():
            if (_read_regular(repo / name, MAX_METADATA_BYTES) != original
                    or _read_regular(packaged / name, MAX_METADATA_BYTES, os.getuid()) != original):
                raise VerifyError("input_changed_during_verification")
        if _hash_regular(archive, payload_module.MAX_ARCHIVE_SIZE, os.getuid()) != archive_hash:
            raise VerifyError("input_changed_during_verification")
        report["verification"] = "passed"
        report["reason"] = "integrity_verified"
    except VerifyError as error:
        report["reason"] = error.code
    except Exception:
        report["reason"] = "verification_input_invalid"
    return report


def _atomic_report(path: Path, report: dict[str, Any], inputs: list[Path]) -> None:
    absolute = Path(os.path.abspath(path))
    for candidate in [*absolute.parents, absolute]:
        try:
            info = candidate.lstat()
        except FileNotFoundError:
            continue
        except OSError as error:
            raise VerifyError("report_path_unsafe") from error
        if stat.S_ISLNK(info.st_mode):
            expected_target = SYSTEM_DIRECTORY_SYMLINKS.get(candidate)
            try:
                is_standard_alias = expected_target is not None and candidate.resolve(strict=True) == expected_target
            except (OSError, RuntimeError):
                is_standard_alias = False
            if not is_standard_alias:
                raise VerifyError("report_path_unsafe")
    if not absolute.parent.is_dir():
        raise VerifyError("report_path_unsafe")
    for source in inputs:
        source_abs = Path(os.path.abspath(source))
        if absolute == source_abs or source_abs in absolute.parents:
            raise VerifyError("report_overlaps_input")
    data = (json.dumps(report, sort_keys=True, separators=(",", ":"), ensure_ascii=True) + "\n").encode()
    fd, temporary = tempfile.mkstemp(prefix=".engine-bundle-report-", dir=absolute.parent)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "wb") as stream:
            fd = -1
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        if absolute.exists() and not stat.S_ISREG(absolute.lstat().st_mode):
            raise VerifyError("report_path_unsafe")
        os.replace(temporary, absolute)
        temporary = ""
    except OSError as error:
        raise VerifyError("report_write_failed") from error
    finally:
        if fd >= 0:
            os.close(fd)
        if temporary:
            try:
                os.unlink(temporary)
            except OSError:
                pass


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--archive", type=Path, required=True)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args(argv)
    report = verify(SCRIPT_REPO, args.app, args.archive)
    if args.report:
        inputs = [SCRIPT_REPO / "ThirdParty/ChromiumEngine/pin.json", SCRIPT_REPO / "LICENSE",
                  SCRIPT_REPO / "NOTICE", SCRIPT_REPO / "THIRD_PARTY_NOTICES.md", args.archive, args.app]
        try:
            _atomic_report(args.report, report, inputs)
        except VerifyError as error:
            report = _base_report()
            report["reason"] = error.code
    print(json.dumps(report, sort_keys=True, separators=(",", ":"), ensure_ascii=True))
    return 0 if report["verification"] == "passed" else 1


if __name__ == "__main__":
    sys.exit(main())
