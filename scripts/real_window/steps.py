# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""One case of a scenario, and the macOS panels that more than one scenario uses."""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
import json
from pathlib import Path
import subprocess
import time

from browser import Browser, BrowserError
from desktop import PROMPT_OWNERS, ClickNotCounted, DesktopError, center, remove, wait_until, walk
from evidence import Evidence


MAXIMUM_PROMPTS = 5
PDF_TEXT = """
ObjC.import('PDFKit');
function run(argv) {
  const pdf = $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(argv[0]));
  const pages = [];
  for (let index = 0; index < pdf.pageCount; index++) pages.push(ObjC.unwrap(pdf.pageAtIndex(index).string));
  return JSON.stringify(pages);
}
"""


class Case:
    """Names the checks, screenshots and element trees of one case."""

    def __init__(self, browser: Browser, evidence: Evidence, name: str):
        self.browser, self.evidence, self.name = browser, evidence, name
        self.desktop, self.site = browser.desktop, browser.site
        self.shots = 0
        self.prompts: list[str] = []

    def check(self, name: str, passed: object, detail: object = "") -> bool:
        return self.evidence.check(self.name, name, bool(passed), detail)

    def not_tested(self, name: str, reason: object) -> None:
        self.evidence.not_tested(self.name, name, reason)

    def stopped(self, error: Exception) -> None:
        name = "the case runs to its end"
        if isinstance(error, ClickNotCounted):
            self.not_tested(name, str(error))
        else:
            self.check(name, False, str(error))

    def path(self, file: str) -> Path:
        return self.evidence.path(self.name, file)

    def save(self, file: str, value: object) -> None:
        self.evidence.save(self.name, file, value)

    def shoot(self, name: str) -> Path:
        self.shots += 1
        path = self.path(f"{self.shots:02}-{name}.png")
        self.desktop.screenshot(path)
        return path

    def look(self, name: str, pid: int | None = None) -> Path:
        """A screenshot with the window list and the element tree that belong to it."""
        path = self.shoot(name)
        self.save(f"{path.stem}-windows.json", self.desktop.windows())
        if shown := pid or self.browser.running():
            self.save(f"{path.stem}-tree.json", self.desktop.tree(shown))
        return path

    # What run_cases does around the case. A scenario can put its own steps here.

    def begin(self) -> None:
        clear_system_prompt(self)

    def recover(self) -> None:
        """After a case that stopped: closes what may still be open."""
        self.desktop.key("escape")
        time.sleep(1)

    def end(self) -> None:
        """After every case."""


def clear_system_prompt(case: Case) -> None:
    """Keeps a picture of every macOS prompt and refuses it, because it holds the keyboard. Several can wait."""
    for _ in range(MAXIMUM_PROMPTS):
        if not any(item["owner"] in PROMPT_OWNERS for item in case.desktop.windows()):
            return
        case.look("system-prompt")
        text = case.desktop.dismiss_system_prompt() or ""
        print(f"System prompt in {case.name}: {text}", flush=True)
        case.prompts.append(text)
        if not text:
            return


def with_new_profile(action: Callable[[Case], None]) -> Callable[[Case], None]:
    """Starts the case with a new profile, so that nothing of an earlier case is left on screen or in use."""
    def start(case: Case) -> None:
        case.browser.start_clean()
        action(case)
    return start


def use_language(browser: Browser, language: str) -> None:
    """What the app's own language setting saves. It counts from the next start."""
    app = browser.info["CFBundleIdentifier"]
    subprocess.run(["defaults", "write", app, "BrowserLanguage.selection", language], check=True)
    subprocess.run(["defaults", "write", app, "AppleLanguages", "-array", language], check=True)


def run_cases(browser: Browser, evidence: Evidence, cases: dict[str, Callable[[Case], None]],
              kind: Callable[[Browser, Evidence, str], Case] = Case) -> None:
    """Runs every case. One that stops is a failure and does not hide the next."""
    for name, action in cases.items():
        case = kind(browser, evidence, name)
        try:
            browser.desktop.assert_no_modifiers(f"at the start of {name}")
            case.begin()
            action(case)
        except (BrowserError, DesktopError, subprocess.SubprocessError) as error:
            case.look("stopped")
            case.stopped(error)
            case.recover()
        else:
            case.check("the case runs to its end", True)
        finally:
            try:
                browser.desktop.assert_no_modifiers(f"at the end of {name}")
            except DesktopError as modifier_error:
                case.check("no modifier keys are held afterwards", False, str(modifier_error))
        case.end()


@contextlib.contextmanager
def another_app_active(case: Case, place: str) -> Iterator[subprocess.Popen]:
    """Clicks a small window of another app. Shaar's window stays in view, but is no longer active."""
    with case.desktop.other_app(place) as other:
        window = next(iter(case.desktop.windows(other.pid)), None)
        if not window:
            raise BrowserError("The other app shows no window")
        case.desktop.click(*center(window["frame"]))
        if not wait_until(lambda: case.desktop.session()["frontmostPID"] == other.pid, 5):
            raise BrowserError("The other app did not become active")
        yield other


def click_dock_icon(case: Case, app: str) -> bool:
    """Clicks the app's icon in the Dock. False when the Dock does not show it."""
    dock = case.desktop.call("pid", "com.apple.dock")[0]
    icon = case.desktop.find(dock, subrole="AXApplicationDockItem", title=app)
    if icon:
        case.desktop.click(*center(icon["frame"]))
    return bool(icon)


def go_to(case: Case, path: Path) -> None:
    """Go to Folder in an open or save panel: shows a folder, or selects a file."""
    case.desktop.key("g", "cmd+shift")
    time.sleep(1.5)
    case.desktop.type(str(path))
    time.sleep(1.5)
    case.desktop.key("return")
    time.sleep(1.5)


def app_nodes(case: Case) -> list[dict]:
    """The app's elements without its menu bar, whose items have the same names as many buttons."""
    tree = case.desktop.tree(case.browser.pid)
    return [node for child in tree.get("children", []) if child.get("role") != "AXMenuBar" for node in walk(child)]


def wait_for_new_window(case: Case, action: Callable[[], object]) -> None:
    """Does what opens a panel, and waits for the panel."""
    before = {item["id"] for item in case.desktop.windows()}
    action()
    if not wait_until(lambda: {item["id"] for item in case.desktop.windows()} - before, 10):
        raise BrowserError("No panel appeared")
    time.sleep(2)


def wait_for_control(case: Case, text: str, timeout: float = 15) -> dict:
    node = wait_until(lambda: case.browser.element(text), timeout, 0.3)
    if not node:
        raise BrowserError(f"{text!r} did not appear")
    return node


def wait_for_window(case: Case, title: str, timeout: float = 15) -> dict:
    window = wait_until(lambda: next((item for item in case.browser.windows() if item["title"] == title), None),
                        timeout, 0.3)
    if not window:
        raise BrowserError(f"No window named {title!r} appeared")
    return window


def wait_for_file(path: Path, timeout: float = 20) -> bytes:
    """The file's bytes once it has stopped growing, or nothing."""
    def settled() -> bytes:
        if not path.is_file() or not path.stat().st_size:
            return b""
        size = path.stat().st_size
        time.sleep(0.7)
        return path.read_bytes() if path.stat().st_size == size else b""

    return wait_until(settled, timeout) or b""


def save_in_panel(case: Case, target: Path) -> None:
    """Names the file in a save panel, chooses its folder and presses Save."""
    case.desktop.key("a", "cmd")
    case.desktop.type(target.name)
    time.sleep(0.5)
    go_to(case, target.parent)
    case.look("save-panel")
    case.desktop.key("return")


def print_panel(case: Case) -> None:
    """Waits for the system's print panel. Its search for printers makes macOS ask a question first."""
    wait_for_window(case, "Print")
    time.sleep(4)
    clear_system_prompt(case)
    case.look("print-panel")


def print_to_pdf(case: Case, target: Path) -> list[str]:
    """Saves a PDF from the open print panel, and returns the text of its pages."""
    target.parent.mkdir(exist_ok=True)
    remove(target)
    menu = next((node for node in app_nodes(case)
                 if node.get("role") == "AXMenuButton" and node.get("label") == "PDF"), None)
    if not menu:
        raise BrowserError("The print panel has no PDF menu")
    case.desktop.click(*center(menu["frame"]))
    time.sleep(1.5)
    case.shoot("pdf-menu")
    case.desktop.type("Save as PDF")
    case.desktop.key("return")
    time.sleep(3)
    save_in_panel(case, target)
    saved = wait_for_file(target)
    time.sleep(3)
    clear_system_prompt(case)
    case.look("pdf-saved")
    if not saved:
        raise BrowserError("The print panel saved no PDF")
    case.path(target.name).write_bytes(saved)
    done = subprocess.run(["osascript", "-l", "JavaScript", "-e", PDF_TEXT, target],
                          check=True, capture_output=True, text=True)
    return [text or "" for text in json.loads(done.stdout)]


def has_lines(pages: list[str], expected: list[list[str]]) -> bool:
    """Whether the PDF has exactly these pages, each with its own lines."""
    return len(pages) == len(expected) and all(
        line in " ".join(text.split()) for text, lines in zip(pages, expected) for line in lines)
