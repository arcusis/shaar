# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The update from the last release to the signed files of the next one, before anybody else can get them.

The last release reads the real appcast of the draft from a loopback address. Only the address of the archive in it is
another one. The archive and its signature are the real ones, and the app judges them with its own key. An archive with
one changed byte is the control. Then the new build installs an update by itself, as in the scenario update. Sparkle
refuses an older app, so the new build gets its own archive again, with a higher build number in the feed.

The published feed and the public download can only be tested after the release.
"""

from __future__ import annotations

from collections.abc import Callable
import filecmp
from functools import partial
import os
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from browser import Browser, BrowserError
from evidence import Evidence
from release_feed import AppcastItem, parse_appcast
from signed_release import signed_config
from releases import SignedArchive, archive_before_the_update, install_release
from scenarios import update
from scenarios.session import press
from scenarios.update import (RELAUNCH, Feed, UpdateSteps, accept_update, accept_with_unsaved_page,
                              answer_notice_if_it_comes, check_new_app, read_info, refuse_changed_archive,
                              replaced_app, run_case, wait_for_new_app)
from scenarios.upgrade_retention import keychain_prompts


FOLDER = "SIGNED_RELEASE"  # The variable that names the folder with the files of the draft.
CASE = "update to the signed release"


def feed_with(directory: Path, archive: Path, appcast: str) -> Feed:
    """Offers the archive with the appcast of the release. The address of the archive is all that changes in it."""
    item = parse_appcast(appcast)
    if not item.signature or appcast.count(item.url) != 1:
        raise BrowserError("The appcast has no signature, or not exactly one address of the archive")
    feed = Feed(directory, SignedArchive(archive, item.signature, item.bundle_version))
    local = f"{feed.url.rpartition('/')[0]}/{archive.name}"
    (directory / "appcast.xml").write_text(appcast.replace(item.url, local), encoding="utf-8")
    return feed


def change_one_byte(source: Path, target: Path) -> None:
    data = bytearray(source.read_bytes())
    data[len(data) // 2] ^= 1
    target.write_bytes(data)


def same_program(browser: Browser) -> bool:
    """Whether the updated app is the one in the disk image, which waits beside it."""
    program = Path("Contents/MacOS") / browser.info["CFBundleExecutable"]
    return filecmp.cmp(browser.app / program, browser.app.with_name("Shaar build under test") / program, shallow=False)


def update_with_a_page(item: AppcastItem, steps: UpdateSteps) -> None:
    browser = steps.browser
    answer_notice_if_it_comes(steps)
    browser.open("/titled.html?name=kept", "kept")
    accept_update(steps)
    old = browser.running()
    press(browser, RELAUNCH, "AXButton")
    check_new_app(steps, old, wait_for_new_app(browser, old), "Page kept")
    number = read_info(browser)["CFBundleVersion"]
    steps.check("the app has the build number of the release", number == str(item.build_version), number)
    steps.check("the update brings the same program as the disk image", same_program(browser))
    asked = keychain_prompts(steps)
    steps.check("macOS asks nothing about the Keychain after the update", not asked, asked)


def update_with_an_unsaved_page(steps: UpdateSteps) -> None:
    answer_notice_if_it_comes(steps)
    accept_with_unsaved_page(steps)


def signed_archive(release: Path, directory: Path) -> SignedArchive:
    """A copy of the archive in the draft, and its signature in the appcast of the draft."""
    config = signed_config()
    archive = directory / config.zip_name
    archive.write_bytes((release / config.zip_name).read_bytes())
    item = parse_appcast((release / config.appcast_name).read_text(encoding="utf-8"))
    if not item.signature:
        raise BrowserError("The appcast has no signature")
    return SignedArchive(archive, item.signature, item.bundle_version)


def update_new_build(browser: Browser, evidence: Evidence, directory: Path, release: Path) -> None:
    browser.info = read_info(browser)
    update.update_installed_build(browser, evidence, signed_archive(release, directory))


def update_old_version(browser: Browser, evidence: Evidence, directory: Path, release: Path) -> None:
    config = signed_config()
    archive, appcast = release / config.zip_name, (release / config.appcast_name).read_text(encoding="utf-8")
    item, old = parse_appcast(appcast), archive_before_the_update(directory)
    places = [directory / name for name in ("signed", "changed")]
    for place in places:
        place.mkdir()
    good, changed = (place / archive.name for place in places)
    good.write_bytes(archive.read_bytes())
    change_one_byte(archive, changed)
    offered, refused = feed_with(places[0], good, appcast), feed_with(places[1], changed, appcast)
    cases: tuple[tuple[str, Callable[[UpdateSteps], None], Feed], ...] = (
        (CASE, partial(update_with_a_page, item), offered),
        (f"{CASE} with an unsaved page", update_with_an_unsaved_page, offered),
        (f"{CASE} with one changed byte", refuse_changed_archive, refused))
    for name, action, feed in cases:
        with replaced_app(browser):
            install_release(old, browser.app.parent)
            run_case(browser, evidence, name, action, item.bundle_version, feed)


def run(browser: Browser, evidence: Evidence) -> None:
    if not (release := os.environ.get(FOLDER)):
        evidence.not_tested(CASE, "the update installs", "this run has no signed files of a release")
        return
    try:
        with tempfile.TemporaryDirectory() as name:
            update_old_version(browser, evidence, Path(name), Path(release))
        with tempfile.TemporaryDirectory() as name:
            update_new_build(browser, evidence, Path(name), Path(release))
    finally:
        update.clear_feed(browser)
