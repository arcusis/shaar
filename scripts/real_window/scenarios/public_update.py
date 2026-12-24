# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The update that everybody gets: the last release finds the new one in the published feed and installs it.

Nothing stands in for a public part here. The app reads its own feed address, and the archive comes from the public
download. So this can only run after a release, with the build `baseline`.
"""

from __future__ import annotations

from functools import partial
from pathlib import Path
import subprocess
import sys
from unittest import mock
from urllib.request import urlopen

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from browser import Browser
from evidence import Evidence
from release_feed import AppcastItem, parse_appcast
from scenarios import update
from scenarios.session import Steps
from scenarios.update import read_info
from scenarios.upgrade_retention import keychain_prompts


CASE = "update from the public feed"


def published(browser: Browser) -> AppcastItem:
    with urlopen(browser.info["SUFeedURL"], timeout=60) as response:
        return parse_appcast(response.read().decode())


def update_from_public_feed(item: AppcastItem, steps: Steps) -> None:
    browser = steps.browser
    preference = subprocess.run(["defaults", "read", browser.info["CFBundleIdentifier"], "SUFeedURL"],
                                capture_output=True)
    steps.check("control: no other feed is set", preference.returncode != 0)
    update.open_kept_page(steps)
    update.update_with_kept_page(steps)
    number = read_info(browser)["CFBundleVersion"]
    steps.check("the app has the build number of the feed", number == str(item.build_version), number)
    asked = keychain_prompts(steps)
    steps.check("macOS asks nothing about the Keychain after the update", not asked, asked)


def run(browser: Browser, evidence: Evidence) -> None:
    installed = browser.info
    if "SUFeedURL" not in installed:
        evidence.not_tested(CASE, "Install and Relaunch", "this build has no update feed")
        return
    item = published(browser)
    found = {"installed": installed["CFBundleVersion"], "in the feed": item.build_version, "archive": item.url}
    if not evidence.check(CASE, "control: the feed offers a newer build",
                          item.build_version > int(installed["CFBundleVersion"]), found):
        return
    update.clear_feed(browser)
    with mock.patch.object(update, "NEW", item.bundle_version), update.replaced_app(browser):
        subprocess.run(["ditto", browser.app.with_name("Shaar build under test"), browser.app], check=True)
        update.run_case(browser, evidence, CASE, partial(update_from_public_feed, item))
