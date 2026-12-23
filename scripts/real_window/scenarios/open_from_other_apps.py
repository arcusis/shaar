# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Files and links that Finder and the Dock hand to Shaar (#4030, #3993, #4060).

0.3.4 shows an alert that it cannot open the file, and no tab opens. Web links, the PDF that keeps
its app, and the Dock icon with windows open work in 0.3.4 too: they guard what must stay.
finder_open_with covers Open With itself, and save_and_open covers Open File.
In 0.3.4 Settings says that Shaar could not become the default browser, although it did (#4035).
"""

from __future__ import annotations

from pathlib import Path
import plistlib
import shutil
import subprocess
import time

from browser import Browser, BrowserError
from desktop import PROMPT_OWNERS, center, wait_until, walk
from evidence import Evidence
from scenarios.finder_open_with import dismiss_app_alerts, has_error_dialog, make_single_page_pdf
from scenarios.launch_shortcuts import BROWSER_WINDOW
from scenarios.save_and_open import LOCAL_COLOUR, SECOND_LOCAL_COLOUR, check_file_page, write_pages
from scenarios.session import close_settings, open_settings
from scenarios.upload import close_finder, finder_window
from steps import Case, click_dock_icon, run_cases
from tabs import quit_app, tab_count


FOLDER = Path.home() / "Shaar files from other apps"
DIFFICULT_NAME = "עמוד 100% ready #1.html"
MINI_WINDOW = "Mini window"
DEFAULT_ERROR = "Could not set the default browser."


def write_page(name: str, file: str, text: str, colour: tuple[int, int, int] = LOCAL_COLOUR) -> Path:
    return write_pages(FOLDER / name, {file: text}, {file: colour})


def open_with_shaar(case: Case, file: Path) -> None:
    """What Open With in Finder does: the running or starting app receives the file."""
    subprocess.run(["open", "-a", case.browser.app, file], check=True)


def double_click(case: Case, file: Path) -> None:
    finder, place = finder_window(case, file.parent, file.name)
    case.desktop.click(*place, 2)
    time.sleep(3)
    case.look("after-the-double-click")
    front = case.desktop.session()["frontmostPID"]
    close_finder(case, finder)
    case.desktop.activate(front)
    time.sleep(1)


def click_own_dock_icon(case: Case) -> None:
    if not click_dock_icon(case, case.browser.info["CFBundleName"]):
        raise BrowserError("The Dock shows no icon of the app")
    time.sleep(2)


def check_no_alert(case: Case) -> None:
    alerts = has_error_dialog(case.browser)
    case.check("no alert appears", not alerts, alerts)
    dismiss_app_alerts(case.browser)


def difficult_name(case: Case) -> None:
    tabs = tab_count(case.browser)
    open_with_shaar(case, write_page("difficult", DIFFICULT_NAME, "Page with a difficult name"))
    check_file_page(case, "Page with a difficult name", LOCAL_COLOUR, reload_on_failure=False)
    case.check("one tab is added", tab_count(case.browser) == tabs + 1, [tabs, tab_count(case.browser)])
    check_no_alert(case)


def minimized_window(case: Case) -> None:
    window = case.browser.window()["id"]
    button = next((node for node in walk(case.desktop.tree(case.browser.pid))
                   if node.get("subrole") == "AXMinimizeButton" and "frame" in node), None)
    if not button:
        raise BrowserError("The window has no minimize button")
    case.desktop.click(*center(button["frame"]))
    if not wait_until(lambda: not case.browser.ordinary_windows(), 6):
        raise BrowserError("The window did not minimize")
    open_with_shaar(case, write_page("minimized", "tide.html", "Page for a minimized window", SECOND_LOCAL_COLOUR))
    back = bool(wait_until(lambda: any(item["id"] == window for item in case.browser.ordinary_windows()), 10))
    case.check("the minimized window comes back", back)
    if back:
        check_file_page(case, "Page for a minimized window", SECOND_LOCAL_COLOUR, reload_on_failure=False)
    check_no_alert(case)
    if not back:
        click_own_dock_icon(case)


def pdf_keeps_its_app(case: Case) -> None:
    folder = FOLDER / "pdf"
    folder.mkdir()
    file = folder / "tide-table.pdf"
    make_single_page_pdf(file, (0.2, 0.5, 0.8), "Tide table")
    tabs = tab_count(case.browser)
    double_click(case, file)
    preview = (case.desktop.call("pid", "com.apple.Preview") or [0])[0]
    titles = [item["title"] for item in case.desktop.windows(preview)] if preview else []
    case.check("a double-clicked PDF still opens in Preview", any("tide-table" in title for title in titles), titles)
    case.check("Shaar gets no tab for it", tab_count(case.browser) == tabs, [tabs, tab_count(case.browser)])
    if preview:
        case.desktop.activate(preview)
        time.sleep(0.5)
        case.desktop.key("q", "cmd")
    case.browser.bring_to_front()


def answer_default_browser(case: Case, start: str) -> bool:
    """Presses the button that starts like this in the question of macOS: Use "Shaar", or Keep the other one."""
    def button() -> dict | None:
        owners = {item["pid"] for item in case.desktop.windows() if item["owner"] in PROMPT_OWNERS}
        return next((node for pid in owners for node in walk(case.desktop.tree(pid)) if node.get("role") == "AXButton"
                     and "frame" in node and (node.get("title") or node.get("label") or "").startswith(start)), None)

    found = wait_until(button, 10, 0.3)
    if found:
        case.look("default-browser-question")
        case.desktop.click(*center(found["frame"]))
    return bool(found)


def web_page_opens(case: Case, name: str, page: str, action: list[object] | Path) -> None:
    """The action is a command, or a file to double-click. The page itself reports that it loaded."""
    started = time.monotonic()
    if isinstance(action, Path):
        double_click(case, action)
    else:
        subprocess.run(action, check=True)
    loaded = case.site.wait(page, "load", since=started, timeout=15)
    case.look(page)
    case.check(name, bool(loaded) and case.desktop.session()["frontmostPID"] == case.browser.pid)


def refuse_default(case: Case) -> None:
    """The control for the message: after a refusal Settings has to say that it could not be set."""
    open_settings(case.browser, "general")
    case.browser.click_control("Make Default")
    if not answer_default_browser(case, "Keep"):
        raise BrowserError("macOS did not ask about the default browser")
    said = bool(wait_until(lambda: case.browser.element(DEFAULT_ERROR), 5, 0.3))
    case.look("refused")
    case.check("control: Settings says that it could not be set after a refusal", said)
    close_settings(case.browser)
    quit_app(case)
    case.browser.launch()


def make_default(case: Case) -> bool:
    """Uses the button in Settings, then reads the state that Settings shows when it opens again."""
    open_settings(case.browser, "general")
    case.browser.click_control("Make Default")
    answer_default_browser(case, "Use")
    time.sleep(3)
    said = case.browser.element(DEFAULT_ERROR)
    case.look("made-default")
    case.check("Settings shows no error after Shaar became the default browser",
               bool(case.browser.element("Default")) and not said, said)
    dismiss_app_alerts(case.browser)
    case.browser.bring_to_front()
    close_settings(case.browser)
    open_settings(case.browser, "general")
    chosen = bool(wait_until(lambda: case.browser.element("Default"), 5, 0.3))
    case.look("settings")
    close_settings(case.browser)
    return chosen


def default_browser(case: Case) -> None:
    if not make_default(case):
        case.not_tested("double-clicked files and links open in Shaar as the default browser",
                        "Settings does not show Shaar as the default browser")
        return
    double_click(case, write_page("default", "gull.html", "Page opened by a double-click"))
    check_file_page(case, "Page opened by a double-click", LOCAL_COLOUR, reload_on_failure=False)
    check_no_alert(case)
    address = f"{case.site.origin}/titled.html?name="
    web_page_opens(case, "a web link from another app opens in Shaar", "from-a-link", ["open", address + "from-a-link"])
    folder = FOLDER / "link"
    folder.mkdir()
    link = folder / "harbour.webloc"
    link.write_bytes(plistlib.dumps({"URL": address + "from-a-file"}))
    web_page_opens(case, "a double-clicked .webloc file opens its page in Shaar", "from-a-file", link)


def window_places(case: Case) -> list[tuple[int, dict]]:
    return [(item["id"], item["frame"]) for item in case.browser.ordinary_windows()]


def mini_windows(case: Case) -> list[dict]:
    return [item for item in case.browser.ordinary_windows() if item["title"] == MINI_WINDOW]


def press_red_button(case: Case, window: int) -> None:
    """Clicks the red button of this mini window."""
    case.browser.bring_window_forward(window)
    button = next((node for shown in case.desktop.tree(case.browser.pid).get("children", [])
                   if shown.get("title") == MINI_WINDOW for node in walk(shown)
                   if node.get("subrole") == "AXCloseButton" and "frame" in node), None)
    if not button:
        raise BrowserError("The mini window has no close button")
    case.desktop.click(*center(button["frame"]))


def close_mini_windows(case: Case) -> None:
    """Links from other apps open in mini windows. This closes them, one after the other."""
    for window in mini_windows(case):
        press_red_button(case, window["id"])
        if not wait_until(lambda: all(item["id"] != window["id"] for item in mini_windows(case)), 6):
            raise BrowserError("The mini window did not close")
    case.browser.bring_to_front()


def dock_icon(case: Case) -> None:
    close_mini_windows(case)
    case.desktop.key("n", "cmd")
    if not wait_until(lambda: len(case.browser.ordinary_windows()) == 2, 10):
        raise BrowserError("Command-N opened no window")
    time.sleep(1)
    before = window_places(case)
    click_own_dock_icon(case)
    case.look("two-windows")
    case.check("with windows open, the Dock icon rearranges nothing", window_places(case) == before,
               {"before": before, "after": window_places(case)})
    for remaining in (1, 0):
        case.desktop.key("w", "cmd+shift")
        if not wait_until(lambda: len(case.browser.ordinary_windows()) == remaining, 8):
            raise BrowserError("Shift-Command-W did not close a window")
    click_own_dock_icon(case)
    wait_until(case.browser.ordinary_windows, 8)
    time.sleep(1)
    case.look("after-the-dock-icon")
    windows = window_places(case)
    case.check("with no window open, the Dock icon opens one browser window",
               len(windows) == 1 and bool(case.browser.element(BROWSER_WINDOW)), windows)


def dock_icon_during_setup(case: Case) -> None:
    quit_app(case)
    case.browser.reset_profile()
    case.browser.launch()
    if not wait_until(lambda: case.browser.element("Skip Setup"), 20, 0.3):
        raise BrowserError("First-run setup did not open")
    finder = case.desktop.call("pid", "com.apple.finder")[0]
    case.desktop.activate(finder)
    wait_until(lambda: case.desktop.session()["frontmostPID"] == finder, 3)
    click_own_dock_icon(case)
    case.look("setup")
    windows = window_places(case)
    front = case.desktop.session()["frontmostPID"] == case.browser.pid
    case.check("during setup, the Dock icon brings only the setup window forward",
               front and len(windows) == 1 and bool(case.browser.element("Skip Setup"))
               and not case.browser.element(BROWSER_WINDOW), {"in front": front, "windows": windows})
    case.browser.skip_first_run()


def run(browser: Browser, evidence: Evidence) -> None:
    shutil.rmtree(FOLDER, ignore_errors=True)
    FOLDER.mkdir()
    browser.open("/plain.html?name=before-files", "before-files")
    try:
        run_cases(browser, evidence, {
            "Open With a file whose name is difficult": difficult_name,
            "Open With while the window is minimized": minimized_window,
            "PDF without a choice of app": pdf_keeps_its_app,
            "refusing Shaar as the default browser": refuse_default,
            "Shaar as the default browser": default_browser,
            "Dock icon": dock_icon,
            "Dock icon during first-run setup": dock_icon_during_setup})
    finally:
        shutil.rmtree(FOLDER, ignore_errors=True)
