# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""File upload through the real open panel, and by dropping files from Finder."""

from __future__ import annotations

import hashlib
from pathlib import Path
import shutil
import subprocess
import time
import unicodedata

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from steps import Case, go_to, run_cases, wait_for_new_window


FOLDER = Path.home() / "Shaar upload files"
PAGE = "upload"
# Sizes around the usual buffer limits, a name that is not plain ASCII, and every byte value.
FILES = {
    "one photo.bin": bytes(range(256)) * 4097,
    "empty.txt": b"",
    "שלום é.txt": "Shaar שלום é\r\n".encode() * 999,
}


def make_files() -> None:
    shutil.rmtree(FOLDER, ignore_errors=True)
    FOLDER.mkdir()
    for name, content in FILES.items():
        (FOLDER / name).write_bytes(content)


def expected(names: list[str]) -> dict[str, str]:
    """Read from the disk, so that a changed source file would be noticed too."""
    return {name: hashlib.sha256((FOLDER / name).read_bytes()).hexdigest() for name in names}


def received(case: Case, batch: str, since: float = 0) -> list[tuple[str, str]]:
    """By name in composed form, keeping duplicates so a file sent twice is noticed."""
    return sorted((unicodedata.normalize("NFC", item["name"]), item["sha256"]) for item in case.site.uploads
                  if item["batch"] == batch and item["received"] >= since)


def check_upload(case: Case, batch: str, names: list[str]) -> None:
    wanted = sorted(expected(names).items())
    wait_until(lambda: len(received(case, batch)) >= len(wanted), 15)
    time.sleep(1)
    got = received(case, batch)
    case.shoot("uploaded")
    case.save("uploads.json", {"expected": wanted, "received": case.site.uploads})
    if case.check("the server receives the same files and bytes", got == wanted, {"expected": wanted, "got": got}):
        damaged = [(wanted[0][0], hashlib.sha256(b"another file").hexdigest()), *wanted[1:]]
        case.check("control: other bytes are noticed", got != damaged)


def open_panel(case: Case, button: str) -> None:
    wait_for_new_window(case, lambda: case.browser.click_page(PAGE, button))
    case.look("panel")


def one_file(case: Case) -> None:
    case.browser.open(f"/upload.html?name={PAGE}", PAGE)
    open_panel(case, "single")
    go_to(case, FOLDER / "one photo.bin")
    case.look("selected")
    case.desktop.key("return")
    check_upload(case, "single", ["one photo.bin"])


def several_files(case: Case) -> None:
    open_panel(case, "several")
    go_to(case, FOLDER / "empty.txt")  # Select All works in the column of the selected file.
    case.look("folder")
    case.desktop.key("a", "cmd")
    time.sleep(1)
    case.look("selected")
    case.desktop.key("return")
    check_upload(case, "several", list(FILES))


def finder_window(case: Case, folder: Path = FOLDER, file: str = "one photo.bin") -> tuple[int, tuple[float, float]]:
    """Opens the folder below the drop area with every file selected. Returns where the named file is."""
    subprocess.run(["open", folder], check=True)
    finder = case.desktop.call("pid", "com.apple.finder")[0]
    window = wait_until(lambda: next((item for item in case.desktop.windows(finder)
                                      if item["title"] == folder.name), None), 10)
    if not window:
        raise BrowserError("Finder did not open the folder")
    time.sleep(1.5)
    frame = window["frame"]
    if frame["y"] < 400:
        grip = (frame["x"] + frame["width"] * 0.45, frame["y"] + 20)
        case.desktop.drag(grip, (grip[0], 430))
        time.sleep(1)
    case.desktop.key("a", "cmd")
    time.sleep(1)
    case.look("finder", finder)
    item = next((node for node in walk(case.desktop.tree(finder)) if "frame" in node
                 and {file, Path(file).stem} & {node.get("title"), node.get("value"), node.get("label")}), None)
    if not item:
        raise BrowserError("Finder does not show the file")
    return finder, center(item["frame"])


def close_finder(case: Case, finder: int) -> None:
    case.desktop.activate(finder)
    time.sleep(0.5)
    case.desktop.key("w", "cmd")
    time.sleep(0.5)


def finder_drop(case: Case) -> None:
    """Every file at once, three times, each time on a newly opened page."""
    for number in range(1, 4):
        page = f"drop-{number}"
        case.desktop.activate(case.browser.pid)
        time.sleep(1)
        case.browser.open(f"/upload.html?name={page}&batch={page}", page)
        target = center(case.browser.box(page, "drop"))
        finder, start = finder_window(case)
        case.desktop.drag(start, target, lambda: case.shoot(f"held-{number}"))
        check_upload(case, page, list(FILES))
        case.look(f"after-{number}")
        seen = [event["event"] for event in case.site.events(page) if event["event"].startswith("drag")]
        dropped = [event["data"]["trusted"] for event in case.site.events(page, "drop")]
        case.check("the page gets one real drop", dropped == [True], {"drop": dropped, "dragover": len(seen)})
        close_finder(case, finder)
    case.desktop.activate(case.browser.pid)


def drop_inside_page(case: Case) -> None:
    """The same movement with an element of the page, to tell a fault of the movement from one of file drops."""
    page = "drop-card"
    case.browser.open(f"/upload.html?name={page}&batch={page}", page)
    card, target = center(case.browser.box(page, "card")), center(case.browser.box(page, "drop"))
    case.desktop.drag(card, target, lambda: case.shoot("held"))
    time.sleep(1)
    case.shoot("dropped")
    dropped = [event["data"]["trusted"] for event in case.site.events(page, "drop")]
    case.check("control: an element of the page can be dropped", dropped == [True], dropped)


def other_browser_drop(case: Case) -> None:
    """The same movement onto the same page in the Mac's default browser: a fault of the test would fail there too."""
    name, page = "control: the same drop works in another browser", "drop-other-browser"
    started = time.monotonic()
    subprocess.run(["open", f"{case.site.origin}/upload.html?name={page}&batch={page}"], check=True)
    loaded = case.site.wait(page, "load", since=started, timeout=30)
    time.sleep(3)
    other = case.desktop.session()["frontmostPID"]
    if not loaded or other == case.browser.pid:
        case.look("other-browser")
        case.not_tested(name, "no other browser loaded the page")
        return
    frame = max((item["frame"] for item in case.desktop.windows(other) if item["layer"] == 0),
                key=lambda item: item["width"] * item["height"])
    origin, state = case.browser.origin(page, center(frame)), case.site.state(page)
    if not origin or not state:
        case.look("other-browser")
        case.not_tested(name, "the page was not under the mouse")
    else:
        box = state["boxes"]["drop"]
        finder, start = finder_window(case)
        case.desktop.drag(start, (center(box)[0] + origin[0], center(box)[1] + origin[1]),
                          lambda: case.shoot("held"))
        wait_until(lambda: len(received(case, page)) == len(FILES), 15)
        case.shoot("dropped")
        case.check(name, received(case, page) == sorted(expected(list(FILES)).items()))
        close_finder(case, finder)
    case.desktop.activate(other)
    time.sleep(0.5)
    case.desktop.key("q", "cmd")
    time.sleep(1)
    case.desktop.activate(case.browser.pid)


def cancelled(case: Case) -> None:
    started = time.monotonic()
    open_panel(case, "single")
    case.desktop.key("escape")
    case.check("the page hears that nothing was chosen",
               bool(case.site.wait(PAGE, "chooser-cancelled", since=started, timeout=5)))
    case.check("nothing is sent", not [item for item in case.site.uploads if item["received"] >= started])
    case.shoot("cancelled")


def run(browser: Browser, evidence: Evidence) -> None:
    make_files()
    run_cases(browser, evidence, {"upload one file": one_file, "upload several files": several_files,
                                  "upload cancelled": cancelled, "drop from Finder in another browser": other_browser_drop,
                                  "drop inside the page": drop_inside_page, "upload a drop from Finder": finder_drop})
