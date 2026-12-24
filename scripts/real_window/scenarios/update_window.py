# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The Software Update window: in front when it opens, and the keyboard goes back to the browser (#3989).

A candidate has no update feed. Here a copy of it gets a loopback feed that offers a higher build
number, a public key made for this run, and a new ad-hoc signature. Nothing is installed, so no
release key is needed. A release already has a feed and keeps its signature.

Each launch finds the update in one of three ways: while the launch splash and then first-run setup
cover the screen, while only the splash does, or after the browser window is already in use.
"""

from __future__ import annotations

from collections.abc import Iterator
import contextlib
from pathlib import Path
import plistlib
import subprocess
import tempfile
import time

from browser import Browser, BrowserError
from desktop import center, require_hosted_runner, wait_until, walk
from evidence import Evidence
from releases import SignedArchive
from scenarios.session import Steps, choose_menu, find, press
from scenarios.update import (Feed, clear_feed, forget_keychain_item, read_info, replaced_app, stop,
                              update_window_is_visible, use_feed)


MENU_ITEM = "Check for Updates\u2026"
BROWSER_WINDOW = "sidebar.leading"
# The splash ends after 2 to 9 seconds, so an answer after 25 finds the browser window open.
LATE_ANSWER_SECONDS = 25
SIGN = """import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
let archive = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
print(key.publicKey.rawRepresentation.base64EncodedString())
print(try key.signature(for: archive).base64EncodedString())
"""


def make_feed(directory: Path) -> tuple[Feed, str]:
    """A feed with a placeholder archive, and the public key that belongs to it. The private key is never stored."""
    served = directory / "feed"
    served.mkdir()
    archive = served / "placeholder.zip"
    archive.write_bytes(b"This update is offered and never installed.")
    script = directory / "sign.swift"
    script.write_text(SIGN, encoding="utf-8")
    public_key, signature = subprocess.run(["xcrun", "swift", script, archive], check=True, capture_output=True,
                                           text=True).stdout.split()
    return Feed(served, SignedArchive(archive, signature, "1000.0")), public_key


@contextlib.contextmanager
def app_with_feed(browser: Browser, public_key: str) -> Iterator[None]:
    """Puts a copy that looks for updates in the place of a build that does not."""
    if "SUFeedURL" in browser.info:
        yield
        return
    source = browser.app.with_name("Shaar build under test")
    with replaced_app(browser):
        subprocess.run(["ditto", source, browser.app], check=True)
        information = browser.app / "Contents/Info.plist"
        # The app wants an HTTPS feed in its bundle. Sparkle's own preference then names the loopback feed.
        information.write_bytes(plistlib.dumps({
            **plistlib.loads(information.read_bytes()), "SUFeedURL": "https://127.0.0.1/appcast.xml",
            "SUPublicEDKey": public_key, "SUEnableAutomaticChecks": True, "SUEnableInstallerLauncherService": True}))
        subprocess.run(["codesign", "--force", "--timestamp=none", "--sign", "-", browser.app], check=True)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", browser.app], check=True)
        browser.info = read_info(browser)
        forget_keychain_item()
        try:
            yield
        finally:
            stop(browser)
            forget_keychain_item()


def launch(steps: Steps, feed: Feed, first_run: bool, delay: float = 0) -> None:
    """Starts the app as if it never looked for updates, and waits until the splash is gone."""
    require_hosted_runner()
    browser = steps.browser
    stop(browser)
    if first_run:
        browser.reset_profile()
    subprocess.run(["defaults", "delete", browser.info["CFBundleIdentifier"], "SULastCheckTime"], capture_output=True)
    use_feed(browser, feed)
    feed.delay = delay
    feed.answers.clear()
    subprocess.run(["open", "-a", browser.app], check=True)
    browser.pid = wait_until(browser.running, 30)
    # Where macOS reduces motion, the splash lasts only two seconds.
    splash = wait_until(browser.floating_windows, 30)
    others = [item["title"] for item in browser.windows() if item["layer"] == 0 and item["title"] != "Software Update"]
    steps.shoot("splash")
    steps.check("control: the launch splash comes first", splash and not others, others)
    expected = "Skip Setup" if first_run else BROWSER_WINDOW
    if not wait_until(lambda: not browser.floating_windows() and browser.element(expected), 40, interval=0.5):
        raise BrowserError(f"{expected!r} did not appear after the launch splash")


def is_open(browser: Browser) -> bool:
    return find(browser, "SUUpdateAlert", "AXWindow", timeout=0) is not None


def window_order(browser: Browser) -> list[str]:
    """Titles of the app's windows from front to back, for the report."""
    return [item["title"] or f"layer {item['layer']}" for item in browser.windows()]


def check_in_front(steps: Steps, name: str, image: str) -> None:
    """Also fetches a hidden window, so that the rest of the launch can go on."""
    browser = steps.browser
    opened = bool(wait_until(lambda: is_open(browser), 20, interval=0.5))
    time.sleep(2)
    steps.shoot(image)
    update = find(browser, "SUUpdateAlert", "AXWindow", timeout=0)
    visible = update_window_is_visible(browser)
    steps.check(name, visible and update and update.get("main"),
                {"open": opened, "nothing over it": visible, "main": bool(update and update.get("main")),
                 "front to back": window_order(browser)})
    if not opened:
        raise BrowserError("The update window did not open")
    if not visible:
        choose_menu(browser, "Window", "Software Update")
        time.sleep(1)


def check_for_updates(steps: Steps) -> None:
    """Chooses the menu item. A click that does not open the menu is recorded and repeated once."""
    browser = steps.browser
    try:
        choose_menu(browser, browser.info["CFBundleName"], MENU_ITEM)
    except BrowserError:
        steps.shoot("menu-closed")
        steps.not_tested("the menu opens on the first click", "the menu showed no item and was opened again")
        choose_menu(browser, browser.info["CFBundleName"], MENU_ITEM)


def cover_update_window(steps: Steps) -> None:
    """Clicks on the browser window beside the update window, in the page and then in an empty part of the toolbar."""
    browser = steps.browser
    window = browser.window()
    frame, title = window["frame"], window["title"]
    places = {"page": (frame["x"] + frame["width"] - 30, center(frame)[1]),
              "toolbar": (frame["x"] + 290, frame["y"] + 16)}
    started, clicked = time.monotonic(), []
    for place, point in places.items():
        if update_window_is_visible(browser):
            browser.desktop.click(*point)
            clicked.append(place)
            time.sleep(1.5)
    covered = not update_window_is_visible(browser)
    steps.shoot("after-clicks-on-browser")
    steps.check("a click on the browser window beside the update window brings it to the front",
                covered and len(clicked) == 1,
                {"clicked": clicked, "covered": covered, "front to back": window_order(browser),
                 "clicks the page got": len(browser.site.events(title.removeprefix("Page "), "mousedown", since=started)),
                 "app is frontmost": browser.desktop.session()["frontmostPID"] == browser.pid})
    if not covered:
        choose_menu(browser, "Window", title)
        time.sleep(1)
        steps.shoot("browser-from-window-menu")
    steps.check("control: the browser window lies over the update window",
                is_open(browser) and not update_window_is_visible(browser), window_order(browser))


def close_update_window(steps: Steps, with_button: bool) -> None:
    browser = steps.browser
    if with_button:
        press(browser, "SPUUserUpdateChoiceDismiss", "AXButton")
    else:
        window = find(browser, "SUUpdateAlert", "AXWindow")
        browser.desktop.click(*center(next(node["frame"] for node in walk(window or {})
                                           if node.get("subrole") == "AXCloseButton")))
    if not wait_until(lambda: not is_open(browser), 5):
        raise BrowserError("The update window did not close")
    time.sleep(1)


def check_typing(steps: Steps, name: str, shortcut: str, text: str) -> bool:
    """Shortcut and text without a click first, so only the window that has the keyboard can get them."""
    browser = steps.browser
    browser.desktop.key(shortcut, "cmd")
    opened = bool(wait_until(lambda: browser.element("command-search"), 10))
    browser.desktop.type(text)
    time.sleep(1)
    steps.shoot(f"typed-after-command-{shortcut}")
    field = browser.element("command-search") or {}
    return steps.check(name, field.get("value", "").startswith(text),
                       {"field opened": opened, "typed": text, "field": field.get("value", "")})


def check_keyboard(steps: Steps, page: str) -> None:
    browser = steps.browser
    address = f"{browser.site.origin}/titled.html?name={page}"
    if check_typing(steps, "after closing it, typing reaches the launcher", "t", address):
        started = time.monotonic()
        browser.desktop.key("return")
        steps.check("the typed address opens", browser.site.wait(page, "load", since=started, timeout=20))
        time.sleep(1)
    else:
        browser.desktop.key("escape")
        browser.give_keyboard_back()


def rest_of_launch(steps: Steps, number: int, page: str) -> None:
    """From an open update window in front: the menu, the two ways to close it, and the keyboard."""
    browser = steps.browser
    cover_update_window(steps)
    check_for_updates(steps)
    check_in_front(steps, "Check for Updates brings the waiting window to the front", "fetched")
    close_update_window(steps, with_button=number % 2 == 1)
    check_keyboard(steps, page)
    check_for_updates(steps)
    check_in_front(steps, "Check for Updates opens its window in front", "asked")
    close_update_window(steps, with_button=number % 2 == 0)
    check_typing(steps, "after closing it, typing reaches the address field", "l", "typed words")
    browser.desktop.key("escape")


def found_during_first_run(steps: Steps, feed: Feed) -> None:
    browser = steps.browser
    launch(steps, feed, first_run=True)
    time.sleep(2)
    steps.shoot("first-run")
    steps.check("control: the update is known before first-run setup ends", feed.answers and
                browser.element("Skip Setup"), {"answers": len(feed.answers), "windows": window_order(browser)})
    browser.skip_first_run()
    check_in_front(steps, "the automatic notice is in front and fully visible", "notice")


def found_during_splash(steps: Steps, feed: Feed) -> None:
    launch(steps, feed, first_run=False)
    steps.check("control: the update is known when the browser window appears", feed.answers)
    check_in_front(steps, "the automatic notice is in front and fully visible", "notice")


def found_later(steps: Steps, feed: Feed) -> None:
    """Sparkle holds a notice that comes while the app is in use until the person returns to the app."""
    browser = steps.browser
    launch(steps, feed, first_run=False, delay=LATE_ANSWER_SECONDS)
    press(browser, browser.info["CFBundleName"], "AXMenuBarItem")
    item = find(browser, MENU_ITEM, "AXMenuItem") or {}
    steps.shoot("menu-during-check")
    browser.desktop.key("escape")
    steps.check("control: the browser window is open before the answer", not feed.answers and
                browser.element(BROWSER_WINDOW), {"Check for Updates can be chosen": item.get("enabled")})
    if not wait_until(lambda: feed.answers, LATE_ANSWER_SECONDS + 10):
        raise BrowserError("The app did not ask the feed")
    time.sleep(4)
    steps.shoot("answered")
    print(f"After the late answer, before leaving the app: {window_order(browser)}", flush=True)
    feed.delay = 0
    subprocess.run(["open", "-a", "Finder"], check=True)
    wait_until(lambda: browser.desktop.session()["frontmostPID"] != browser.pid, 5)
    time.sleep(1)
    browser.bring_to_front()
    check_in_front(steps, "the automatic notice is in front and fully visible", "notice")


# How each update is found, and how many launches repeat it.
WAYS = {"first run": (found_during_first_run, 5), "splash": (found_during_splash, 5), "later": (found_later, 2)}


def run(browser: Browser, evidence: Evidence) -> None:
    try:
        with tempfile.TemporaryDirectory() as name:
            feed, public_key = make_feed(Path(name))
            with app_with_feed(browser, public_key):
                for way, (find_update, launches) in WAYS.items():
                    for number in range(1, launches + 1):
                        steps = Steps(browser, evidence, f"update window, {way} {number}")
                        try:
                            find_update(steps, feed)
                            rest_of_launch(steps, number, f"{way.replace(' ', '-')}-{number}")
                        except BrowserError as error:
                            steps.shoot("stopped")
                            steps.check("the launch runs to its end", False, str(error))
    finally:
        clear_feed(browser)
        forget_keychain_item()
