#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Set Shaar bundle identifiers on the copied, SHA-checked Chromium framework."""

import plistlib
import shutil
import struct
import sys
from pathlib import Path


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
SHAAR_ICON = Path(__file__).resolve().parents[1] / "Resources/Branding/Shaar.icns"
COCOA_NOTICES = Path(__file__).resolve().parents[1] / "ThirdParty/ChromiumEngine/notices"
HELPER_PREFIXES = ("Shaar Helper", "Chromium Helper")
HELPER_IDS = {
    "Shaar Helper.app": "com.arcusis.shaar.helper",
    "Shaar Helper (GPU).app": "com.arcusis.shaar.helper.gpu",
    "Shaar Helper (Renderer).app": "com.arcusis.shaar.helper.renderer",
    "Shaar Helper (Alerts).app": "com.arcusis.shaar.helper.alerts",
    "Shaar Helper (Aperitif).app": "com.arcusis.shaar.helper.aperitif",
    "Shaar Helper (Aperitif GPU).app": "com.arcusis.shaar.helper.aperitif.gpu",
    "Shaar Helper (Aperitif Renderer).app": "com.arcusis.shaar.helper.aperitif.renderer",
    "Shaar Helper (Aperitif Alerts).app": "com.arcusis.shaar.helper.aperitif.alerts",
}
PLAIN_APERITIF_HELPERS = {
    "Chromium Helper (Aperitif).app",
    "Shaar Helper (Aperitif).app",
}

# Engine texts that name the browser. A window for passkeys shows them. The new text says Shaar.
ENGLISH_TEXTS = (
    "Chrome needs permission to use Bluetooth to connect to your device",
    "Your Chrome profile",
)
HEBREW_TEXTS = (
    "\u200fכדי להתחבר למכשיר, נדרשת ל-Chrome הרשאה להשתמש ב-Bluetooth",
    "\u200fהפרופיל שלך ב-Chrome",
)
ENGINE_TEXTS = {
    "en.lproj/locale.pak": ENGLISH_TEXTS,
    "en_GB.lproj/locale.pak": ENGLISH_TEXTS,
    "he.lproj/locale.pak": HEBREW_TEXTS,
}
PAK_VERSION = 5
PAK_HEADER = struct.Struct("<IBxxxHH")
PAK_ENTRY = struct.Struct("<HI")
PAK_ALIAS_SIZE = 4


def helper_display_name(name: str) -> str:
    if name in PLAIN_APERITIF_HELPERS:
        return "Shaar Helper"
    return name.removesuffix(".app").replace("Chromium", "Shaar", 1)


def helper_ids_for_prefix(prefix: str) -> dict[str, str]:
    if prefix == "Shaar Helper":
        return dict(HELPER_IDS)
    return {
        name.replace("Shaar Helper", prefix, 1): identifier
        for name, identifier in HELPER_IDS.items()
    }


def set_identity(path: Path, identifier: str, display_name: str) -> None:
    info = plistlib.loads(path.read_bytes())
    if not isinstance(info, dict) or not isinstance(info.get("CFBundleIdentifier"), str):
        raise ValueError(f"Missing bundle identifier: {path}")
    info["CFBundleIdentifier"] = identifier
    info["CFBundleDisplayName"] = display_name
    info["CFBundleName"] = display_name
    path.write_bytes(plistlib.dumps(info))


def current_version(framework: Path) -> Path:
    if framework.is_symlink() or not framework.is_dir():
        raise ValueError("Chromium framework must be a real directory")
    versions = framework / "Versions"
    if versions.is_symlink() or not versions.is_dir():
        raise ValueError("Chromium framework Versions must be a real directory")
    versioned = versions / "Current"
    try:
        resolved = versioned.resolve(strict=True)
    except (OSError, RuntimeError) as error:
        raise ValueError("Chromium framework Current version is unavailable") from error
    if not resolved.is_relative_to(versions.resolve()):
        raise ValueError("Chromium framework Current version escapes Versions")
    return versioned



def pak_entries(raw: bytes) -> tuple[int, list[tuple[int, bytes]], bytes]:
    """Encoding, resources and aliases of a Chromium pak file. An alias names the place of a resource."""
    version, encoding, count, alias_count = PAK_HEADER.unpack_from(raw)
    if version != PAK_VERSION:
        raise ValueError(f"Unknown version of engine texts: {version}")
    table_end = PAK_HEADER.size + (count + 1) * PAK_ENTRY.size
    index = list(PAK_ENTRY.iter_unpack(raw[PAK_HEADER.size:table_end]))
    entries = [(name, raw[start:end]) for (name, start), (_, end) in zip(index, index[1:])]
    return encoding, entries, raw[table_end:table_end + alias_count * PAK_ALIAS_SIZE]


def pak_bytes(encoding: int, entries: list[tuple[int, bytes]], aliases: bytes) -> bytes:
    header = PAK_HEADER.pack(PAK_VERSION, encoding, len(entries), len(aliases) // PAK_ALIAS_SIZE)
    offset = len(header) + (len(entries) + 1) * PAK_ENTRY.size + len(aliases)
    index = b""
    for name, data in [*entries, (0, b"")]:
        index += PAK_ENTRY.pack(name, offset)
        offset += len(data)
    return header + index + aliases + b"".join(data for _, data in entries)


def rebranded_texts(raw: bytes, texts: tuple[str, ...]) -> bytes:
    """The pak file with Shaar in each of the texts. A text that is not there stops the build.
    One that names Shaar already stays, because an engine can get its names before it is in an app."""
    encoding, entries, aliases = pak_entries(raw)
    for text in texts:
        renamed = text.replace("Chrome", "Shaar").encode()
        places = [place for place, (_, data) in enumerate(entries) if data in (text.encode(), renamed)]
        if not places:
            raise ValueError(f"The engine no longer has this text: {text}")
        for place in places:
            entries[place] = (entries[place][0], renamed)
    return pak_bytes(encoding, entries, aliases)


def rebrand_engine_texts(resources: Path) -> None:
    for name, texts in ENGINE_TEXTS.items():
        path = resources / name
        if path.parent.is_symlink() or path.is_symlink():
            raise ValueError(f"Engine texts must not be a symlink: {path}")
        path.write_bytes(rebranded_texts(path.read_bytes(), texts))


def rebrand(framework: Path) -> None:
    versioned = current_version(framework)
    helpers = versioned / "Helpers"
    actual = {path.name for path in helpers.glob("*.app")}
    expected_helpers = next(
        (
            candidate
            for prefix in HELPER_PREFIXES
            if actual == set(candidate := helper_ids_for_prefix(prefix))
        ),
        None,
    )
    if expected_helpers is None:
        raise ValueError("Unexpected Chromium helper set")
    if any((helpers / name).is_symlink() or not (helpers / name).is_dir() for name in expected_helpers):
        raise ValueError("Chromium helper bundles must be real directories")
    set_identity(versioned / "Resources/Info.plist", FRAMEWORK_ID, "Shaar Engine")
    rebrand_engine_texts(versioned / "Resources")
    notices = versioned / "Resources/ThirdPartyNotices"
    notices.mkdir(exist_ok=True)
    for name in ("cocoa-display-LICENSE", "cocoa-display-NOTICE"):
        shutil.copyfile(COCOA_NOTICES / name, notices / name)
    for name, identifier in expected_helpers.items():
        helper = helpers / name / "Contents"
        plain_aperitif = name in PLAIN_APERITIF_HELPERS
        display_name = helper_display_name(name)
        info_path = helper / "Info.plist"
        set_identity(info_path, identifier, display_name)
        info = plistlib.loads(info_path.read_bytes())
        info["CFBundleIconFile"] = "Shaar.icns"
        info.pop("CFBundleIconName", None)
        if plain_aperitif or "NSLocalNetworkUsageDescription" in info:
            info["NSLocalNetworkUsageDescription"] = LOCAL_NETWORK_USAGE_DESCRIPTIONS["en"]
        info_path.write_bytes(plistlib.dumps(info))
        resources = helper / "Resources"
        if resources.is_symlink():
            raise ValueError(f"Helper resources must not be a symlink: {resources}")
        resources.mkdir(exist_ok=True)
        for localized in sorted(resources.glob("*.lproj/InfoPlist.strings")):
            if localized.parent.is_symlink() or localized.is_symlink():
                raise ValueError(f"Helper localization must not be a symlink: {localized}")
            values = plistlib.loads(localized.read_bytes())
            if not isinstance(values, dict):
                raise ValueError(f"Helper localization must be a dictionary: {localized}")
            lang = localized.parent.name.removesuffix(".lproj").lower()
            if plain_aperitif:
                values["CFBundleDisplayName"] = display_name
                values["CFBundleName"] = display_name
            else:
                for key in ("CFBundleDisplayName", "CFBundleName"):
                    if key in values:
                        values[key] = display_name
            if "NSLocalNetworkUsageDescription" in values:
                values["NSLocalNetworkUsageDescription"] = LOCAL_NETWORK_USAGE_DESCRIPTIONS.get(
                    lang, LOCAL_NETWORK_USAGE_DESCRIPTIONS["en"]
                )
            localized.write_bytes(plistlib.dumps(values))
        if plain_aperitif:
            for lang, description in LOCAL_NETWORK_USAGE_DESCRIPTIONS.items():
                lproj = resources / f"{lang}.lproj"
                if lproj.is_symlink():
                    raise ValueError(f"Helper localization must not be a symlink: {lproj}")
                lproj.mkdir(exist_ok=True)
                localized = lproj / "InfoPlist.strings"
                if localized.is_symlink():
                    raise ValueError(f"Helper localization must not be a symlink: {localized}")
                values = plistlib.loads(localized.read_bytes()) if localized.exists() else {}
                if not isinstance(values, dict):
                    raise ValueError(f"Helper localization must be a dictionary: {localized}")
                values["CFBundleDisplayName"] = display_name
                values["CFBundleName"] = display_name
                values["NSLocalNetworkUsageDescription"] = description
                localized.write_bytes(plistlib.dumps(values))
        shutil.copyfile(SHAAR_ICON, resources / "Shaar.icns")
        (resources / "Assets.car").unlink(missing_ok=True)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: rebrand-engine-framework.py FRAMEWORK")
    rebrand(Path(sys.argv[1]))
