#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Set Shaar bundle identifiers on the copied, SHA-checked Chromium framework."""

import plistlib
import shutil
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
HELPER_PREFIXES = ("Chromium Helper", "Shaar Helper")
HELPER_IDS = {
    "Chromium Helper.app": "com.arcusis.shaar.helper",
    "Chromium Helper (GPU).app": "com.arcusis.shaar.helper.gpu",
    "Chromium Helper (Renderer).app": "com.arcusis.shaar.helper.renderer",
    "Chromium Helper (Alerts).app": "com.arcusis.shaar.helper.alerts",
    "Chromium Helper (Aperitif).app": "com.arcusis.shaar.helper.aperitif",
    "Chromium Helper (Aperitif GPU).app": "com.arcusis.shaar.helper.aperitif.gpu",
    "Chromium Helper (Aperitif Renderer).app": "com.arcusis.shaar.helper.aperitif.renderer",
    "Chromium Helper (Aperitif Alerts).app": "com.arcusis.shaar.helper.aperitif.alerts",
}
PLAIN_APERITIF_HELPERS = {
    "Chromium Helper (Aperitif).app",
    "Shaar Helper (Aperitif).app",
}


def helper_ids_for_prefix(prefix: str) -> dict[str, str]:
    if prefix == "Chromium Helper":
        return dict(HELPER_IDS)
    return {
        name.replace("Chromium Helper", prefix, 1): identifier
        for name, identifier in HELPER_IDS.items()
    }


def helper_display_name(name: str) -> str:
    if name in PLAIN_APERITIF_HELPERS:
        return "Shaar Helper"
    return name.removesuffix(".app").replace("Chromium", "Shaar", 1)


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
