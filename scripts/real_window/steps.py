# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""One case of a scenario, and the macOS panels that more than one scenario uses."""

from __future__ import annotations

from collections.abc import Callable
import json
from pathlib import Path
import subprocess
import time

from browser import Browser, BrowserError
from desktop import PROMPT_OWNERS, DesktopError, center, wait_until, walk
from evidence import Evidence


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

    def check(self, name: str, passed: bool, detail: object = "") -> bool:
        return self.evidence.check(self.name, name, passed, detail)

    def not_tested(self, name: str, reason: object) -> None:
        self.evidence.not_tested(self.name, name, reason)

    def shoot(self, name: str) -> Path:
        self.shots += 1
        path = self.evidence.path(self.name, f"{self.shots:02}-{name}.png")
        self.desktop.screenshot(path)
        return path

    def look(self, name: str, pid: int | None = None) -> Path:
        """A screenshot with the window list and the element tree that belong to it."""
        path = self.shoot(name)
        self.evidence.save(self.name, f"{path.stem}-windows.json", self.desktop.windows())
        self.evidence.save(self.name, f"{path.stem}-tree.json", self.desktop.tree(pid or self.browser.pid))
        return path


def clear_system_prompt(case: Case) -> None:
    """Keeps a picture of a macOS prompt and refuses it, because it holds the keyboard."""
    if any(item["owner"] in PROMPT_OWNERS for item in case.desktop.windows()):
        case.look("system-prompt")
        text = case.desktop.dismiss_system_prompt() or ""
        print(f"System prompt in {case.name}: {text}", flush=True)
        case.prompts.append(text)


def run_cases(browser: Browser, evidence: Evidence, cases: dict[str, Callable[[Case], None]]) -> None:
    """Runs every case. One that stops is a failure and does not hide the next."""
    for name, action in cases.items():
        case = Case(browser, evidence, name)
        try:
            browser.desktop.assert_no_modifiers(f"at the start of {name}")
            clear_system_prompt(case)
            action(case)
        except (BrowserError, DesktopError) as error:
            case.look("stopped")
            case.check("the case runs to its end", False, str(error))
            browser.desktop.key("escape")
            time.sleep(1)
        finally:
            try:
                browser.desktop.assert_no_modifiers(f"at the end of {name}")
            except DesktopError as modifier_error:
                case.check("no modifier keys are held afterwards", False, str(modifier_error))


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
    target.unlink(missing_ok=True)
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
    case.evidence.path(case.name, target.name).write_bytes(saved)
    done = subprocess.run(["osascript", "-l", "JavaScript", "-e", PDF_TEXT, target],
                          check=True, capture_output=True, text=True)
    return [text or "" for text in json.loads(done.stdout)]


def has_lines(pages: list[str], expected: list[list[str]]) -> bool:
    """Whether the PDF has exactly these pages, each with its own lines."""
    return len(pages) == len(expected) and all(
        line in " ".join(text.split()) for text, lines in zip(pages, expected) for line in lines)
