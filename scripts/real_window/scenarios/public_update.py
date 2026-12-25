# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The update that everybody gets: the last release finds the new one in the published feed and installs it.

Nothing stands in for a public part here. The app reads its own feed address, and the archive comes from the public
download. So this can only run after a release, with the build `baseline`.
"""

from __future__ import annotations

from functools import partial
import subprocess

from browser import Browser
from evidence import Evidence
from release_feed import AppcastItem
from releases import published
from scenarios import update
from scenarios.update import UpdateSteps, read_info
from scenarios.upgrade_retention import keychain_prompts


CASE = "update from the public feed"


def update_from_public_feed(item: AppcastItem, steps: UpdateSteps) -> None:
    browser = steps.browser
    preference = subprocess.run(["defaults", "read", browser.info["CFBundleIdentifier"], "SUFeedURL"],
                                capture_output=True)
    steps.check("control: no other feed is set", preference.returncode != 0)
    update.answer_notice_if_it_comes(steps)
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
    item = published(installed)
    found = {"installed": installed["CFBundleVersion"], "in the feed": item.build_version, "archive": item.url}
    if not evidence.check(CASE, "control: the feed offers a newer build",
                          item.build_version > int(installed["CFBundleVersion"]), found):
        return
    update.clear_feed(browser)
    with update.replaced_app(browser):
        subprocess.run(["ditto", browser.app.with_name("Shaar build under test"), browser.app], check=True)
        update.run_case(browser, evidence, CASE, partial(update_from_public_feed, item), item.bundle_version)
