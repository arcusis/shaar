# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Compare name lookups on one disposable runner."""

import json
import os
from pathlib import Path
import sys
import tempfile
import time

sys.path.insert(1, str(Path(__file__).resolve().parents[1]))
from browser import Browser
from desktop import Desktop, static_text
from evidence import Evidence
from scenarios import large_upgrade as upgrade
from site_server import Site


def unconfigured_state(browser):
    path = browser.data_directories()[0] / "Chromium" / "Local State"
    state = json.loads(path.read_text())
    if "dns_over_https" in state or "enabled" in state.get("async_dns", {}):
        raise RuntimeError("Expected an unconfigured profile")
    return path


def observe(browser):
    start = time.monotonic()
    browser.start_app()
    prompts = {}
    windows = set()
    while time.monotonic() - start < 60:
        for window in browser.desktop.windows():
            if window["owner"] != "UserNotificationCenter" or not window["alpha"]:
                continue
            windows.add(window["id"])
            try:
                text = static_text(browser.desktop.tree(window["pid"])).lower()
            except upgrade.DesktopError:
                continue
            if "local network" in text and "shaar" in text:
                prompts.setdefault(window["id"], round(time.monotonic() - start, 3))
        time.sleep(.5)
    if not browser.running():
        raise RuntimeError("App stopped early")
    return {"seconds": time.monotonic() - start, "questions": list(prompts.values()),
            "other_windows": len(windows.difference(prompts))}


def large_session(browser, folder):
    browser.site.RequestHandlerClass = upgrade.AccountHandler
    with upgrade.replaced_app(browser):
        upgrade.install_old_version(browser, folder)
        parked = browser.app.with_name(upgrade.PARKED[upgrade.NEW])
        update = upgrade.Update(browser, folder, True, False)
        upgrade.forget_keychain_item()
        with upgrade.shared_keychain(folder, browser.app, parked):
            evidence = Evidence(folder / "setup")
            for name, action in list(upgrade.CASES.items())[:2]:
                case = upgrade.UpdateCase(browser, evidence, name)
                case.begin()
                action(case, update)
            update.require_data()
            if not update.extension:
                raise RuntimeError("Missing extension control")
            update.put_copy_back()
            update.install(upgrade.NEW)
            upgrade.plant_old_ai_control(update)
            path = unconfigured_state(browser)
            try:
                result = observe(browser)
                result["running"] = json.loads(path.read_text()).get("async_dns", {}).get("enabled")
            finally:
                upgrade.stop(browser)
            result["before"] = "unset"
            result["after"] = json.loads(path.read_text()).get("async_dns", {}).get("enabled")
            return result


def main():
    if (os.environ.get("GITHUB_ACTIONS") != "true"
            or os.environ.get("GITHUB_REF") != "refs/heads/test/038-dns-proof"):
        raise SystemExit("Only the comparison branch can run this measurement")
    browser = Browser(Path("/Applications/Shaar.app"), Desktop(Path("build/real-window-tools")), Site())
    browser.reset_profile()
    with tempfile.TemporaryDirectory() as folder:
        result = large_session(browser, Path(folder))
    Path("build/lookup.json").write_text(json.dumps(result, indent=2))
    if any(result[key] is not False for key in ("running", "after")) or result["questions"] or result["other_windows"]:
        raise RuntimeError("Check the lookup setting and visible questions")


if __name__ == "__main__":
    main()
