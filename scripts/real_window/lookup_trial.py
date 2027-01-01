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


def choose(browser, mode):
    path = browser.data_directories()[0] / "Chromium" / "Local State"
    state = json.loads(path.read_text())
    if "dns_over_https" in state or state.get("async_dns", {}).get("enabled") is not None:
        raise RuntimeError("Expected an unconfigured profile")
    if mode == "system":
        state.setdefault("async_dns", {})["enabled"] = False
        replacement = path.with_suffix(".new")
        replacement.write_text(json.dumps(state))
        replacement.chmod(0o600)
        replacement.replace(path)
    return path


def check_choice(path, mode):
    value = json.loads(path.read_text()).get("async_dns", {}).get("enabled")
    if value is not (False if mode == "system" else None):
        raise RuntimeError("Lookup setting changed")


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


def large_session(browser, folder, mode):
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
            path = choose(browser, mode)
            try:
                result = observe(browser)
            finally:
                upgrade.stop(browser)
            check_choice(path, mode)
            return result


def main():
    if (os.environ.get("GITHUB_ACTIONS") != "true"
            or os.environ.get("GITHUB_REF") != "refs/heads/test/038-dns-proof"):
        raise SystemExit("Only the comparison branch can run this measurement")
    mode = os.environ["MODE"]
    browser = Browser(Path("/Applications/Shaar.app"), Desktop(Path("build/real-window-tools")), Site())
    browser.reset_profile()
    if mode == "timing":
        from lookup_timing import measure
        result = measure(browser, choose, check_choice)
    else:
        with tempfile.TemporaryDirectory() as folder:
            result = large_session(browser, Path(folder), mode)
    Path("build/lookup.json").write_text(json.dumps({"mode": mode, "result": result}, indent=2))


if __name__ == "__main__":
    main()
