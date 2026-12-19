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
        display_name = name.removesuffix(".app").replace("Chromium", "Shaar", 1)
        info_path = helper / "Info.plist"
        set_identity(info_path, identifier, display_name)
        info = plistlib.loads(info_path.read_bytes())
        info["CFBundleIconFile"] = "Shaar.icns"
        info.pop("CFBundleIconName", None)
        info_path.write_bytes(plistlib.dumps(info))
        resources = helper / "Resources"
        resources.mkdir(exist_ok=True)
        for localized in resources.glob("*.lproj/InfoPlist.strings"):
            values = plistlib.loads(localized.read_bytes())
            for key in ("CFBundleDisplayName", "CFBundleName"):
                if key in values:
                    values[key] = display_name
            localized.write_bytes(plistlib.dumps(values))
        shutil.copyfile(SHAAR_ICON, resources / "Shaar.icns")
        (resources / "Assets.car").unlink(missing_ok=True)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: rebrand-engine-framework.py FRAMEWORK")
    rebrand(Path(sys.argv[1]))
