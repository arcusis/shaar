# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The click that closes the command panel also reaches what is under it (#4097).

0.3.4 uses up the first click: the panel closes and the button, link, page menu, selection and other
pane do nothing. A click inside the panel and a click behind a sheet behave the same in 0.3.4.
The first click in the other pane presses nothing in 0.3.4 without the panel either (#4114). The cases
for the other pane without the panel therefore judge that repair alone. A drag does not start there at
all in 0.3.4, so the cases about the moment after a drop are not tested with it.
"""

from __future__ import annotations

from collections.abc import Callable, Iterable
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.finder_drops import pane_address
from steps import Case, app_nodes, run_cases, with_new_profile


PAGE, PRESS_PAGE = "controls", "panes"
ROUNDS = 50
PANES = ("pane-one", "pane-two")
PANE_ROUNDS = 6  # Even, so that the last pane is clicked last.
DRAG_TRIES = 3  # macOS does not start every drag.
KEY_LIMIT = 200  # ms after a drop. Shaar may select the pane by itself from 250 ms on.
SENTENCE = "The heron waits at the lock gate"
POPUP_MENU_LAYER = 101


def open_page(case: Case, name: str = PAGE, shortcut: str = "l", file: str = PAGE) -> None:
    case.browser.open(f"/{file}.html?name={name}", name, shortcut)


def panel_is_open(case: Case) -> bool:
    return bool(case.browser.element("command-search"))


def open_panel(case: Case, shortcut: str = "l") -> None:
    case.desktop.key(shortcut, "cmd")
    if not wait_until(lambda: panel_is_open(case), 6):
        raise BrowserError("The command panel did not open")
    time.sleep(0.4)  # The panel grows for a moment.


def close_panel(case: Case) -> None:
    if panel_is_open(case):
        case.desktop.key("escape")
        wait_until(lambda: not panel_is_open(case), 4)


def click_with_panel(case: Case, place: tuple[float, float], event: str, shortcut: str) -> bool:
    """One click with the panel open. True when the page got it once and the panel closed."""
    open_panel(case, shortcut)
    clicked = time.monotonic()
    case.desktop.click(*place)
    case.site.wait(PAGE, event, since=clicked, timeout=2)
    closed = bool(wait_until(lambda: not panel_is_open(case), 3))
    return closed and len(case.site.events(PAGE, event, since=clicked)) == 1


def one_click(case: Case) -> None:
    open_page(case)
    button, link = (center(case.browser.box(PAGE, name)) for name in ("press", "link"))
    failed = []
    for number in range(1, ROUNDS + 1):
        shortcut = "l" if number % 2 else "t"
        if not click_with_panel(case, button, "pressed", shortcut):
            failed.append(number)
            case.shoot(f"round-{number}")
            close_panel(case)
    case.check(f"one click closes the panel and presses the button, {ROUNDS} times", not failed,
               {"failed rounds": failed})
    case.check("one click closes the panel and follows the link", click_with_panel(case, link, "followed", "l"))
    case.look("after-the-link")
    close_panel(case)


def inside_panel(case: Case) -> None:
    open_page(case)
    open_panel(case)
    case.desktop.click(*center(case.browser.element("command-search")["frame"]))
    time.sleep(1)
    case.check("a click inside the panel leaves it open", panel_is_open(case))
    close_panel(case)


def other_input(case: Case) -> None:
    open_page(case)
    sentence = case.browser.box(PAGE, "sentence")
    middle = sentence["y"] + sentence["height"] / 2

    open_panel(case)
    started = time.monotonic()
    case.desktop.scroll(sentence["x"] + 20, middle, -400)
    scrolled = wait_until(lambda: case.site.events(PAGE, "scroll", since=started), 4)
    case.check("scrolling moves the page and leaves the panel open", bool(scrolled) and panel_is_open(case),
               {"scrolled": bool(scrolled), "panel open": panel_is_open(case)})
    close_panel(case)

    open_panel(case)
    started = time.monotonic()
    case.desktop.drag((sentence["x"] + 2, middle), (sentence["x"] + sentence["width"] - 2, middle))
    selections = [item["data"]["text"] for item in case.site.events(PAGE, "selection", since=started)]
    case.check("dragging selects the text", bool(selections) and "heron waits" in selections[-1], selections[-1:])
    close_panel(case)

    open_panel(case)
    menu = right_click(case, PAGE, sentence)
    case.check("a right-click shows the page's menu", all(menu.values()), menu)
    close_panel(case)


def right_click(case: Case, page: str, box: dict) -> dict[str, bool]:
    """Whether the page was asked for its menu and the menu came. Closes it again."""
    started = time.monotonic()
    case.desktop.right_click(*center(box))
    menu = wait_until(lambda: [item for item in case.desktop.windows(case.browser.pid)
                               if item["layer"] == POPUP_MENU_LAYER], 4)
    case.shoot("page-menu")
    asked = bool(case.site.events(page, "contextmenu", since=started))
    case.desktop.key("escape")
    time.sleep(0.5)
    return {"menu": bool(menu), "page asked": asked}


def address_in_panel(case: Case) -> str:
    open_panel(case)
    return read_and_close_panel(case)


def read_and_close_panel(case: Case) -> str:
    text = (case.browser.element("command-search") or {}).get("value", "")
    close_panel(case)
    return text


def open_split_view(case: Case, file: str = PAGE, missing: Iterable[str] = PANES) -> None:
    """Opens the missing pages. The page that is open already must be the tab in use."""
    for page in missing:
        open_page(case, page, "t", file)

    def both_shown() -> bool:
        return all(pane_address(case, page) for page in PANES)

    case.desktop.key("=", "ctrl+shift")
    if not case.check("Control-Shift-= opens Split View", bool(wait_until(both_shown, 8))):
        case.look("no-split-view")
        case.desktop.key("=", "ctrl+shift")
        if not wait_until(both_shown, 8):
            raise BrowserError("Split View does not show both pages")
    time.sleep(1)


def box_in_pane(case: Case, page: str, name: str) -> dict:
    x, y = center(pane_address(case, page)["frame"])
    origin, state = case.browser.origin(page, (x, y + 150)), case.site.state(page)
    if not origin or not state:
        raise BrowserError(f"{page} does not answer")
    local = state["boxes"][name]
    return {**local, "x": local["x"] + origin[0], "y": local["y"] + origin[1]}


def button_in_pane(case: Case, page: str) -> tuple[float, float]:
    return center(box_in_pane(case, page, "press"))


def click_in_pane(case: Case, page: str, place: tuple[float, float]) -> dict[str, list]:
    """One click, and what the page noticed of each part of it: the element that was hit."""
    clicked = time.monotonic()
    case.desktop.click(*place)
    case.site.wait(page, "pressed", since=clicked, timeout=2)
    time.sleep(0.6)
    return {event: [item["data"].get("target") for item in case.site.events(page, event, since=clicked)]
            for event in ("mousedown", "mouseup", "click", "pressed")}


def click_other_panes(case: Case, when: str, before: Callable[[], None]) -> None:
    """Goes from pane to pane, with two clicks in each. The last pane is in use at the start and at the end."""
    places = {page: button_in_pane(case, page) for page in PANES}
    first, second = [], []
    for number in range(PANE_ROUNDS):
        page = PANES[number % len(PANES)]
        before()
        first.append(click_in_pane(case, page, places[page]))
        if not number:
            case.look(f"other-pane-{when}")
        close_panel(case)
        second.append(click_in_pane(case, page, places[page]))
    def always(clicks: list[dict[str, list]]) -> bool:
        return all(len(item["pressed"]) == 1 for item in clicks)

    name = "one click works on a button in the other pane"
    case.check(f"{when}, {name}, {PANE_ROUNDS} times", always(first), first)
    case.check(f"{when}, the next click works too, {PANE_ROUNDS} times", always(second), second)
    address = address_in_panel(case)
    case.check(f"{when}, the clicked pane is selected", PANES[-1] in address, address)


def split_view(case: Case) -> None:
    """Without the panel first. Only the difference between the two says something about the panel."""
    open_split_view(case)
    last = button_in_pane(case, PANES[-1])
    for _ in range(2):
        click_in_pane(case, PANES[-1], last)
    click_other_panes(case, "without the panel", lambda: None)
    click_other_panes(case, "with the panel open", lambda: open_panel(case))


def in_both_panes(case: Case, what: str, act: Callable[[str], dict[str, bool]]) -> None:
    """Does the same in each pane twice: first while the other one is in use, then while it is in use itself.

    The second time is the control. The click between the two ends a selection and leaves the field.
    """
    empty = {page: center(box_in_pane(case, page, "heading")) for page in PANES}
    first, second, selected = [], [], []
    case.desktop.click(*empty[PANES[-1]])
    time.sleep(1)
    for page in PANES:
        first.append(act(page))
        case.look(page)
        selected.append(page in address_in_panel(case))
        case.desktop.click(*empty[page])
        time.sleep(1)
        second.append(act(page))
    case.check(f"{what} works in the other pane, in both directions", all_worked(first), first)
    case.check("the pane is selected afterwards", all(selected), dict(zip(PANES, selected)))
    case.check(f"control: {what} works in the pane in use", all_worked(second), second)


def all_worked(results: list[dict[str, bool]]) -> bool:
    return all(all(item.values()) for item in results)


def type_in_other_pane(case: Case) -> None:
    open_split_view(case, PRESS_PAGE)
    fields = {page: center(box_in_pane(case, page, "field")) for page in PANES}

    def click_and_type(page: str) -> dict[str, bool]:
        """Types right after the click. The page left behind must get nothing."""
        other = next(name for name in PANES if name != page)
        started = time.monotonic()
        case.desktop.click(*fields[page])
        case.desktop.type("heron")
        time.sleep(1.5)
        typed = [item["data"]["value"] for item in case.site.events(page, "typed", since=started)]
        clicks = [item["data"]["target"] for item in case.site.events(page, "click", since=started)]
        return {"one click": clicks == ["field"], "all letters": len(typed) == 5 and typed[-1].endswith("heron"),
                "none in the other page": not case.site.events(other, "keydown", since=started)}

    in_both_panes(case, "a click in a field and typing right after it", click_and_type)


def select_in_other_pane(case: Case) -> None:
    open_split_view(case, PRESS_PAGE)
    boxes = {page: box_in_pane(case, page, "sentence") for page in PANES}

    def select(page: str) -> dict[str, bool]:
        box, started = boxes[page], time.monotonic()
        middle = center(box)[1]
        case.desktop.drag((box["x"] + 1, middle), (box["x"] + box["width"] + 6, middle))
        time.sleep(0.5)
        texts = [item["data"]["text"].strip() for item in case.site.events(page, "selection", since=started)]
        return {"whole sentence": texts[-1:] == [SENTENCE]}

    in_both_panes(case, "selecting text", select)


def drag_in_other_pane(case: Case) -> None:
    open_split_view(case, PRESS_PAGE)
    ends = {page: drag_ends(case, page) for page in PANES}

    def drag(page: str) -> dict[str, bool]:
        started = time.monotonic()
        case.desktop.drag(*ends[page])
        case.site.wait(page, "dropped", since=started, timeout=3)
        time.sleep(1)  # Shaar selects the pane a moment after a drop. The picture and the check come after that.
        return {"started once": len(case.site.events(page, "dragstart", since=started)) == 1,
                "dropped once": len(case.site.events(page, "dropped", since=started)) == 1}

    in_both_panes(case, "dragging inside the page", drag)


def drag_ends(case: Case, page: str) -> list[tuple[float, float]]:
    return [center(box_in_pane(case, page, name)) for name in ("card", "basket")]


def after_drops(case: Case, what: str, drag: Callable[..., dict],
                judge: Callable[[str, dict], tuple[bool, dict]]) -> None:
    """Drags in the pane that is not in use, from pane to pane, and judges what happens right after the drop.

    A round in which no drag started or the key came too late shows nothing, so it is not tested.
    """
    for number in range(1, PANE_ROUNDS + 1):
        page, other = PANES[number % 2], PANES[(number + 1) % 2]
        lost, started, passed, seen = drop_that_started(lambda: drop(case, page, other, drag, judge))
        detail = {"dragged in": page, "drags that did not start": lost, **seen}
        name = f"{what} (round {number})"
        if not started:
            case.not_tested(name, {"reason": "no drag started", **detail})
        elif (detail["key after ms"] or 0) > KEY_LIMIT:
            case.not_tested(name, {"reason": "the key came too late", **detail})
        else:
            case.check(name, passed, detail)


def drop_that_started(attempt: Callable[[], tuple[bool, bool, dict]]) -> tuple[int, bool, bool, dict]:
    """Repeats a drag that macOS did not start, and nothing else: a drag that started counts, whatever came of it."""
    for lost in range(DRAG_TRIES):
        result = attempt()
        if result[0]:
            return lost, *result
    return DRAG_TRIES, *result


def drop(case: Case, page: str, other: str, drag: Callable[..., dict],
         judge: Callable[[str, dict], tuple[bool, dict]]) -> tuple[bool, bool, dict]:
    """Whether the drag started, whether what followed was right, and what was seen."""
    if missing := [name for name in PANES if not pane_address(case, name)]:
        open_split_view(case, PRESS_PAGE, missing)
    ends = drag_ends(case, page)
    case.desktop.click(*center(box_in_pane(case, other, "heading")))
    time.sleep(1)
    since = time.monotonic()
    times = drag(*ends)
    passed, seen = judge(page, times)
    dropped = next((item["received"] for item in case.site.events(page, "dropped", since=since)), None)
    return bool(case.site.events(page, "dragstart", since=since)), passed, {
        "page saw the drop after ms": after_ms(times, dropped), "key after ms": after_ms(times, times.get("pressed")),
        **seen}


def after_ms(times: dict, moment: float | None) -> int | None:
    """Milliseconds from the release of the button to this moment."""
    return None if moment is None else round((moment - times["released"]) * 1000)


def close_after_drop(case: Case) -> None:
    def judge(page: str, _: dict) -> tuple[bool, dict]:
        time.sleep(1)
        now = time.monotonic()
        left = [name for name in PANES if case.site.wait(name, "state", since=now, timeout=2)]
        case.look(f"left-{'-and-'.join(left) or 'nothing'}")
        return left == [name for name in PANES if name != page], {"left": left}

    after_drops(case, "Command-W right after a drop closes the page with the drag",
                lambda *ends: case.desktop.drag_then_key(*ends, "w", "cmd"), judge)


def address_after_drop(case: Case) -> None:
    def judge(page: str, _: dict) -> tuple[bool, dict]:
        wait_until(lambda: panel_is_open(case), 6)
        time.sleep(0.4)
        case.look(f"address-{page}")
        first = read_and_close_panel(case)
        again = address_in_panel(case)
        return page in first and page in again, {"address": first, "address when asked again": again}

    after_drops(case, "Command-L right after a drop shows the address of the page with the drag",
                lambda *ends: case.desktop.drag_then_key(*ends, "l", "cmd"), judge)


def selection_after_drop(case: Case) -> None:
    """Records which pane is selected in the second after the drop, without a key that could change it."""
    def judge(page: str, times: dict) -> tuple[bool, dict]:
        case.save(f"{case.shots + 1:02}-{page}-samples.json", times)
        case.look(page)
        first, back = selection_moments(times["samples"], sidebar_label(page))
        return first is not None and back is None and selected_panes(case) == [page], {
            "selected after ms": first, "not selected again after ms": back}

    after_drops(case, "the pane is selected within a second after the drop and stays selected",
                lambda *ends: case.desktop.drag_and_watch(*ends, case.browser.pid, *map(sidebar_label, PANES)),
                judge)


def sidebar_label(page: str) -> str:
    """What the page's button in the sidebar says."""
    return f"Page {page}"


def selection_moments(samples: list[dict], name: str) -> tuple[int | None, int | None]:
    """When the button was first seen selected, and when it was first seen without that afterwards."""
    states = [(item["answered"], name in item["selected"]) for item in samples if name in item["found"]]
    first = next((ms for ms, selected in states if selected), None)
    back = next((ms for ms, selected in states if first is not None and ms > first and not selected), None)
    return first, back


def selected_panes(case: Case) -> list[str]:
    chosen = {node.get("label") for node in walk(case.desktop.tree(case.browser.pid)) if node.get("selected")}
    return [page for page in PANES if sidebar_label(page) in chosen]


def right_click_in_other_pane(case: Case) -> None:
    open_split_view(case, PRESS_PAGE)
    boxes = {page: box_in_pane(case, page, "sentence") for page in PANES}
    in_both_panes(case, "a right-click", lambda page: right_click(case, page, boxes[page]))


def press_for_fullscreen(case: Case, page: str, place: tuple[float, float]) -> dict[str, bool]:
    """One click on a button that asks for fullscreen when it goes down. Leaves fullscreen again."""
    started = time.monotonic()
    case.desktop.click(*place)
    entered = bool(wait_until(lambda: (case.site.state(page) or {}).get("fullscreen") == "stage", 6))
    time.sleep(1.5)  # The window may still be moving.
    case.look(f"fullscreen-{page}")
    refused = [item["data"]["message"] for item in case.site.events(page, "refused", since=started)]
    if refused:
        print(f"Fullscreen refused in {page}: {refused}", flush=True)
    if (case.site.state(page) or {}).get("fullscreen"):
        case.desktop.key("escape")
    if not wait_until(lambda: (case.site.state(page) or {"fullscreen": "?"})["fullscreen"] is None, 10):
        raise BrowserError(f"{page} did not leave fullscreen")
    time.sleep(2)
    return {"fullscreen": entered, "not refused": not refused}


def fullscreen_with_panel(case: Case) -> None:
    open_page(case, PRESS_PAGE, file=PRESS_PAGE)
    place = center(case.browser.box(PRESS_PAGE, "stage"))
    without = press_for_fullscreen(case, PRESS_PAGE, place)
    case.check("control: the page goes fullscreen on a press without the panel", all(without.values()), without)
    open_panel(case)
    result = press_for_fullscreen(case, PRESS_PAGE, place)
    result["panel closed"] = not panel_is_open(case)
    case.check("the page goes fullscreen on the press that closes the panel", all(result.values()), result)
    close_panel(case)


def fullscreen_in_other_pane(case: Case) -> None:
    open_split_view(case, PRESS_PAGE)
    places = {page: center(box_in_pane(case, page, "stage")) for page in PANES}
    in_both_panes(case, "fullscreen on a press", lambda page: press_for_fullscreen(case, page, places[page]))


def console_prompt(case: Case) -> dict | None:
    return next((node for node in app_nodes(case) if "Console prompt" in (node.get("label"), node.get("title"))
                 and node.get("frame", {}).get("width", 0) > 0), None)


def developer_tools(case: Case) -> None:
    name = "after one click on the docked console, typing goes there"
    open_page(case)
    case.desktop.key("i", "cmd+alt")
    try:
        tab = wait_until(lambda: case.browser.element("Console"), 15, 0.5)
        if tab:
            case.desktop.click(*center(tab["frame"]))
        prompt = wait_until(lambda: console_prompt(case), 10, 0.5)
        case.look("developer-tools")
        if not prompt:
            case.not_tested(name, "the console of the docked developer tools was not found")
            return
        open_panel(case)
        started = time.monotonic()
        case.desktop.click(*center(prompt["frame"]))
        time.sleep(0.8)
        case.desktop.type("report('from the console')")
        case.desktop.key("return")
        case.check(name, bool(case.site.wait(PAGE, "from the console", since=started, timeout=5)))
        case.look("typed")
        close_panel(case)
    finally:
        case.desktop.key("i", "cmd+alt")
        time.sleep(1)


def behind_a_sheet(case: Case) -> None:
    open_page(case)
    button = center(case.browser.box(PAGE, "press"))
    case.desktop.key("s", "cmd+shift")
    if not wait_until(lambda: case.browser.element("Space name"), 8):
        raise BrowserError("The sheet for a new Space did not open")
    time.sleep(0.5)
    started = time.monotonic()
    case.desktop.click(*button)
    time.sleep(1.5)
    pressed = case.site.events(PAGE, "pressed", since=started)
    case.check("a click behind an open sheet does nothing", not pressed and bool(case.browser.element("Space name")))
    case.desktop.key("escape")
    wait_until(lambda: not case.browser.element("Space name"), 5)
    case.desktop.click(*button)
    case.check("control: the same click works without the sheet",
               bool(case.site.wait(PAGE, "pressed", since=started, timeout=3)))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "one click with the panel open": one_click,
        "click inside the panel": inside_panel,
        "scroll, drag and right-click with the panel open": other_input,
        "click behind a sheet": behind_a_sheet,
        "docked developer tools with the panel open": developer_tools,
        "other pane with the panel open": with_new_profile(split_view),
        "typing in the other pane": with_new_profile(type_in_other_pane),
        "selecting text in the other pane": with_new_profile(select_in_other_pane),
        "dragging in the other pane": with_new_profile(drag_in_other_pane),
        "Command-W right after a drop": with_new_profile(close_after_drop),
        "Command-L right after a drop": with_new_profile(address_after_drop),
        "the second after a drop": with_new_profile(selection_after_drop),
        "right-click in the other pane": with_new_profile(right_click_in_other_pane),
        "fullscreen on a press with the panel open": with_new_profile(fullscreen_with_panel),
        "fullscreen on a press in the other pane": with_new_profile(fullscreen_in_other_pane)})
