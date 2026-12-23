# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How long a person waits for a page and for the list of another Space.

Nothing here asks the app about its elements, because that can slow it down. A page reports by itself when it has
loaded, and pictures of the sidebar show when the list has come.
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

from desktop import wait_until
from steps import Case


LIMIT = 180  # Seconds that a page or a list may take.
STUCK = 5  # After so many seconds a sample shows what the app does. It costs the app about a second.
SETTLE = 3
CALM, CALM_WINDOW = 0.15, 3  # Share of one processor core, over so many seconds.
ICON, BUTTON = 40, 34  # Points at the edges of the list that change on their own.
# Where the sidebar shows the list, in points from the edges of the window.
LIST_LEFT, LIST_WIDTH, LIST_TOP, BELOW_THE_LIST = 10, 180, 120, 65
ALIKE, COLOUR_STEP = 0.998, 8


@dataclass
class Far:
    """The last Space, which comes before the first one when a person goes back."""
    space: str
    page: str  # Its selected tab.
    area: dict  # Where the list stands.


def seconds_in(text: str) -> float:
    """What ps writes as [hours:]minutes:seconds."""
    total = 0.0
    for part in text.strip().split(":"):
        total = total * 60 + float(part)
    return total


def processor_seconds(pid: int) -> float:
    done = subprocess.run(["ps", "-o", "time=", "-p", str(pid)], capture_output=True, text=True, check=True)
    return seconds_in(done.stdout)


def is_calm(pid: int) -> bool:
    before = processor_seconds(pid)
    time.sleep(CALM_WINDOW)
    return processor_seconds(pid) - before < CALM * CALM_WINDOW


def wait_for_calm(case: Case) -> bool:
    """A start has work left when its window is there. That would count for the first page otherwise."""
    return bool(wait_until(lambda: is_calm(case.browser.pid), LIMIT))


def keep_sample(case: Case, name: str) -> None:
    file = case.path(f"slow-{name}.txt")
    file.parent.mkdir(parents=True, exist_ok=True)
    try:
        stacks = case.desktop.stacks(case.browser.pid)
    except subprocess.SubprocessError as error:  # The time counts also without its sample.
        stacks = str(error)
    file.write_text(stacks, encoding="utf-8")


class Wait:
    """The time since one key, and how much of it the app itself was busy."""

    def __init__(self, case: Case, name: str):
        self.case, self.name, self.sampled = case, name, False
        self.busy = processor_seconds(case.browser.pid)
        self.started = time.monotonic()

    def passed(self) -> float:
        return time.monotonic() - self.started

    def sample_when_stuck(self) -> None:
        if not self.sampled and self.passed() > STUCK:
            self.sampled = True
            keep_sample(self.case, self.name)

    def result(self, ended: float | None) -> dict:
        return {"seconds": ended and round(ended - self.started, 2),
                "processor seconds of the app until now": round(
                    processor_seconds(self.case.browser.pid) - self.busy, 2)}


def type_address(case: Case, path: str) -> None:
    """Types the address into a new tab, without Return and without a look at the elements of the app."""
    case.desktop.key("t", "cmd")
    time.sleep(3)
    case.desktop.type(case.site.origin + path)
    time.sleep(2)


def page_wait(case: Case, page: str) -> dict:
    """From Return to the loaded page. The address is typed in full before."""
    type_address(case, f"/titled.html?name={page}")
    case.shoot(f"typed-{page}")
    wait = Wait(case, page)
    case.desktop.key("return")
    while not (loaded := case.site.wait(page, "load", since=wait.started, timeout=0.5)) and wait.passed() < LIMIT:
        wait.sample_when_stuck()
    if not loaded:  # An open address field would take the next click.
        case.desktop.key("escape")
    return wait.result(loaded and loaded["received"])


def seen(case: Case, page: str, since: float) -> float | None:
    """When the page first said that it is in view."""
    return next((item["received"] for item in case.site.events(page, since=since)
                 if item.get("state") and not item["state"]["hidden"]), None)


def text_points(area: dict) -> list[tuple[float, float]]:
    """Points on the titles of the list, without the icons, which turn while a page loads."""
    return [(area["x"] + x, area["y"] + y) for y in range(2, int(area["height"]), 3)
            for x in range(ICON, int(area["width"]) - BUTTON, 3)]


def alike(first: list[list[int]], second: list[list[int]]) -> bool:
    same = sum(all(abs(a - b) <= COLOUR_STEP for a, b in zip(*pair)) for pair in zip(first, second))
    return same >= ALIKE * len(first)


def first_like_the_last(looks: list[list[list[int]]]) -> int | None:
    """Which picture is the first that shows what then stays. None when the first of all shows it already."""
    number = len(looks) - 1
    while number and alike(looks[number - 1], looks[-1]):
        number -= 1
    return number or None


def list_wait(case: Case, far: Far) -> dict:
    """From the key that goes to a far Space to its list, and to the page that is selected there."""
    pictures: list[tuple[float, Path]] = []

    def take_picture() -> None:
        file = Path(folder) / f"{len(pictures):04}.png"
        case.desktop.screenshot(file)
        pictures.append((time.monotonic(), file))

    with tempfile.TemporaryDirectory() as folder:
        take_picture()
        wait = Wait(case, far.space)
        case.desktop.key("[", "ctrl+alt")
        while wait.passed() < LIMIT:
            page = seen(case, far.page, wait.started)
            if page and time.monotonic() > page + SETTLE:
                break
            if not page:
                wait.sample_when_stuck()
            take_picture()
        take_picture()
        points = text_points(far.area)
        number = first_like_the_last([case.desktop.pixels(file, points) for _, file in pictures])
        for name, shown in (("before", 0), ("list", number), ("last", -1)):
            if shown is not None:
                shutil.copy(pictures[shown][1], case.path(f"{far.space}-{name}.png"))
    found = wait.result(pictures[number][0] if number else None)
    if number:  # The list came between two pictures.
        found["not before"] = round(max(0.0, pictures[number - 1][0] - wait.started), 2)
    return {**found, "seconds until its page": page and round(page - wait.started, 2)}


def one_round(case: Case, far: Far, name: str) -> dict:
    """A page in the first Space, the far Space, and a page there."""
    calm = wait_for_calm(case)
    case.path("").mkdir(parents=True, exist_ok=True)
    return {"the app was at rest before": calm, "page": page_wait(case, f"{name}-1"), "list": list_wait(case, far),
            "page in the far Space": page_wait(case, f"{name}-2")}


def far_space(window: dict, pages: dict[str, list[str]]) -> Far:
    """The last Space, and the part of this window in which its list appears."""
    space, shown = list(pages.items())[-1]
    frame = window["frame"]
    return Far(space, shown[0], {"x": frame["x"] + LIST_LEFT, "y": frame["y"] + LIST_TOP, "width": LIST_WIDTH,
                                 "height": frame["height"] - LIST_TOP - BELOW_THE_LIST})
