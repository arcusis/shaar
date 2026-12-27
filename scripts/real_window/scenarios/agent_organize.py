# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""An AI agent keeps the sidebar in order: many tabs with one command, pins, folders, Spaces, favorites (#4265).

The unit tests cover what each command changes. Here the sidebar of a real window has hundreds of tabs, the user works
in it at the same time, and the app starts again. An older version does not know the commands, so the first check fails.
"""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import time
from urllib.parse import parse_qs, urlsplit

from agent_tool import SETTING, AgentTool
from browser import Browser
from desktop import wait_until
from evidence import Evidence
from scenarios.long_history import check_kept
from scenarios.long_sidebar import name_of, start_saved
from scenarios.many_tabs import SAVE_SECONDS, loaded_pages, with_pages
from scenarios.session import press_key
from steps import Case, run_cases
from tabs import check_on_screen, close_with_mouse, open_page, quit_app, row


MANY, FEW = 300, 12
REST = 0.2  # Between two moves. Without it the window cannot be read on macOS 27 while the agent works.
WRONG, REOPENED = 40, 25  # Shaar keeps so many closed tabs of a Space for the shortcut.
FRONT, NEW = "front", "new"
PINNED, LOOSE = "pinned", "loose"
TRAVEL, NEWS = "Travel", "News"
TRIP = "Trip"


def page_of(tab: dict) -> str:
    return parse_qs(urlsplit(tab["url"]).query)["name"][0]


def ids(tool: AgentTool) -> dict[str, str]:
    return {page_of(tab): tab["id"] for tab in tool.ask("tab", "list")}


def lists(tool: AgentTool) -> dict[str, list[str]]:
    """The pages in each list of the sidebar, in their order. A folder has its name."""
    names = {folder["id"]: folder["name"] for profile in tool.ask("profiles") for space in profile["spaces"]
             for folder in space.get("folders", [])}
    found: dict[str, list[str]] = {}
    for tab in tool.ask("tab", "list"):
        place = names[tab["folder"]] if "folder" in tab else PINNED if tab.get("isPinned") else LOOSE
        found.setdefault(place, []).append(page_of(tab))
    return found


def difference(found: dict[str, list[str]], expected: dict[str, list[str]]) -> dict:
    """The lists that are not as they should be, short enough to read."""
    return {name: {"found": found.get(name, [])[:20], "expected": expected.get(name, [])[:20]}
            for name in found.keys() | expected.keys() if found.get(name, []) != expected.get(name, [])}


def check_lists(case: Case, check: str, tool: AgentTool, expected: dict[str, list[str]]) -> None:
    wrong = difference(lists(tool), expected)
    case.check(check, not wrong, wrong)


def expanded_folder(browser: Browser, name: str) -> dict | None:
    """The sidebar row of an expanded folder, under the current or pre-0.3.7 VoiceOver label."""
    if folder := browser.element(f"{name}, folder"):
        return folder if folder.get("value") == "expanded" else None
    return browser.element(f"{name}, expanded")


def sorts_many(case: Case) -> None:
    names = [name_of(number) for number in range(1, MANY + 1)]
    start_saved(case, with_pages(FRONT, *names), FRONT)
    tool = AgentTool(case.browser)
    known, begun = ids(tool), time.monotonic()
    case.check("every tab of the user is listed", list(known) == [FRONT, *names], len(known))
    pinned, loose = names[2:12:3], names[14::3]
    expected = {TRAVEL: names[::3], NEWS: names[1::3], PINNED: pinned, LOOSE: [FRONT, *loose]}
    for folder in (TRAVEL, NEWS):
        tool.ask("folder", "create", folder)
        tool.ask("tab", "move", *(known[name] for name in expected[folder]), "--folder", folder)
    tool.ask("tab", "move", *(known[name] for name in pinned), "--pinned")
    case.save("time.json", {"tabs": MANY, "seconds": round(time.monotonic() - begun, 1)})
    check_lists(case, "every tab is where the agent put it", tool, expected)
    case.look("sorted")
    case.check("the sidebar shows the expanded folder", expanded_folder(case.browser, TRAVEL))
    check_on_screen(case, "the user still sees the same page", FRONT, [FRONT])
    opened = loaded_pages(case, begun) - {FRONT}
    case.check("no page was opened for it", not opened, sorted(opened))

    time.sleep(SAVE_SECONDS)
    quit_app(case)
    case.browser.launch()
    check_lists(case, "every tab is there after a new start", tool, expected)
    left = tool.ask("folder", "delete", NEWS)
    case.check("the answer names the tabs of a deleted folder", len(left["tabs"]) == len(expected[NEWS]), left)
    expected[LOOSE] = expected[LOOSE] + expected.pop(NEWS)
    after = lists(tool)
    case.check("they stay without the folder", sorted(after[LOOSE]) == sorted(expected[LOOSE]) and NEWS not in after,
               difference(after, expected))


def user_works_meanwhile(case: Case) -> None:
    """The agent goes on moving single tabs while the user opens one and closes another."""
    names = [name_of(number) for number in range(1, FEW + 1)]
    start_saved(case, with_pages(FRONT, *names), FRONT)
    tool = AgentTool(case.browser)
    known, closed = ids(tool), names[-1]
    tool.ask("folder", "create", TRAVEL)
    is_done = False

    def keep_moving() -> int:
        count = 0
        while not is_done:
            place = TRAVEL if count // (FEW - 1) % 2 == 0 else ""
            tool.ask("tab", "move", known[names[count % (FEW - 1)]], "--folder", place)
            count += 1
            time.sleep(REST)
        return count

    with ThreadPoolExecutor() as pool:
        moving = pool.submit(keep_moving)
        try:
            open_page(case, f"/titled.html?name={NEW}", NEW)
            close_with_mouse(case, closed)
            time.sleep(2)
        finally:
            is_done = True
        case.save("moves.json", {"moves": moving.result()})
    case.look("after-both")
    found = sorted(name for group in lists(tool).values() for name in group)
    expected = sorted([FRONT, NEW, *names[:-1]])
    case.check("what the user opened and closed stays so, and no tab is lost or doubled", found == expected, found)
    check_on_screen(case, "the user still sees the page they opened", NEW, [FRONT, NEW])


def closes_many(case: Case) -> None:
    """One of the pages asks whether to leave it. The others close, and the question goes to the agent."""
    names = [name_of(number) for number in range(1, FEW + 1)]
    start_saved(case, with_pages(FRONT, *names), FRONT)
    tool = AgentTool(case.browser)
    known, asks = ids(tool), names[0]
    tool.value(known[asks], "addEventListener('beforeunload', event => event.preventDefault()), 1")
    tool.ask("click", "--tab", known[asks], "--point", "20,20")  # A page that nobody touched may not ask.
    reply = tool.reply("tab", "close", *(known[name] for name in names))
    error = reply.get("error", {})
    case.check("the agent is asked by the page with changes",
               error.get("code") == "dialogOpen" and known[asks] in error["message"], reply)
    others = wait_until(lambda: sorted(ids(tool)) == sorted([FRONT, asks]), 10, 0.5)
    case.check("the other tabs are closed", others, sorted(ids(tool)))
    tool.ask("dialog", "--tab", known[asks], "accept")
    case.check("the page closes after the answer", wait_until(lambda: list(ids(tool)) == [FRONT], 10, 0.5))
    case.check("the tab of the user is still there", row(case, FRONT))


def comes_back(case: Case) -> None:
    """The agent closed 40 tabs by mistake. The shortcut brings back the last 25, and Recently Closed has the others."""
    names = [name_of(number) for number in range(1, WRONG + 5)]
    start_saved(case, with_pages(FRONT, *names), FRONT)
    tool = AgentTool(case.browser)
    known, wrong = ids(tool), names[2:-2]
    tool.ask("folder", "create", TRAVEL)
    tool.ask("tab", "move", *(known[name] for name in wrong[-6:-2]), "--folder", TRAVEL)
    before = lists(tool)
    tool.ask("tab", "close", *(known[name] for name in wrong))
    case.check("control: the tabs are closed", not set(wrong) & set(ids(tool)), sorted(ids(tool)))
    check_kept(case, "Recently Closed has every one of them", wrong)
    for back in range(1, REOPENED + 1):
        press_key(case.browser, "t", "cmd+shift")
        wait_until(lambda: len(ids(tool)) == len(known) - len(wrong) + back, 5, 0.3)
    case.look("back")
    lost = wrong[:-REOPENED]
    expected = {place: [name for name in found if name not in lost] for place, found in before.items()}
    check_lists(case, "the last ones are back where they were, also in their folder", tool, expected)


def spaces(tool: AgentTool) -> dict[str, dict]:
    return {space["name"]: space for profile in tool.ask("profiles") for space in profile["spaces"]}


def makes_a_space(case: Case) -> None:
    """The user goes on looking at their page while a Space comes and goes."""
    names = [name_of(number) for number in range(1, FEW + 1)]
    start_saved(case, with_pages(FRONT, *names), FRONT)
    tool = AgentTool(case.browser)
    known, moved, favorite = ids(tool), names[:5], names[5]
    made = tool.ask("space", "create", TRIP, "--color", "rose", "--symbol", "airplane")
    tool.ask("tab", "move", *(known[name] for name in moved), "--space", made["id"])
    tool.ask("favorite", "add", known[favorite])
    case.look("space-made")
    check_on_screen(case, "the user still sees the same page", FRONT, [FRONT])

    time.sleep(SAVE_SECONDS)
    quit_app(case)
    case.browser.launch()
    kept = spaces(tool).get(TRIP, {})
    case.check("the Space is there after a new start, with its look",
               (kept.get("id"), kept.get("color"), kept.get("symbol")) == (made["id"], "rose", "airplane"), kept)
    favorites = [page_of(one) for profile in tool.ask("profiles") for one in profile.get("favorites", [])]
    case.check("the favorite is there after a new start", favorites == [favorite], favorites)
    deleted = tool.ask("space", "delete", TRIP)
    case.check("the answer names the pages of the deleted Space", [page_of(tab) for tab in deleted["tabs"]] == moved,
               deleted)
    left = [name for name in ids(tool) if name != favorite]
    case.check("no other tab went with it", left == [FRONT, *names[6:]], left)
    check_on_screen(case, "the user still sees the same page after that", FRONT, [FRONT])


def run(browser: Browser, evidence: Evidence) -> None:
    if not AgentTool(browser).is_in_app(evidence, "agents sort tabs"):
        return
    browser.hidden_settings = (SETTING,)
    run_cases(browser, evidence, {
        "agents sort hundreds of tabs": sorts_many,
        "agents sort tabs while the user works": user_works_meanwhile,
        "agents close many tabs": closes_many,
        "the user takes back what an agent closed": comes_back,
        "agents make and delete a Space": makes_a_space})
