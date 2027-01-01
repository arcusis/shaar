# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Reading pages and acting on them for AI agents, through the tool in the app.

0.3.4 does not have it. The unit tests use a stand-in for the engine, so this is where the engine itself answers. The
first case works in a tab that was never shown; the others in the tab in front.
"""

from __future__ import annotations

from collections.abc import Callable
from functools import partial
import json
from pathlib import Path
import re
import struct
import tempfile
import time

from agent_tool import SETTING, AgentTool
from browser import Browser, BrowserError
from desktop import center, near_colour, wait_until
from evidence import Evidence
from scenarios.command_panel_clicks import PANES, box_in_pane, open_split_view
from steps import Case, run_cases, with_new_profile


PAGE = "curlew"
FILE = "agent-pages.html"
POINTER, SECOND_POINTER = (41, 184, 115), (31, 148, 214)


class Page:
    """One tab, used by its refs."""

    def __init__(self, case: Case, tool: AgentTool, tab: str):
        self.case, self.tool, self.tab = case, tool, tab

    def ask(self, command: str, *words: object) -> dict:
        return self.tool.ask(command, "--tab", self.tab, *words)

    def error(self, command: str, *words: object) -> dict:
        return self.tool.reply(command, "--tab", self.tab, *words).get("error", {})

    def ref(self, name: str) -> str:
        """The ref of the element whose line in a new snapshot has this name."""
        outline = self.ask("snapshot")["snapshot"]
        line = next((line for line in outline.splitlines() if f'"{name}"' in line and "[e" in line), "")
        found = re.search(r"\[(e\d+)\]", line)
        if not found:
            raise BrowserError(f"The snapshot has no {name!r}: {outline[:2000]}")
        return found[1]

    def start_observing(self) -> float:
        return time.monotonic()

    def observed(self, page: str, event: str, since: float, timeout: float = 5) -> dict | None:
        return self.case.site.wait(page, event, since=since, timeout=timeout)

    def state(self, page: str = PAGE) -> dict:
        state = self.case.site.state(page)
        if not state:
            raise BrowserError(f"No state report from {page}")
        return state

    def arrives(self, target: str, *words: object, event: str = "click", page: str = PAGE) -> bool:
        """Clicks, and tells whether the page saw it on this element."""
        started = self.start_observing()
        self.ask("click", *words)
        found = self.observed(page, event, started)
        return bool(found) and found["data"]["target"] == target and found["data"]["trusted"]


class IsolatedPage(Page):
    """Read measurements and trusted input from the fixture without requiring a second loopback request."""

    def start_observing(self) -> float:
        return self.tool.value(self.tab, "window.agentEvents.length")

    def observed(self, page: str, event: str, since: float, timeout: float = 5) -> dict | None:
        frame = page.removeprefix(PAGE).removeprefix("-")
        script = (f"window.agentEvents.slice({since}).find(e => e.event === {json.dumps(event)}"
                  f" && e.frame === {json.dumps(frame)})")
        return wait_until(lambda: self.tool.value(self.tab, script), timeout)

    def state(self, page: str = PAGE) -> dict:
        script = ("({innerWidth, innerHeight, boxes: {foreign: foreign.getBoundingClientRect().toJSON()}})"
                  if page == PAGE else "({boxes: {inner: window.foreignBox}})")
        state = self.tool.value(self.tab, script)
        if not state or not all(state["boxes"].values()):
            raise BrowserError(f"No measurements from {page}")
        return state


def shown_page(case: Case, file: str = FILE) -> Page:
    case.browser.open(f"/{file}?name={PAGE}", PAGE, "l")
    tool = AgentTool(case.browser)
    return Page(case, tool, tool.tab(PAGE))


def hidden_page(case: Case) -> Page:
    """In a tab that nobody has looked at yet."""
    tool = AgentTool(case.browser)
    tab = tool.ask("tab", "open", f"{case.site.origin}/{FILE}?name={PAGE}&isolated")["id"]
    page = IsolatedPage(case, tool, tab)
    page.ask("wait", "--load")
    if not wait_until(lambda: tool.value(tab, "Boolean(window.sameBox && window.foreignBox)"), 10):
        raise BrowserError("The isolated page did not finish loading both frames")
    return page


def picture_size(answer: dict) -> tuple[int, int]:
    """The tool saves the picture and answers with its path. Width and height stand at the same place in every PNG."""
    return struct.unpack(">II", Path(answer["path"]).read_bytes()[16:24])


def reading(case: Case, page: Page) -> None:
    outline = page.ask("snapshot")["snapshot"]
    path = case.path("outline.txt")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(outline, encoding="utf-8")
    for name in ("Send letter", "Mail", "Size", "Remember me", "our very long terms", "Inner button"):
        case.check(f"the snapshot has {name}", name in outline, outline)
    case.check("the text has the words of the page", "Please read these words" in str(page.ask("text")))
    state = page.state()
    size = picture_size(page.ask("screenshot"))
    case.check("a picture has one dot for each point", size == (state["innerWidth"], state["innerHeight"]),
               {"picture": size, "page": [state["innerWidth"], state["innerHeight"]]})


def fields(case: Case, page: Page) -> None:
    def value(name: str, key: str = "value") -> object:
        return page.tool.value(page.tab, f"document.getElementById('{name}').{key}")

    answer = page.ask("fill", "--ref", page.ref("Mail"), "new שלום")
    case.check("the answer shows the field", 'value="new שלום"' in answer.get("element", ""), answer)
    case.check("fill replaces what was there", value("mail") == "new שלום", value("mail"))
    page.ask("type", "--ref", page.ref("Mail"), "!")
    page.ask("press", "Backspace")
    page.ask("press", "Backspace")
    case.check("keys arrive one by one", value("mail") == "new שלו", value("mail"))
    page.ask("fill", "--ref", page.ref("Day"), "2026-12-23")
    case.check("a date is filled in", value("day") == "2026-12-23", value("day"))
    answer = page.ask("choose", "--ref", page.ref("Size"), "Large")
    case.check("the answer shows the choice", "Large" in answer.get("element", ""), answer)
    case.check("an option is chosen", value("size") == "Large", value("size"))
    for number in range(1, 7):
        page.ask("fill", "--ref", page.ref(f"Digit {number}"), number)
    page.ask("fill", "--ref", page.ref("Digit 3"), 9)
    digits = page.tool.value(page.tab, "[...code.children].map(field => field.value).join('')")
    case.check("each of six equal fields gets its own digit", digits == "129456", digits)
    answer = page.ask("click", "--ref", page.ref("Remember me"))
    case.check("the answer says that the box is ticked", answer.get("element", "").endswith(" checked"), answer)
    case.check("a box is ticked through its label", value("hides-its-box", "checked") is True)


def clicks(case: Case, page: Page) -> None:
    send = page.ref("Send letter")
    case.check("a click arrives", page.arrives("send", "--ref", send))
    case.check("a double click arrives", page.arrives("send", "--ref", send, "--count", 2, event="dblclick"))
    case.check("a link over two lines is hit", page.arrives("link", "--ref", page.ref("our very long terms")))
    case.check("a button that is only a drawn icon is hit", page.arrives("icon", "--ref", page.ref("Open menu")))
    case.check("a button in a frame of the same site is hit",
               page.arrives("inner", "--ref", page.ref("Inner button"), page=f"{PAGE}-same"))

    started = page.start_observing()
    error = page.error("click", "--ref", page.ref("Buy now"))
    case.check("a covered button is not pressed, and the answer says what lies there",
               error.get("code") == "notVisible" and "We use cookies" in error.get("message", ""), error)
    time.sleep(1)
    case.check("nothing else got that click", not page.observed(PAGE, "mousedown", started, timeout=0))


def foreign_frame(case: Case, page: Page) -> None:
    frame = page.state()["boxes"]["foreign"]
    inner = page.state(f"{PAGE}-foreign")
    cross_origin = page.tool.value(page.tab, "document.getElementById('foreign').contentDocument === null")
    if not case.check("control: the frame of another site is there", inner and cross_origin):
        return
    x, y = center(inner["boxes"]["inner"])
    point = f"{round(frame['x'] + 4 + x)},{round(frame['y'] + 4 + y)}"
    case.check("a click on a point reaches a frame of another site",
               page.arrives("inner", "--point", point, page=f"{PAGE}-foreign"))


def dragging(case: Case, page: Page) -> None:
    started = page.start_observing()
    page.ask("drag", "--ref", page.ref("Goods"), "--to", page.ref("Basket"))
    drop = page.observed(PAGE, "drop", started)
    case.check("what is dragged arrives", bool(drop) and drop["data"]["text"] == "goods", drop)


def uploading(case: Case, page: Page) -> None:
    """Two files, because a field does not tell the page about the same one twice."""
    with tempfile.TemporaryDirectory(prefix="agent-", dir=Path.home().resolve()) as folder:
        plain, letter, link = (Path(folder) / name for name in ("plain.txt", "letter.txt", "link.txt"))
        plain.write_text("plain", encoding="utf-8")
        letter.write_text("letter", encoding="utf-8")
        link.symlink_to(letter)
        for name, place, arrives in (("a file goes into the hidden field of its button", plain, plain),
                                     ("a file behind a link goes there too", link, letter)):
            started = page.start_observing()
            page.ask("upload", "--ref", page.ref("Add a file"), str(place))
            files = page.observed(PAGE, "files", started)
            case.check(name, bool(files) and files["data"]["names"] == [arrives.name], files)


STEPS = {"reading": reading, "fields": fields, "clicks": clicks, "a frame of another site": foreign_frame,
         "dragging": dragging, "uploading": uploading}


def all_steps(open_page: Callable[[Case], Page]) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        page = open_page(case)
        for step in STEPS.values():
            step(case, page)
        case.look("afterwards")
    return action


def zoomed(case: Case) -> None:
    page = shown_page(case)
    corner = case.browser.origin(PAGE, center(case.browser.window()["frame"]))
    before = case.site.state(PAGE)["innerWidth"]
    for _ in range(4):  # 110, 125, 150, 175 percent.
        case.desktop.key("=", "cmd")
        time.sleep(0.5)
    if not case.check("control: the page is larger",
                      wait_until(lambda: case.site.state(PAGE)["innerWidth"] < before * 0.8, 5)):
        return
    case.look("zoomed")
    clicks(case, page)
    page.ask("click", "--ref", page.ref("Send letter"))
    time.sleep(1)
    state = case.site.state(PAGE)
    larger = before / state["innerWidth"]
    place = [start + larger * along for start, along in zip(corner, center(state["boxes"]["send"]))]
    case.check("the pointer is where the agent clicked", has_pointer(case, case.look("pointer"), place))


def one_element(case: Case) -> None:
    """What 0.3.5 cannot do has a case of its own, because the case ends there at the first command."""
    page = shown_page(case)
    button = page.tool.value(page.tab, "(({x, y, width, height}) => [x, y, width, height])("
                             "document.getElementById('send').getBoundingClientRect())")
    size = picture_size(page.ask("screenshot", "--ref", page.ref("Send letter")))
    case.check("a picture of a button shows only the button",
               all(0 <= found - wanted < 2 for found, wanted in zip(size, button[2:])),
               {"picture": size, "button": button})
    page.ask("fill", "--ref", page.ref("Mail"), "new")
    page.ask("fill", "--ref", page.ref("Mail"), " and more", "--append")
    refused = page.error("fill", "--ref", page.ref("Day"), "2026-12-23", "--append")
    mail, day = (page.tool.value(page.tab, f"{name}.value") for name in ("mail", "day"))
    case.check("a text is added to a field", mail == "new and more", mail)
    case.check("nothing can be added to a date", refused.get("code") == "pageError" and not day, refused)


def bars(case: Case) -> None:
    page = shown_page(case, "agent-bars.html")
    below = page.ref("Under the bar")
    page.ask("eval", "scrollTo(0, 1480)")
    state = case.site.state(PAGE)["boxes"]
    if case.check("control: the button is under the bar", 0 <= state["below"]["y"] < state["bar"]["height"], state):
        case.check("a button under a bar at the top is hit", page.arrives("below", "--ref", below))
        case.look("bar")

    started = time.monotonic()
    error = page.error("click", "--ref", page.ref("Choose a city"))
    case.check("a list that opens under the mouse is seen before the press",
               error.get("code") == "notVisible" and "Haifa and Eilat" in error.get("message", ""), error)
    time.sleep(1)
    case.check("nothing in that list is pressed", not case.site.events(PAGE, "mousedown", since=started))


def alert(case: Case) -> None:
    page = shown_page(case)
    started = time.monotonic()
    error = page.error("click", "--ref", page.ref("Ask first"))
    seconds = round(time.monotonic() - started, 1)
    case.look("alert")
    case.check("a click that opens an alert says so at once", error.get("code") == "dialogOpen" and seconds < 5,
               {"error": error, "seconds": seconds})
    page.ask("dialog", "accept")
    case.check("the page goes on afterwards", page.arrives("send", "--ref", page.ref("Send letter")))


def has_pointer(case: Case, image: Path, place: tuple[float, float], colour: tuple[int, ...] = POINTER) -> bool:
    x, y = place
    seen = case.desktop.pixels(image, [(x + 8, y + 10), (x + 10, y + 11)])
    return all(near_colour(pixel, colour, 40) for pixel in seen)


def pointer(case: Case) -> None:
    """The user sees where the agent clicks. The page and the pictures of the agent know nothing of it."""
    page = shown_page(case)
    on_screen = center(case.browser.box(PAGE, "send"))
    on_page = center(case.site.state(PAGE)["boxes"]["send"])
    case.check("control: no pointer before the first click", not has_pointer(case, case.shoot("before"), on_screen))
    send = page.ref("Send letter")
    case.check("the click goes through the pointer", page.arrives("send", "--ref", send))
    time.sleep(1)
    case.check("a pointer shows where the agent clicked", has_pointer(case, case.look("pointer"), on_screen))
    picture = Path(page.ask("screenshot")["path"])
    case.check("the picture that the agent takes has no pointer", not has_pointer(case, picture, on_page))
    page.ask("click", "--ref", send, "--count", 2)
    case.check("a click by the user goes through it as well",
               case.site.wait(PAGE, "click", since=case.browser.click_page(PAGE, "send"), timeout=5))


def two_pointers(case: Case) -> None:
    """Two agents work side by side. Each has its own pointer, in its pane and in its color."""
    open_split_view(case, Path(FILE).stem)
    places = [center(box_in_pane(case, name, "send")) for name in PANES]
    for name, agent in zip(PANES, ("first agent", "second agent")):
        tool = AgentTool(case.browser, agent)
        page = Page(case, tool, tool.tab(name))
        page.ask("click", "--ref", page.ref("Send letter"))
    time.sleep(1)
    image = case.look("two-pointers")
    for place, colour, which in zip(places, (POINTER, SECOND_POINTER), ("first", "second")):
        case.check(f"the {which} agent has its pointer in its pane", has_pointer(case, image, place, colour))


def frame_trial(case: Case, previously_shown: bool) -> None:
    page = hidden_page(case)
    if previously_shown:
        page.tool.ask("tab", "select", page.tab)
        time.sleep(1)
        case.browser.open("/titled.html?name=front", "front")
    tabs = page.tool.ask("tab", "list")
    selected = next(tab["isSelected"] for tab in tabs if tab["id"] == page.tab)
    case.check("control: the test tab is behind", not selected)
    for step in (reading, fields, clicks):
        step(case, page)
    before = page.tool.value(page.tab, "window.frameGeometry()")
    inner = page.state(f"{PAGE}-foreign")["boxes"]["inner"]
    cross_origin = page.tool.value(page.tab, "document.getElementById('foreign').contentDocument === null")
    if not case.check("control: the frame of another site is there", inner and cross_origin):
        return
    frame = before["frame"]
    x, y = center(inner)
    point = [round(frame["x"] + 4 + x), round(frame["y"] + 4 + y)]
    start = page.start_observing()
    trace = {"before": before, "button": inner, "point": point, "sent": time.time()}
    try:
        trace["answer"] = page.ask("click", "--point", f"{point[0]},{point[1]}")
        trace["returned"] = time.time()
        found = page.observed(f"{PAGE}-foreign", "click", start)
        trace["observed"] = time.time()
        trace["click"] = found
        trace["after"] = page.tool.value(page.tab, "window.frameGeometry()")
        trace["events"] = page.tool.value(page.tab, f"window.agentEvents.slice({start})")
        trace["afterButton"] = page.tool.value(page.tab, "window.measureForeignButton()")
    finally:
        case.save("frame-click.json", trace)
    case.check("a click on a point reaches a frame of another site",
               bool(found) and found["data"]["target"] == "inner" and found["data"]["trusted"], trace)


def run(browser: Browser, evidence: Evidence) -> None:
    if not AgentTool(browser).is_in_app(evidence, "agent pages"):
        return
    browser.hidden_settings = (SETTING,)
    cases = {}
    for number in range(1, 26):
        for shown, name in ((False, "a tab that was never shown"), (True, "a tab that is not selected")):
            cases[f"agent, {name}, round {number:02d}"] = with_new_profile(partial(frame_trial, previously_shown=shown))
    run_cases(browser, evidence, cases)
