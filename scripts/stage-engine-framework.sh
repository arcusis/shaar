# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# shellcheck shell=bash
# Sourced by bundle-app.sh and swap-test-engine.sh so both put a framework into an app in one way.
# stage_engine_framework <python> <framework> <destination> <product name> copies the fetched
# framework and gives it Shaar's names and icon. The caller signs it.
stage_engine_framework() {
  local python="$1" framework="$2" destination="$3" product_name="$4"
  # Keep version symlinks and upstream resources.
  ditto "$framework" "$destination"
  "$python" scripts/rebrand-engine-framework.py "$destination"
  "$python" - "$destination" "$product_name" \
    Resources/Branding/Shaar.icns <<'PY'
import plistlib
import shutil
import sys
from pathlib import Path

framework = Path(sys.argv[1])
product_name = sys.argv[2]
app_icon = Path(sys.argv[3])
helpers = sorted((framework / "Versions/Current/Helpers").glob("*Alerts*.app"))
if len(helpers) != 2:
    raise SystemExit("Expected both Chromium Alerts helpers in the bundled framework.")
for helper in helpers:
    contents = helper / "Contents"
    info_path = contents / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    if not info.get("CFBundleIdentifier", "").endswith(".alerts"):
        raise SystemExit(f"Unexpected Alerts helper identifier: {helper}")
    info["CFBundleName"] = product_name
    info["CFBundleDisplayName"] = product_name
    info["CFBundleIconFile"] = "app.icns"
    info.pop("CFBundleIconName", None)
    # UNUserNotificationCenter ignores NSUserNotificationAlertStyle ("alert") and defaults
    # third-party helpers to temporary banners unless UNDefaultSettings opts into modal alerts (#4627).
    # Note: UNUserNotificationCenter.UNDefaultSettings is an undocumented Apple Info.plist key
    # read by usernoted for modern UNUserNotificationCenter clients; a future macOS release
    # could change or stop honoring it.
    info["UNUserNotificationCenter"] = {
        "UNDefaultSettings": {
            "UNSettingAlerts": True,
            "UNSettingBadges": True,
            "UNSettingSounds": True,
            "UNSettingNotificationCenter": True,
            "UNSettingLockScreen": True,
            "UNSettingModalAlertStyle": True,
        },
    }
    info_path.write_bytes(plistlib.dumps(info))
    resources = contents / "Resources"
    resources.mkdir(exist_ok=True)
    for localized in resources.glob("*.lproj/InfoPlist.strings"):
        values = plistlib.loads(localized.read_bytes())
        for key in ("CFBundleDisplayName", "CFBundleName"):
            if key in values:
                values[key] = product_name
        localized.write_bytes(plistlib.dumps(values))
    (resources / "Shaar.icns").unlink(missing_ok=True)
    icon_path = resources / "app.icns"
    icon_path.unlink(missing_ok=True)
    shutil.copyfile(app_icon, icon_path)
    (resources / "Assets.car").unlink(missing_ok=True)
PY
}
