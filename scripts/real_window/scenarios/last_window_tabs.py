# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Closing the last regular window keeps its tabs and selected Space across reopen, restart, and links (#4638)."""

from __future__ import annotations

import json
from pathlib import Path
import re
import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from scenarios.links_and_mini_windows import open_link
from scenarios.open_from_other_apps import click_own_dock_icon, close_mini_windows
from scenarios.private_windows import (close_window as close_private_window, open_private_window,
                                       open_privately, private_windows)
from scenarios.profiles import (SECOND_PROFILE, SECOND_SPACE, create_profile, create_space,
                                header, switch_space)
from scenarios.session import RESTORE, Steps, find, kill, pin_tab, press, text_of
from tabs import titles as tabs, typing_again


WORK_SPACE = "Work"
BROWSER_WINDOW = "sidebar.leading"
TIMESTAMP_PATTERN = re.compile(r"\d{1,2}:\d{2}|ago|just now|minute|second|today|yesterday", re.IGNORECASE)


def wait_for_regular_window(steps: Steps, timeout: float = 15) -> None:
    browser = steps.browser
    if not wait_until(lambda: bool(browser.ordinary_windows()) and bool(browser.element(BROWSER_WINDOW)), timeout):
        steps.shoot("no-regular-window")
        raise BrowserError("No regular browser window appeared")
    time.sleep(1.5)


def close_last_regular_window(steps: Steps) -> None:
    browser = steps.browser
    steps.desktop.key("w", "cmd+shift")
    if not wait_until(lambda: not browser.ordinary_windows(), 10):
        steps.shoot("window-did-not-close")
        raise BrowserError("Shift-Command-W did not close the last regular window")
    time.sleep(1.5)


def open_named_tabs(browser: Browser, *names: str) -> list[str]:
    for name in names:
        browser.open(f"/titled.html?name={name}", name)
    time.sleep(1.5)
    return tabs(browser)


def has_all_pages(shown: list[str], pages: tuple[str, ...]) -> bool:
    return all(any(f"Page {page}" in title for title in shown) for page in pages)


def select_for_setup(steps: Steps, name: str) -> None:
    """Check the same precondition whether or not the previous case left this Space selected."""
    label = f"{name} is selected for setup"
    current = header(steps.browser)
    if current.startswith(name):
        steps.check(label, True, current)
    else:
        switch_space(steps, name, check_name=label)


def ensure_work_tabs(steps: Steps) -> None:
    """Ensures Work is selected with work-a and work-b open so each case runs independently even after a prior failure."""
    browser = steps.browser
    select_for_setup(steps, WORK_SPACE)
    shown = tabs(browser)
    for name in ("work-a", "work-b"):
        if not any(f"Page {name}" in title for title in shown):
            browser.open(f"/titled.html?name={name}", name)
    time.sleep(1)


def workspace_file(browser: Browser) -> Path:
    return browser.data_directories()[0] / "workspace.json"


def clear_ordinary_tabs_on_disk(browser: Browser) -> bool:
    """Removes ordinary tabs from workspace.json while keeping rolling backups intact to simulate unexpected loss."""
    path = workspace_file(browser)
    if not path.is_file():
        return False
    data = json.loads(path.read_text(encoding="utf-8"))
    removed = 0
    for window in data.get("windows", []):
        session = window.get("session", {})
        for space in session.get("spaces", []):
            kept = [tab for tab in space.get("tabs", []) if tab.get("isPinned")]
            removed += len(space.get("tabs", [])) - len(kept)
            space["tabs"] = kept
            space["selectedTabID"] = kept[0]["id"] if kept else None
    path.write_text(json.dumps(data), encoding="utf-8")
    return removed > 0


def reopen_via_dock(steps: Steps) -> tuple[str, str]:
    """Close last regular window -> reopen via Dock restores all tabs and selected Space."""
    browser = steps.browser
    browser.start_clean()
    initial_header = header(browser)
    first_space = initial_header.split("\n")[0].partition(", Profile:")[0].partition("Profile:")[0].strip(", ") or "Personal"
    first_profile = initial_header.partition("Profile: ")[2].strip()
    open_named_tabs(browser, "home-a", "home-b")

    create_space(steps, WORK_SPACE, first_profile)
    open_named_tabs(browser, "work-a", "work-b")
    steps.shoot("before-dock-close")

    close_last_regular_window(steps)
    click_own_dock_icon(steps)
    wait_for_regular_window(steps)
    steps.shoot("after-dock-reopen")

    shown = tabs(browser)
    steps.check("Dock reopen keeps the selected Space", header(browser).startswith(WORK_SPACE), header(browser))
    steps.check("Dock reopen restores all tabs of the selected Space",
                has_all_pages(shown, ("work-a", "work-b")), shown)

    switch_space(steps, first_space)
    first_shown = tabs(browser)
    steps.check("Dock reopen restores tabs of the other Space too",
                has_all_pages(first_shown, ("home-a", "home-b")), first_shown)
    switch_space(steps, WORK_SPACE)
    return first_space, first_profile


def quit_and_start_after_close(steps: Steps) -> None:
    """Close last regular window -> quit -> start restores all tabs and selected Space."""
    browser = steps.browser
    ensure_work_tabs(steps)
    close_last_regular_window(steps)
    steps.check("Shaar quits with no open window", browser.quit(require_frontmost=False))
    browser.launch()
    wait_for_regular_window(steps)
    steps.shoot("after-quit-start")

    shown = tabs(browser)
    steps.check("Quit and start keeps the selected Space", header(browser).startswith(WORK_SPACE), header(browser))
    steps.check("Quit and start restores all tabs of the closed last window",
                has_all_pages(shown, ("work-a", "work-b")), shown)


def external_link_after_close(steps: Steps) -> None:
    """Close last regular window -> open external link restores all tabs and opens the link."""
    browser = steps.browser
    ensure_work_tabs(steps)
    close_last_regular_window(steps)
    started = open_link(steps, "external-one")
    loaded = bool(browser.site.wait("external-one", "load", since=started, timeout=20))
    time.sleep(2)
    close_mini_windows(steps)
    wait_for_regular_window(steps)
    steps.shoot("after-external-link")

    shown = tabs(browser)
    steps.check("external link loads after last window was closed", loaded)
    steps.check("external link reopen restores all tabs of the closed last window",
                has_all_pages(shown, ("work-a", "work-b")), shown)


def empty_window_does_not_wipe_saved(steps: Steps) -> None:
    """An empty (pinned-only) window closing after a populated window does not wipe saved tabs."""
    browser = steps.browser
    ensure_work_tabs(steps)
    pin_tab(steps, "Page work-a")
    time.sleep(1)
    # Open a second regular window (0 ordinary tabs, only the inherited pinned tab).
    before_count = len(browser.ordinary_windows())
    steps.desktop.key("n", "cmd")
    if not wait_until(lambda: len(browser.ordinary_windows()) == before_count + 1, 10):
        raise BrowserError("Command-N did not open a second regular window")
    time.sleep(1.5)
    # Cycle back to the populated window and close it first so its ordinary tabs are saved.
    steps.desktop.key("`", "cmd")
    time.sleep(1)
    steps.desktop.key("w", "cmd+shift")
    if not wait_until(lambda: len(browser.ordinary_windows()) == before_count, 10):
        raise BrowserError("Closing the populated window did not leave one window")
    time.sleep(1.5)
    # Now close the remaining empty (pinned-only) window. It must not overwrite last-closed-window.json.
    close_last_regular_window(steps)

    click_own_dock_icon(steps)
    wait_for_regular_window(steps)
    steps.shoot("after-empty-window-close")
    shown = tabs(browser)
    steps.check("empty pinned-only window did not wipe saved ordinary tabs",
                has_all_pages(shown, ("work-b",)), shown)

    # Close twice in a row (reopen via Command-N after closing again) still keeps the tabs.
    close_last_regular_window(steps)
    steps.desktop.key("n", "cmd")
    wait_for_regular_window(steps)
    steps.shoot("after-second-close-reopen")
    shown_again = tabs(browser)
    steps.check("closing twice in a row still keeps saved tabs",
                has_all_pages(shown_again, ("work-b",)), shown_again)


def multiple_spaces_and_profiles(steps: Steps) -> None:
    """Multiple Spaces and Profiles are preserved when closing the last window and reopening."""
    browser = steps.browser
    create_profile(steps)
    create_space(steps, SECOND_SPACE, SECOND_PROFILE)
    open_named_tabs(browser, "office-a", "office-b")
    steps.shoot("multi-profile-before-close")

    close_last_regular_window(steps)
    steps.check("Shaar quits with multiple profiles saved", browser.quit(require_frontmost=False))
    browser.launch()
    wait_for_regular_window(steps)
    steps.shoot("multi-profile-after-relaunch")

    shown = tabs(browser)
    steps.check("second profile Space stays selected after close and relaunch",
                header(browser).startswith(SECOND_SPACE) and SECOND_PROFILE in header(browser), header(browser))
    steps.check("second profile Space tabs are restored",
                has_all_pages(shown, ("office-a", "office-b")), shown)

    switch_space(steps, WORK_SPACE)
    work_shown = tabs(browser)
    steps.check("first profile Space tabs are preserved too",
                has_all_pages(work_shown, ("work-b",)), work_shown)
    switch_space(steps, SECOND_SPACE)


def private_window_never_returns(steps: Steps) -> None:
    """Closing a private window never brings it back on Dock reopen, Command-N, or relaunch."""
    browser = steps.browser
    open_private_window(steps)
    open_privately(steps, "/titled.html?name=secret-one", "secret-one")
    steps.shoot("private-open")
    close_private_window(steps)
    steps.check("private window closed", private_windows(browser) == 0)

    close_last_regular_window(steps)
    steps.check("Shaar quits after private window closed", browser.quit(require_frontmost=False))
    browser.launch()
    wait_for_regular_window(steps)
    steps.shoot("after-private-relaunch")

    shown = tabs(browser)
    steps.check("no private window returns after relaunch", private_windows(browser) == 0)
    steps.check("private page does not appear in regular tabs",
                not any("secret-one" in title for title in shown), shown)


def restart_and_crash_recovery(steps: Steps) -> None:
    """Clean restart keeps tabs; unexpected tab loss shows recovery notice with tab count and timestamp."""
    browser = steps.browser
    select_for_setup(steps, SECOND_SPACE)
    if not has_all_pages(tabs(browser), ("office-a", "office-b")):
        open_named_tabs(browser, "office-a", "office-b")
    # Clean restart with open window (update/app relaunch path).
    steps.check("Shaar quits cleanly with open window", browser.quit())
    browser.launch()
    wait_for_regular_window(steps)
    steps.shoot("after-clean-restart")
    steps.check("clean restart preserves selected Space and tabs",
                header(browser).startswith(SECOND_SPACE) and has_all_pages(tabs(browser), ("office-a", "office-b")),
                {"header": header(browser), "tabs": tabs(browser)})

    # Unexpected loss / crash recovery path.
    open_named_tabs(browser, "crash-a", "crash-b", "crash-c")
    time.sleep(3)
    kill(browser)
    shrunk = clear_ordinary_tabs_on_disk(browser)
    steps.check("control: simulated unexpected tab loss on disk", shrunk)

    browser.launch()
    wait_for_regular_window(steps)
    time.sleep(2)
    steps.shoot("crash-recovery-notice")

    has_button = bool(browser.element(RESTORE))
    steps.check("recovery notice appears after unexpected tab loss", has_button)
    banner = find(browser, "Previous session available", "AXStaticText", prefix=True, timeout=3)
    banner_text = text_of(banner) if banner else ""
    steps.check("recovery notice shows tab count and timestamp",
                bool(banner_text) and bool(re.search(r"\d+\s+tab", banner_text))
                and bool(TIMESTAMP_PATTERN.search(banner_text)),
                banner_text)
    if has_button:
        press(browser, RESTORE, "AXButton")
        time.sleep(3)
        steps.shoot("crash-recovery-restored")
        restored = tabs(browser)
        steps.check("Restore Session brings back the missing tabs",
                    has_all_pages(restored, ("crash-a", "crash-b", "crash-c")), restored)


def close_slow_window_and_reopen_fast(steps: Steps) -> None:
    """Close last window while a page ends slowly (~400ms), then click Dock and open a link within 200ms."""
    browser = steps.browser
    ensure_work_tabs(steps)
    browser.open("/leave.html?name=slow-dock&wait=400", "slow-dock")
    browser.click_page("slow-dock", "draft")
    time.sleep(0.5)

    # Close and click Dock within 200ms while the closing page is still ending off-screen.
    steps.desktop.key("w", "cmd+shift")
    time.sleep(0.15)
    click_own_dock_icon(steps)
    wait_for_regular_window(steps)
    steps.shoot("after-fast-dock-reopen")
    shown_dock = tabs(browser)
    steps.check("fast Dock reopen within 200ms keeps all tabs of the closing window",
                has_all_pages(shown_dock, ("work-a", "work-b")), shown_dock)

    # Repeat with an external link from another app within 200ms of closing the last window.
    ensure_work_tabs(steps)
    browser.open("/leave.html?name=slow-link&wait=400", "slow-link")
    browser.click_page("slow-link", "draft")
    time.sleep(0.5)
    steps.desktop.key("w", "cmd+shift")
    time.sleep(0.15)
    started = open_link(steps, "fast-external")
    loaded = bool(browser.site.wait("fast-external", "load", since=started, timeout=20))
    time.sleep(2)
    close_mini_windows(steps)
    wait_for_regular_window(steps)
    steps.shoot("after-fast-external-link")
    shown_link = tabs(browser)
    steps.check("fast external link loads while last window was closing", loaded)
    steps.check("fast external link within 200ms keeps all tabs of the closing window",
                has_all_pages(shown_link, ("work-a", "work-b")), shown_link)


def run(browser: Browser, evidence: Evidence) -> None:
    steps = Steps(browser, evidence, "last window tabs")
    with typing_again(steps):
        reopen_via_dock(Steps(browser, evidence, "reopen via Dock"))
        close_slow_window_and_reopen_fast(Steps(browser, evidence, "fast reopen while closing"))
        quit_and_start_after_close(Steps(browser, evidence, "quit and start"))
        external_link_after_close(Steps(browser, evidence, "external link"))
        empty_window_does_not_wipe_saved(Steps(browser, evidence, "empty window guard"))
        multiple_spaces_and_profiles(Steps(browser, evidence, "spaces and profiles"))
        private_window_never_returns(Steps(browser, evidence, "private window isolation"))
        restart_and_crash_recovery(Steps(browser, evidence, "restart and crash recovery"))
