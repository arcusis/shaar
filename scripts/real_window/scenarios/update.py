# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Updates through the visible Sparkle windows, with the signed releases and their real signatures.

Two kinds of update run here:

- 0.3.3 finds the last release in the public appcast, as its users do.
- The installed build finds the last release again in a loopback appcast that gives it a higher
  build number. Only the feed address changes, through Sparkle's own preference. The archive, its
  signature and the app's checks are the real ones, so this shows the installed build's own
  Install and Relaunch. A candidate has no update feed, and an archive of a candidate could only be
  accepted with the release key, so neither direction can be tested with a candidate.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
from dataclasses import replace
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import functools
from pathlib import Path
import plistlib
import subprocess
import tempfile
import threading
import time

from browser import TOOLTIP_LAYER, Browser, BrowserError
from desktop import center, overlap, remove, require_hosted_runner, same_frame, wait_until
from evidence import Evidence
from install_build import install, require_digest
from releases import RELEASES, SignedArchive, download, published, published_archive
from scenarios.session import (Steps, choose_menu, close_settings, find, is_alive, kill, nodes, open_settings,
                               press, press_key, tabs, text_of)


OLD = "0.3.3"  # The last release that stays open after Install and Relaunch (#3917).
OLD_IMAGE = f"{RELEASES}/download/v{OLD}/Shaar_{OLD}_aarch64.dmg"
OLD_DIGEST = "22762d04ee2549bde77ba66e53b803715c532e269800cb79507f6b409a693756"
INSTALL, RELAUNCH = "Install Update", "Install and Relaunch"
LATER = "SPUUserUpdateChoiceDismiss"  # The button Remind Me Later.
NOTICE = "the automatic update notice is visible"
DOWNLOAD_SECONDS, RELAUNCH_SECONDS = 240, 90
DRAFT = "unsaved words"
KEYCHAIN_SERVICES = ("Shaar Safe Storage", "Ardia Safe Storage", "Chromium Safe Storage")


class UpdateSteps(Steps):
    """The steps of an update to this version."""

    def __init__(self, browser: Browser, evidence: Evidence, case: str, version: str):
        super().__init__(browser, evidence, case)
        self.version = version


def read_info(browser: Browser) -> dict:
    return plistlib.loads((browser.app / "Contents/Info.plist").read_bytes())


def stop(browser: Browser) -> None:
    """Quits, and ends the exact process if a page still holds the quit. A waiting update opens the app again."""
    for _ in range(3):
        browser.pid = browser.running()
        if not browser.pid:
            return
        if not browser.quit():
            kill(browser)
        time.sleep(8)
    raise BrowserError("The app keeps opening again")


@contextlib.contextmanager
def replaced_app(browser: Browser) -> Iterator[None]:
    """Puts the build under test back afterwards, whatever an update left in its place."""
    require_hosted_runner()
    stored = browser.app.with_name("Shaar build under test")
    stop(browser)
    browser.app.rename(stored)
    try:
        yield
    finally:
        try:
            stop(browser)
        except Exception:
            with contextlib.suppress(Exception):
                browser.stop()
        if stored.exists():
            remove(browser.app)
            stored.rename(browser.app)
            browser.info = read_info(browser)


class Feed:
    """A loopback appcast that offers an archive as a newer build. `delay` holds each answer back."""

    def __init__(self, directory: Path, archive: SignedArchive):
        self.delay = 0.0
        self.answers: list[float] = []
        feed = self

        class FeedHandler(SimpleHTTPRequestHandler):
            def do_GET(self) -> None:
                offers = self.path.startswith("/appcast.xml")
                if offers:
                    time.sleep(feed.delay)
                super().do_GET()
                if offers:
                    feed.answers.append(time.monotonic())

        handler = functools.partial(FeedHandler, directory=str(directory))
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
        origin = f"http://127.0.0.1:{self.server.server_port}"
        self.url = f"{origin}/appcast.xml"
        (directory / "appcast.xml").write_text(f"""<?xml version="1.0"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0"><channel><item>
<title>{archive.version}</title><sparkle:version>1000</sparkle:version>
<sparkle:shortVersionString>{archive.version}</sparkle:shortVersionString>
<enclosure url="{origin}/{archive.file.name}" length="{archive.file.stat().st_size}" type="application/octet-stream"
 sparkle:edSignature="{archive.signature}"/></item></channel></rss>""", encoding="utf-8")
        threading.Thread(target=self.server.serve_forever, daemon=True).start()


def forget_keychain_item() -> None:
    """macOS asks for the keychain password when an app with another signature made the item."""
    require_hosted_runner()
    for service in KEYCHAIN_SERVICES:
        subprocess.run(["security", "delete-generic-password", "-s", service], capture_output=True)


def use_feed(browser: Browser, feed: Feed) -> None:
    subprocess.run(["defaults", "write", browser.info["CFBundleIdentifier"], "SUFeedURL", "-string", feed.url],
                   check=True)


def clear_feed(browser: Browser) -> None:
    require_hosted_runner()
    subprocess.run(["defaults", "delete", browser.info["CFBundleIdentifier"], "SUFeedURL"], capture_output=True)


def start(browser: Browser, feed: Feed | None = None) -> None:
    stop(browser)
    browser.reset_profile()
    forget_keychain_item()
    browser.info = read_info(browser)
    if feed:
        use_feed(browser, feed)
    browser.launch()
    browser.skip_first_run()


def visible_text(browser: Browser) -> list[str]:
    return [text_of(node) for node in nodes(browser) if node.get("role") in ("AXStaticText", "AXButton", "AXHeading")]


def update_window_is_visible(browser: Browser) -> bool:
    """Whether the whole update window is on screen and no window of any app lies over a part of it."""
    update = find(browser, "SUUpdateAlert", "AXWindow", timeout=0)
    if not update:
        return False
    frame, screen = update["frame"], browser.desktop.screen()
    if (frame["x"] < 0 or frame["y"] < 0 or frame["x"] + frame["width"] > screen["width"]
            or frame["y"] + frame["height"] > screen["height"]):
        return False
    for window in browser.desktop.windows():
        own = window["pid"] == browser.pid
        if own and same_frame(window["frame"], frame):
            return True
        # The menu bar, the Dock and tooltips have layers of their own.
        counts = window["layer"] != TOOLTIP_LAYER if own else window["layer"] == 0
        if counts and window["alpha"] > 0 and overlap(window["frame"], frame):
            return False
    return False


def notice_comes(steps: UpdateSteps) -> bool:
    return find(steps.browser, INSTALL, "AXButton", timeout=120) is not None


def check_notice(steps: UpdateSteps) -> bool:
    """A notice behind the browser window tells nobody."""
    browser = steps.browser
    time.sleep(2)
    steps.shoot("automatic-notice")
    return steps.check(NOTICE, update_window_is_visible(browser),
                       [{key: item[key] for key in ("title", "layer", "frame")} for item in browser.windows()])


def automatic_notice(steps: UpdateSteps) -> None:
    """The app looks for updates by itself."""
    if notice_comes(steps):
        check_notice(steps)
    else:
        steps.not_tested(NOTICE, "no notice came within two minutes")


def address_field_opens(browser: Browser) -> bool:
    """Whether Command-T opens the address field. Closes it again."""
    browser.desktop.key("t", "cmd")
    opened = bool(wait_until(lambda: browser.element("command-search"), 10))
    return opened and browser.close_address_field()


def answer_notice(steps: UpdateSteps) -> None:
    """The installed build shows its notice right after the start, in front and with the keyboard. It is answered first.

    A hidden notice is recorded, then fetched from the Window menu.
    """
    browser = steps.browser
    if not notice_comes(steps):
        steps.check(NOTICE, False, "no notice came within two minutes")
        return
    if not check_notice(steps):
        choose_menu(browser, "Window", "Software Update")
    press(browser, LATER, "AXButton")
    closed = wait_until(lambda: not find(browser, "SUUpdateAlert", "AXWindow", timeout=0), 5)
    steps.shoot("notice-answered")
    steps.check("Remind Me Later closes the notice", closed)
    steps.check("after the notice, Command-T opens the address field", address_field_opens(browser))


def open_offer(steps: UpdateSteps) -> None:
    """Asks for updates in the menu. A hidden answer is recorded, then fetched from the Window menu."""
    browser = steps.browser
    choose_menu(browser, browser.info["CFBundleName"], "Check for Updates\u2026")
    offered = find(browser, INSTALL, "AXButton", timeout=40)
    time.sleep(1)
    steps.shoot("offer")
    visible = update_window_is_visible(browser)
    steps.check("Check for Updates shows the new version in a visible window",
                offered and visible and any(steps.version in text for text in visible_text(browser)),
                [text for text in visible_text(browser) if steps.version in text][:2])
    if offered and not visible:
        choose_menu(browser, "Window", "Software Update")
        time.sleep(1)
        steps.shoot("offer-from-window-menu")


def accept_update(steps: UpdateSteps) -> None:
    """From the menu to the button that replaces the app. Does not click it."""
    browser = steps.browser
    open_offer(steps)
    press(browser, INSTALL, "AXButton")
    time.sleep(2)
    steps.shoot("downloading")
    ready = find(browser, RELAUNCH, "AXButton", timeout=DOWNLOAD_SECONDS)
    steps.shoot("ready")
    if not ready:
        raise BrowserError("The update window never offered Install and Relaunch")


def wait_for_new_app(browser: Browser, old: int, timeout: float = RELAUNCH_SECONDS) -> float | None:
    """Seconds until another process of the app has a window, or None."""
    started = time.monotonic()
    if not wait_until(lambda: browser.running() not in (0, old), timeout):
        return None
    browser.pid = browser.running()
    browser.info = read_info(browser)
    wait_until(browser.window, 60)
    seconds = round(time.monotonic() - started, 1)
    time.sleep(3)
    return seconds


def check_new_app(steps: UpdateSteps, old: int, seconds: float | None, page: str | None) -> None:
    browser = steps.browser
    steps.shoot("after-relaunch")
    steps.check("a new process opens by itself", seconds is not None,
                {"old": old, "new": browser.running(), "seconds": seconds})
    if seconds is None:
        return
    window = browser.window()
    steps.check("the new app shows its window", window, window and window["frame"])
    steps.check("the app on disk is the new version", browser.info["CFBundleShortVersionString"] == steps.version,
                browser.info["CFBundleShortVersionString"])
    if page:
        steps.check("the open tab comes back", any(row.startswith(page) for row in tabs(browser)), tabs(browser))
    open_settings(browser, "about")
    steps.shoot("about")
    steps.check("About shows the new version", find(browser, steps.version, "AXStaticText"))
    close_settings(browser)


def open_kept_page(steps: UpdateSteps) -> None:
    browser = steps.browser
    browser.open("/titled.html?name=kept", "kept")
    before = read_info(browser)["CFBundleShortVersionString"]
    open_settings(browser, "about")
    steps.check("control: About shows the installed version first", find(browser, before, "AXStaticText"), before)
    close_settings(browser)


def update_with_kept_page(steps: UpdateSteps) -> None:
    browser = steps.browser
    accept_update(steps)
    old, installed = browser.running(), browser.app.stat().st_ino
    press(browser, RELAUNCH, "AXButton")
    check_new_app(steps, old, wait_for_new_app(browser, old), "Page kept")
    steps.check("the update put another copy of the app in its place", browser.app.stat().st_ino != installed)


def answer_notice_if_it_comes(steps: UpdateSteps) -> None:
    """A published version may look for updates right after its start, and then its notice has the keyboard.

    0.3.4 never showed one, 0.3.5 does.
    """
    if find(steps.browser, INSTALL, "AXButton", timeout=30) is not None:
        answer_notice(steps)


def plain_update(steps: UpdateSteps) -> None:
    open_kept_page(steps)
    automatic_notice(steps)
    update_with_kept_page(steps)


def update_after_notice(steps: UpdateSteps) -> None:
    answer_notice(steps)
    open_kept_page(steps)
    update_with_kept_page(steps)


def open_unsaved_page(browser: Browser) -> None:
    browser.open("/leave.html?name=unsaved", "unsaved")
    browser.click_page("unsaved", "draft")
    browser.desktop.type(DRAFT)
    time.sleep(1)


def stays_open(steps: UpdateSteps) -> int:
    """Install and Relaunch in the old release with an unsaved page open (#3917). Returns the process."""
    browser = steps.browser
    open_unsaved_page(browser)
    accept_update(steps)
    old = browser.running()
    press(browser, RELAUNCH, "AXButton")
    before = {item["id"] for item in browser.windows()}
    for wait in (3, 12):
        time.sleep(wait)
        steps.shoot(f"waiting-{wait}s")
    asks = find(browser, "Leave", "AXButton", timeout=1)
    steps.check(f"{OLD} stays open after Install and Relaunch, as the release note says (#3917)",
                browser.running() == old,
                {"old": old, "now": browser.running(), "asks": bool(asks),
                 "new windows": [item for item in browser.windows() if item["id"] not in before]})
    return old


def quit_old_release(steps: UpdateSteps, old: int) -> None:
    """Command-Q, then Quit in the menu, then Force Quit, until the waiting update can install."""
    browser = steps.browser
    stopped = steps.check("then Command-Q quits", browser.quit())
    if not stopped:
        press(browser, browser.info["CFBundleName"], "AXMenuBarItem")
        item = find(browser, "Quit ", "AXMenuItem", prefix=True, timeout=3)
        steps.shoot("menu")
        if item:
            browser.desktop.click(*center(item["frame"]))
        stopped = steps.check("then Quit in the menu quits", item and wait_until(lambda: not is_alive(old), 20),
                              "the menu shows Quit" if item else "the menu shows no Quit")
    if not stopped:
        browser.desktop.key("escape")
        steps.shoot("force-quit")
        kill(browser)
    check_new_app(steps, old, wait_for_new_app(browser, old), None)


def save_and_quit_old_release(steps: UpdateSteps) -> None:
    """The release note's first advice: save the page, then quit."""
    old = stays_open(steps)
    steps.browser.click_page("unsaved", "draft")
    press_key(steps.browser, "right", "cmd")
    for _ in DRAFT:
        press_key(steps.browser, "backspace")
    steps.shoot("nothing-left-to-save")
    draft_events = steps.site.events("unsaved", "draft")
    last_draft = draft_events[-1]["data"]["value"] if draft_events else None
    steps.check("clearing the draft field empties it before quitting", last_draft == "", last_draft)
    quit_old_release(steps, old)


def close_and_quit_old_release(steps: UpdateSteps) -> None:
    """The release note's second advice: close the page, then quit."""
    browser = steps.browser
    old = stays_open(steps)
    browser.close_tab()
    if find(browser, "Leave", "AXButton", timeout=5):
        steps.shoot("page-question")
        time.sleep(0.6)  # The sheet takes no yes in its first half second.
        press(browser, "Leave", "AXButton")
        time.sleep(1)
    steps.shoot("closing-the-page")
    steps.check("then Command-W closes the page", not tabs(browser), tabs(browser))
    quit_old_release(steps, old)


def update_sheet(steps: UpdateSteps) -> dict | None:
    """The app's own question about the unsaved page."""
    found = find(steps.browser, "Install the update and quit anyway?", timeout=45)
    steps.shoot("question")
    steps.check("the app asks about the unsaved page", found,
                [text for text in visible_text(steps.browser) if "unsaved" in text or "Leave" in text])
    return found


def accept_with_unsaved_page(steps: UpdateSteps) -> None:
    browser = steps.browser
    open_unsaved_page(browser)
    accept_update(steps)
    old = browser.running()
    press(browser, RELAUNCH, "AXButton")
    if update_sheet(steps):
        time.sleep(0.6)  # The sheet takes no yes in its first half second.
        press(browser, RELAUNCH, "AXButton")
    check_new_app(steps, old, wait_for_new_app(browser, old), "Unsaved page")


def postpone_with_unsaved_page(steps: UpdateSteps) -> None:
    browser = steps.browser
    open_unsaved_page(browser)
    accept_update(steps)
    old = browser.running()
    press(browser, RELAUNCH, "AXButton")
    if not update_sheet(steps):
        return
    press(browser, "Not Now", "AXButton")
    time.sleep(10)
    steps.shoot("postponed")
    steps.check("Not Now keeps the app and the page open", browser.running() == old
                and browser.site.state("unsaved"), {"old": old, "now": browser.running()})
    browser.close_tab()
    asks = find(browser, "Leave", "AXButton", timeout=5)
    steps.shoot("closing-the-page")
    if steps.check("after Not Now, Command-W shows the page's question", asks, tabs(browser)):
        press(browser, "Cancel", "AXButton")
    browser.desktop.key("q", "cmd")
    leave = find(browser, "Leave", "AXButton", timeout=10)
    steps.shoot("later-quit")
    steps.check("the next quit shows the page's own question", leave)
    if leave:
        time.sleep(0.6)  # The sheet takes no yes in its first half second.
        press(browser, "Leave", "AXButton")
    check_new_app(steps, old, wait_for_new_app(browser, old), None)


def refuse_changed_archive(steps: UpdateSteps) -> None:
    browser = steps.browser
    old, installed = browser.running(), read_info(browser)["CFBundleVersion"]
    open_offer(steps)
    press(browser, INSTALL, "AXButton")
    steps.shoot("accepted")
    refused = wait_until(lambda: next((text for text in visible_text(browser) if "improperly signed" in text), None),
                         DOWNLOAD_SECONDS, interval=1)
    steps.shoot("refused")
    steps.check("an archive that does not match its signature is refused", refused
                and not find(browser, RELAUNCH, "AXButton", timeout=1), refused or visible_text(browser)[:20])
    steps.check("the app stays as it was", browser.running() == old
                and read_info(browser)["CFBundleVersion"] == installed)


def run_case(browser: Browser, evidence: Evidence, case: str, action: Callable[[UpdateSteps], None],
             version: str, feed: Feed | None = None) -> None:
    steps = UpdateSteps(browser, evidence, case, version)
    try:
        start(browser, feed)
        action(steps)
    except BrowserError as error:
        steps.shoot("stopped")
        steps.check("the case runs to its end", False, str(error))


def accept_after_notice(steps: UpdateSteps) -> None:
    answer_notice(steps)
    accept_with_unsaved_page(steps)


def postpone_after_notice(steps: UpdateSteps) -> None:
    answer_notice(steps)
    postpone_with_unsaved_page(steps)


def update_old_release(browser: Browser, evidence: Evidence, directory: Path) -> None:
    image, version = download(OLD_IMAGE, directory), published(browser.info).bundle_version
    require_digest(image, OLD_DIGEST)
    for case, action in ((f"update {OLD} to the last release", plain_update),
                         (f"update {OLD}, save the page and quit", save_and_quit_old_release),
                         (f"update {OLD}, close the page and quit", close_and_quit_old_release)):
        with replaced_app(browser):
            install(image, browser.app.parent)
            run_case(browser, evidence, case, action, version)


def update_installed_build(browser: Browser, evidence: Evidence, archive: SignedArchive) -> None:
    """The archive may not be older than the installed build, because Sparkle refuses to install an older app."""
    case, directory = "update the installed build", archive.file.parent
    feed = Feed(directory, archive)
    changed_directory = directory / "changed"
    changed_directory.mkdir()
    changed = changed_directory / archive.file.name
    changed.write_bytes(archive.file.read_bytes() + b"\0")
    cases = ((f"{case}", update_after_notice, feed),
             (f"{case} with an unsaved page", accept_after_notice, feed),
             (f"{case}, not now", postpone_after_notice, feed),
             ("update with a changed archive", refuse_changed_archive,
              Feed(changed_directory, replace(archive, file=changed))))
    stored = directory / "Shaar build under test.zip"
    subprocess.run(["ditto", "-c", "-k", "--keepParent", browser.app, stored], check=True)
    for name, action, source in cases:
        with replaced_app(browser):
            subprocess.run(["ditto", "-x", "-k", stored, browser.app.parent], check=True)
            run_case(browser, evidence, name, action, archive.version, source)


def run(browser: Browser, evidence: Evidence) -> None:
    try:
        with tempfile.TemporaryDirectory() as name:
            if "SUFeedURL" not in browser.info:
                evidence.not_tested("update the installed build", "Install and Relaunch",
                                    "a candidate has no update feed and no release signature")
                return
            update_old_release(browser, evidence, Path(name))
            browser.info = read_info(browser)
            update_installed_build(browser, evidence, published_archive(browser.info, Path(name)))
    finally:
        clear_feed(browser)
