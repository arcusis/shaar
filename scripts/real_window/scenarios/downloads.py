# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The list of downloads: bytes, names, Open and Show in Finder, and the question before quitting."""

from __future__ import annotations

from collections.abc import Callable
import json
from pathlib import Path
import subprocess
import time

from browser import Browser
from desktop import center, remove, wait_until, walk
from evidence import Evidence
from page_engine import LEAST_CONTRAST, grid
from site_server import UNFINISHED_NAME, named_download
from scenarios.install_notice import start_in_hebrew
from steps import Case, run_cases, wait_for_file


PAGE = "downloads"
FOLDER = Path.home() / "Downloads"
FIRST, SECOND = "harbour notes.txt", "harbour notes (1).txt"
CONTENT = {FIRST: named_download("first tide"), SECOND: named_download("second tide")}
LIBRARY = "sidebar-space-footer"
QUESTION = "A download is still running"
IN_HEBREW = {"question": "יש הורדה שעדיין פעילה",
             "quit": "יציאה", "cancel": "ביטול"}
QUIT_LIMIT = 5  # Seconds that a quit without a question may take on a busy runner.


def frontmost(case: Case) -> dict:
    session = case.desktop.session()
    return {"app": session["frontmost"], "pid": session["frontmostPID"]}


def same_name_twice(case: Case) -> None:
    for name in CONTENT:
        remove(FOLDER / name)
    case.browser.open(f"/downloads.html?name={PAGE}", PAGE)
    existing = {item["id"] for item in case.browser.windows()}
    log = case.path("system-events.jsonl")
    with case.desktop.watch(case.browser.pid, log):
        for link, name in (("first", FIRST), ("second", SECOND)):
            case.browser.click_page(PAGE, link)
            saved = wait_for_file(FOLDER / name)
            case.check(f"{name} has the bytes of the {link} link", saved == CONTENT[name], len(saved))
            case.check(f"control: {name} differs from the other file",
                       saved not in (b"", *(content for other, content in CONTENT.items() if other != name)))
            time.sleep(2)
            case.shoot(f"after-{link}")
    case.check("the first file is unchanged", wait_for_file(FOLDER / FIRST, 2) == CONTENT[FIRST])
    events = [json.loads(line) for line in log.read_text().splitlines()]
    stray = [{key: item[key] for key in ("title", "frame", "layer", "alpha")} for item in events
             if item["event"] == "window on screen" and item["id"] not in existing]
    case.check("no other window of the app reaches the screen", not stray, stray)


def selected_in_finder(case: Case) -> list[str]:
    front = frontmost(case)
    if front["app"] != "Finder":
        return []
    return [node["value"] for node in walk(case.desktop.tree(front["pid"]))
            if node.get("role") == "AXTextField" and node.get("selected") and "value" in node]


def check_shown_in_finder(case: Case, name: str, press) -> None:
    case.check("Finder is not in front before", frontmost(case)["app"] != "Finder", frontmost(case))
    press()
    shown = wait_until(lambda: selected_in_finder(case) == [name], 10, 0.5)
    time.sleep(1)
    case.look(f"finder-{name}", frontmost(case)["pid"])
    case.check(f"Finder comes to the front with {name} selected", bool(shown), selected_in_finder(case))
    if frontmost(case)["app"] == "Finder":
        case.desktop.key("w", "cmd")
    case.desktop.activate(case.browser.pid)
    time.sleep(1)


def open_document(case: Case, name: str) -> str | None:
    """The text that TextEdit shows in front, when its window has this name."""
    front = frontmost(case)
    if front["app"] != "TextEdit":
        return None
    for window in case.desktop.tree(front["pid"]).get("children", []):
        if window.get("title") == name:
            return next((node.get("value", "") for node in walk(window) if node.get("role") == "AXTextArea"), None)
    return None


def check_opened(case: Case, name: str, press) -> None:
    press()
    words = CONTENT[name].decode().splitlines()[0]
    text = wait_until(lambda: open_document(case, name), 15, 0.5)
    time.sleep(1)
    case.look(f"opened-{name}", frontmost(case)["pid"])
    case.check(f"the default app opens {name} with its own text", bool(text and text.startswith(words)),
               {"front": frontmost(case), "text": text and text[:40]})
    if frontmost(case)["app"] == "TextEdit":
        case.desktop.key("w", "cmd")
        time.sleep(1)
        case.desktop.key("q", "cmd")
        time.sleep(1)
    case.desktop.activate(case.browser.pid)
    time.sleep(1)


def downloads_container(case: Case) -> dict | None:
    """The Downloads sheet or popover, never the page behind it."""
    for node in walk(case.desktop.tree(case.browser.pid)):
        if node.get("role") in ("AXSheet", "AXPopover"):
            if any(child.get("label") == "Done" for child in walk(node)):
                return node
    return None


def downloads_window(case: Case) -> None:
    case.desktop.key("j", "cmd+shift")
    time.sleep(2)
    case.look("list")
    container = downloads_container(case)
    texts = {text for node in walk(container or {}) for text in (node.get("value"), node.get("title"), node.get("label"))
             if text}
    for name in CONTENT:
        case.check(f"the list shows {name}", bool(container) and name in texts)
    for name in CONTENT:
        check_shown_in_finder(case, name, lambda: case.browser.click_control(f"Show {name} in Finder"))
        check_opened(case, name, lambda: case.browser.click_control(f"Open {name}"))
    case.browser.click_control("Done")
    time.sleep(1.5)
    case.shoot("closed")
    case.check("Done closes the list", not case.browser.element(f"Open {FIRST}"))


def library_row(case: Case, name: str) -> tuple[float, float]:
    return center(next(node for node in walk(case.desktop.tree(case.browser.pid))
                       if node.get("value") == name and "frame" in node)["frame"])


def library(case: Case) -> None:
    button = next(node for node in case.browser.elements(LIBRARY) if node.get("label") == "Downloads")
    case.desktop.click(*center(button["frame"]))
    time.sleep(2.5)
    case.look("library")
    listed = all(case.browser.element(name) for name in CONTENT)
    if not case.check("the library lists both files", listed):
        return

    def choose(item: str) -> None:
        case.desktop.move(*library_row(case, SECOND))
        time.sleep(0.5)
        case.browser.click_control(f"Actions for {SECOND}")
        time.sleep(1)
        case.shoot("menu")
        case.desktop.type(item)
        case.desktop.key("return")

    check_shown_in_finder(case, SECOND, lambda: choose("Show in Finder"))
    check_opened(case, SECOND, lambda: choose("Open"))
    check_opened(case, FIRST, lambda: case.desktop.click(*library_row(case, FIRST), count=2))


def partial_files() -> list[str]:
    return [item.name for item in FOLDER.glob("*.crdownload")]


def quit_from_dock(case: Case) -> None:
    """The event that Quit in the Dock's menu sends."""
    script = "ObjC.import('AppKit'); " \
             f"$.NSRunningApplication.runningApplicationWithProcessIdentifier({case.browser.pid}).terminate"
    subprocess.run(["osascript", "-l", "JavaScript", "-e", script], check=True, timeout=20)


def ways_to_quit(case: Case) -> dict[str, Callable[[], object]]:
    return {"Command-Q": lambda: case.desktop.key("q", "cmd"), "the Dock": lambda: quit_from_dock(case)}


def start_endless_download(case: Case, page: str) -> set[str]:
    """The partial files from before it."""
    remove(FOLDER / UNFINISHED_NAME)
    case.browser.open(f"/downloads.html?name={page}", page)
    before = set(partial_files())
    case.browser.click_page(page, "unfinished")
    case.check("control: the download runs", wait_until(lambda: set(partial_files()) - before, 10), partial_files())
    return before


def quit_while_downloading(case: Case) -> None:
    before = start_endless_download(case, f"{PAGE}-unfinished")
    for way, ask in ways_to_quit(case).items():
        ask()
        asked = wait_until(lambda: case.browser.element(QUESTION), 8)
        case.shoot(f"question-{way}")
        if not case.check(f"{way} asks first", asked):
            break
        case.browser.click_control("Cancel")
        time.sleep(1.5)
        case.check(f"after Cancel the app stays, {way}", case.browser.running() == case.browser.pid)
        case.check(f"after Cancel the question is gone, {way}", not case.browser.element(QUESTION))
        case.check(f"after Cancel the download goes on, {way}", set(partial_files()) - before, partial_files())
    if case.browser.running():
        case.browser.bring_to_front()
        case.desktop.key("q", "cmd")
        if wait_until(lambda: case.browser.element(QUESTION), 8):
            case.browser.click_control("Quit")
        case.check("Quit ends the app", wait_until(lambda: not case.browser.running(), 20))
    case.browser.launch()


def quit_without_a_download(case: Case) -> None:
    """The list still has finished downloads, and the one that ended with the app."""
    for way, ask in ways_to_quit(case).items():
        case.browser.bring_to_front()
        started = time.monotonic()
        ask()
        ended = wait_until(lambda: not case.browser.running(), QUIT_LIMIT)
        seconds = round(time.monotonic() - started, 1)
        if not ended:
            case.shoot(f"still-runs-{way}")
        if not case.check(f"{way} ends the app at once", ended, seconds):
            return
        case.browser.launch()


def free_beside_letters(case: Case, picture: Path, frame: dict) -> tuple[int, int]:
    """How many points are empty at the left and at the right of the letters in this frame."""
    width, height = int(frame["width"]), int(frame["height"])
    points = grid(frame, width, height)
    brightness = [sum(pixel) for pixel in case.desktop.pixels(picture, points)]
    empty = brightness[0]
    columns = [place % width for place, value in enumerate(brightness) if abs(value - empty) > LEAST_CONTRAST]
    return (min(columns), width - 1 - max(columns)) if columns else (0, width)


def quit_in_hebrew(case: Case) -> None:
    """The button that quits stands at the left, as in every app that is written from right to left."""
    start_in_hebrew(case)
    start_endless_download(case, f"{PAGE}-hebrew")
    case.desktop.key("q", "cmd")
    asked = wait_until(lambda: case.browser.element(IN_HEBREW["question"]), 8)
    picture = case.look("question")
    if not case.check("Command-Q asks first", asked):
        case.browser.launch()
        return
    leave, cancel = (case.browser.control(IN_HEBREW[name])["frame"] for name in ("quit", "cancel"))
    case.check("the button that quits stands at the left of Cancel",
               leave["x"] + leave["width"] <= cancel["x"] and leave["y"] == cancel["y"],
               {"quit": leave, "cancel": cancel})
    dialog = next(node for node in walk(case.desktop.tree(case.browser.pid)) if node.get("subrole") == "AXDialog")
    symbol = next(node for node in walk(dialog) if node.get("role") == "AXImage")["frame"]
    # macOS 26 puts the symbol at the edge where the language begins, macOS 27 in the middle.
    case.check("the symbol does not stand at the left", center(symbol)[0] >= center(dialog["frame"])[0] - 1,
               {"symbol": symbol, "question": dialog["frame"]})
    free = [free_beside_letters(case, picture, node["frame"])
            for node in walk(dialog) if node.get("role") == "AXStaticText"]
    # The same for the texts. Their elements are as wide as the question, so only the letters tell.
    case.check("no text begins at the left", len(free) == 2 and all(left >= right - 2 for left, right in free), free)
    case.browser.click_control(IN_HEBREW["cancel"])
    time.sleep(1.5)
    case.check("after Cancel the app stays", case.browser.running() == case.browser.pid)
    case.desktop.key("q", "cmd")
    if wait_until(lambda: case.browser.element(IN_HEBREW["question"]), 8):
        case.browser.click_control(IN_HEBREW["quit"])
    case.check("the button that quits ends the app", wait_until(lambda: not case.browser.running(), 20))
    case.browser.launch()


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"download the same name twice": same_name_twice,
                                  "downloads window": downloads_window, "downloads in the library": library,
                                  "quitting while a download runs": quit_while_downloading,
                                  "quitting without a download": quit_without_a_download,
                                  # The last one, because the app stays in Hebrew.
                                  "quitting in Hebrew": quit_in_hebrew})
