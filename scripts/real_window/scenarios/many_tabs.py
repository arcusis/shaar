# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Many profiles, Spaces and tabs: only the page in use opens, and nothing gets lost.

A saved tab has no page until it is used. The cases start with saved tabs that were never opened and look at what the
pages report: which of them load, and which are on screen.

The waiting times come from the pages too. Reading the elements of the app can slow it down, so each size is measured
twice: in a process whose elements nobody has read, and in one where they were read before. 1,000 tabs in 2 Spaces
and in 20 tell whether the number of Spaces matters. A wait of more than five seconds leaves a sample of the app.
"""

from __future__ import annotations

from collections.abc import Callable
import json
import re
import subprocess
import threading
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.long_sidebar import copies, name_of, new_id, start_saved
from scenarios.move_between_windows import is_drawn
from scenarios.session import choose_menu, find, kill, press
from scenarios.temporary_pages import SLEEP_MINUTES, drag_to_window, is_beside, side_by_side
import speed
from steps import Case, run_cases
from tabs import check_on_screen, click_tabs, comes_on_screen, quit_app, row, window_of_tab, window_rows


PROFILES, SPACES, TABS_PER_SPACE = 10, 30, 100
FRONT, OTHER, MOVED, TARGET = "front", "other", "moved", "target"
PINNED, KEPT, ASKS = "pinned", "kept", "asks"
UNOPENED = [f"unopened-{number}" for number in range(1, 5)]  # So few that the list does not scroll.
BUSY = [f"busy-{number:02}" for number in range(1, 21)]
QUIET_SECONDS = 10  # A page that should not open gets this long to do it.
SAVE_SECONDS = 3
KILLS = 3
RELOAD_SECONDS = 10  # Every busy page loads itself again in less.
MAXIMUM_WAIT = 5  # Seconds until the page of a tab or a Space is on screen.
NEXT_SPACE, PREVIOUS_SPACE = ("]", "ctrl+alt"), ("[", "ctrl+alt")
# The app writes changes that never pause after two seconds. The rest is for the write and a slow Mac.
MAXIMUM_LOST_SECONDS = 3
PAUSE = 0.25  # After a pause this long 0.3.4 writes too, and the case shows nothing.
SAVED_TIME = re.compile(r"Page busy-\d+ at (\d+)")


# Saved sessions

def selected_space(session: dict) -> dict:
    return next(space for space in session["spaces"] if space["id"] == session["selectedSpaceID"])


def with_profiles(session: dict, profiles: int, spaces: int = SPACES, tabs_per_space: int = TABS_PER_SPACE) -> dict:
    """Equal Spaces, spread over this many profiles. The first tab of the first Space is in front."""
    first = selected_space(session)
    tab, profile = first["tabs"][0], next(item for item in session["profiles"] if item["id"] == first["profileID"])
    session["profiles"] = [profile] + [{**profile, "id": new_id(), "name": f"Profile {number}"}
                                       for number in range(2, profiles + 1)]
    session["spaces"] = []
    for number in range(1, spaces + 1):
        tabs = copies(tab, [f"space-{number}-{name_of(position)}" for position in range(1, tabs_per_space + 1)])
        session["spaces"].append({
            **first, "id": new_id(), "name": f"Space {number}", "folders": [], "tabs": tabs,
            "profileID": session["profiles"][(number - 1) % profiles]["id"], "selectedTabID": tabs[0]["id"]})
    session["selectedSpaceID"] = session["spaces"][0]["id"]
    return session


def with_pages(*names: str, pinned: tuple[str, ...] = ()) -> Callable[[dict], dict]:
    """These tabs in the selected Space, the pinned ones first. The first tab that is not pinned is in front."""
    def change(session: dict) -> dict:
        space = selected_space(session)
        tabs = copies(space["tabs"][0], [*pinned, *names])
        for tab in tabs[:len(pinned)]:
            tab["isPinned"] = True
        space.update(tabs=tabs, selectedTabID=tabs[len(pinned)]["id"])
        return session
    return change


def with_busy_pages(session: dict) -> dict:
    """One quiet page in front, and pages that Shaar opens at the start because they are kept alive."""
    space = selected_space(with_pages(FRONT, *BUSY)(session))
    for tab in space["tabs"][1:]:
        tab.update(keepAlive=True, url=tab["url"].replace("/titled.html", "/busy.html"))
    return session


def saved_sessions(case: Case) -> list[dict]:
    file = case.browser.data_directories()[0] / "workspace.json"
    return [window["session"] for window in json.loads(file.read_text())["windows"]]


def saved_tabs(session: dict) -> list[dict]:
    return [tab for space in session["spaces"] for tab in space["tabs"]]


def loaded_pages(case: Case, since: float = 0) -> set[str]:
    """Every page that loaded, whichever tab it is in."""
    with case.site.changed:
        return {item["page"] for item in case.site.reports if item["event"] == "load" and item["received"] >= since}


# Waiting times. Nothing before a measurement reads the elements of the app.

def page_after_key(case: Case, name: str, key: tuple[str, str], page: str) -> dict:
    """From a shortcut to the moment when the page says that it is in view."""
    wait = speed.Wait(case, name)
    case.desktop.key(*key)
    while not (shown := speed.seen(case, page, wait.started)) and wait.passed() < speed.LIMIT:
        wait.sample_when_stuck()
        time.sleep(0.05)
    return wait.result(shown)


def read_elements(case: Case, name: str) -> dict:
    """How long the app takes to tell all its elements. That can last longer than the helper waits."""
    sample = threading.Timer(speed.STUCK, speed.keep_sample, (case, name))
    started = time.monotonic()
    sample.start()
    try:
        elements = sum(1 for _ in walk(case.desktop.tree(case.browser.pid)))
    except subprocess.TimeoutExpired:
        elements = None
    sample.cancel()
    sample.join()
    return {"seconds": round(time.monotonic() - started, 2), "elements": elements}


def one_round(case: Case, name: str) -> dict[str, dict]:
    """A new page, the next Space, a new page there, and back. Ends early when something never came."""
    steps = {
        "new page": lambda: speed.page_wait(case, f"{name}-1"),
        "next Space": lambda: page_after_key(case, f"{name}-next", NEXT_SPACE, f"space-2-{name_of(1)}"),
        "new page there": lambda: speed.page_wait(case, f"{name}-2"),
        "back to the first Space": lambda: page_after_key(case, f"{name}-back", PREVIOUS_SPACE, f"{name}-1")}
    found = {}
    for step, measure in steps.items():
        found[step] = measure()
        if not found[step]["seconds"]:
            break
    return found


def start_and_wait(case: Case, page: str) -> dict:
    """From the start of the app to its page, and whether the app then came to rest."""
    started = time.monotonic()
    case.browser.launch()
    loaded = case.site.wait(page, "load", since=started, timeout=speed.LIMIT)
    if not loaded:
        raise BrowserError(f"The app did not start with Page {page}")
    return {"seconds": round(loaded["received"] - started, 2), "at rest after it": speed.wait_for_calm(case)}


def waiting_times(profiles: int, spaces: int, tabs_per_space: int) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        first = f"space-1-{name_of(1)}"
        start_saved(case, lambda session: with_profiles(session, profiles, spaces, tabs_per_space), first)
        speed.wait_for_calm(case)
        quit_app(case)
        case.path("").mkdir(parents=True, exist_ok=True)
        saved = case.browser.data_directories()[0] / "workspace.json"
        session = saved.read_bytes()
        found: dict[str, dict] = {}
        for name in ("untouched", "read"):
            saved.write_bytes(session)
            times = found[name] = {"start": start_and_wait(case, first)}
            if name == "read":
                times["reading the elements"] = read_elements(case, "reading")
                speed.wait_for_calm(case)
            times |= one_round(case, name)
            case.shoot(f"{name}-end")
            case.save("waits.json", found)
            if name == "read":
                times["reading them again"] = read_elements(case, "reading-again")
                case.save("waits.json", found)
            if not case.browser.quit():  # It can stand still. The next process gets the first file anyway.
                case.browser.stop()
        for name, times in found.items():
            seconds = {step: times.get(step, {}).get("seconds") for step in (*times, "back to the first Space")}
            case.check(f"measured: seconds that a person waits, elements {name}", None not in seconds.values(), seconds)
    return action


# 3,000 saved tabs

def start_with_all(case: Case) -> None:
    first, second, next_space = (f"space-{space}-{name_of(tab)}" for space, tab in ((1, 1), (1, 2), (2, 1)))
    started = time.monotonic()
    start_saved(case, lambda session: with_profiles(session, PROFILES), first)
    known = [tab["id"] for tab in saved_tabs(saved_sessions(case)[0])]
    time.sleep(QUIET_SECONDS)
    # The first page of a new profile is loaded before the saved session is made.
    expected = {name_of(1), first}

    def check_opened(name: str, *pages: str) -> None:
        opened = loaded_pages(case, started)
        case.check(name, opened == expected | {*pages}, sorted(opened - {name_of(1)}))

    check_opened("only the selected page opens at the start")
    waits = {"second tab": page_after_key(case, "second-tab", ("2", "cmd"), second)}
    time.sleep(2)
    check_opened("the change to a tab opens only its page", second)
    waits["next Space"] = page_after_key(case, "next-space", NEXT_SPACE, next_space)
    time.sleep(2)
    check_opened("a change of the Space opens only its selected page", second, next_space)
    case.save("waits.json", waits)
    seconds = {step: wait["seconds"] for step, wait in waits.items()}
    case.check(f"the page of another tab and of the next Space comes within {MAXIMUM_WAIT} seconds",
               all(found is not None and found <= MAXIMUM_WAIT for found in seconds.values()), seconds)
    case.look("next-space")
    quit_app(case)
    now = [tab["id"] for tab in saved_tabs(saved_sessions(case)[0])]
    case.check("all 3,000 tabs are saved in their order",
               len(now) == SPACES * TABS_PER_SPACE and now == known, {"before": len(known), "after": len(now)})


# A tab moves to a second window

def leave_unopened(case: Case) -> None:
    """The tab is saved and was never opened."""
    start_saved(case, with_pages(FRONT, OTHER, MOVED), FRONT)


def leave_open(case: Case) -> None:
    leave_unopened(case)
    click_tabs(case, MOVED, FRONT)


def sleepable_pages(case: Case) -> Callable[[dict], dict]:
    """The loopback site is a development host, so its tabs must stay awake. A local HTML document
    can sleep and still report its own visibility to the same server after a move or a reopen.
    """
    file = case.path("moved.html").resolve()
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text(f"""<!doctype html><title>Page {MOVED}</title><h1>Page {MOVED}</h1>
<script>
  function report(event) {{
    navigator.sendBeacon("{case.site.origin}/report", JSON.stringify({{
      page: "{MOVED}", event, state: {{hidden: document.hidden}}, data: {{}}, at: Date.now() / 1000
    }}));
  }}
  addEventListener("load", () => report("load"));
  setInterval(() => report("state"), 250);
</script>""", encoding="utf-8")

    def change(session: dict) -> dict:
        space = selected_space(with_pages(FRONT, OTHER, MOVED)(session))
        space["tabs"][-1]["url"] = file.as_uri()
        return session
    return change


def let_sleep(case: Case) -> None:
    start_saved(case, sleepable_pages(case), FRONT)
    quit_app(case)
    subprocess.run(["defaults", "write", case.browser.info["CFBundleIdentifier"],
                    "settingsSleepTimeoutMinutes", "-int", str(SLEEP_MINUTES)], check=True)
    case.browser.launch()
    if not comes_on_screen(case, FRONT, 20):
        raise BrowserError("The app did not start again with its page")
    click_tabs(case, MOVED, FRONT)
    if not wait_until(lambda: "Sleeping" in row(case, MOVED)["label"], (SLEEP_MINUTES + 4) * 60, 5):
        raise BrowserError("The tab did not go to sleep")


def move_and_close(prepare: Callable[[Case], None]) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        prepare(case)
        first = case.browser.window()["id"]
        case.browser.open_window("cmd")
        second = case.browser.window_id
        case.browser.open(f"/titled.html?name={TARGET}", TARGET, "l")
        if not side_by_side(case, first, second):
            raise BrowserError("The two windows did not go side by side")
        time.sleep(1)
        if not case.check("control: the page in front is on screen before the move", is_drawn(case, "before")):
            return
        drag_to_window(case, MOVED, TARGET)
        case.look("moved")
        if not is_beside(case, MOVED, TARGET):
            raise BrowserError("The tab did not move to the other window")
        case.check("the page in front of the first window stays on screen", is_drawn(case, "after"))
        case.check("the first window has the tab no longer", not is_beside(case, MOVED, FRONT))
        case.desktop.click(*center(row(case, MOVED)["frame"]))
        check_on_screen(case, "the moved tab shows its page in the second window", MOVED, [MOVED, TARGET])
        close_second(case, first, second)
    return action


def close_second(case: Case, first: int, second: int) -> None:
    """Closes the window with the moved tab and brings it back."""
    case.browser.bring_window_forward(second)
    case.desktop.key("w", "cmd+shift")
    if not wait_until(lambda: all(item["id"] != second for item in case.browser.windows()), 8):
        raise BrowserError("Shift-Command-W did not close the window")
    time.sleep(2)
    case.look("closed")
    case.check("the page of the first window stays on screen when the other window closes",
               is_drawn(case, "after-closing"))
    case.browser.window_id = first
    case.browser.bring_window_forward(first)
    click_tabs(case, OTHER, FRONT)
    choose_menu(case.browser, "History", "Reopen Last Closed Window")
    returned = wait_until(lambda: is_beside(case, MOVED, TARGET), 10, 0.5)
    case.look("reopened")
    if case.check("the closed window returns with the moved tab", returned):
        check_on_screen(case, "the moved tab shows its page again", MOVED, [MOVED, TARGET])


# Many tabs close together

def close_others(case: Case) -> None:
    case.desktop.right_click(*center(row(case, KEPT)["frame"]))
    press(case.browser, "Close Other Tabs", "AXMenuItem")


def clear(case: Case) -> None:
    press(case.browser, "Clear", "AXButton")
    press(case.browser, "Close Tabs", "AXButton")


def labels(case: Case) -> list[str]:
    window = case.browser.desktop.tree(case.browser.pid)
    return [node.get("label", "") for node in window_rows(window)]


def has_only(case: Case, *texts: str) -> bool:
    """Whether the sidebar has one tab for each of these texts and no other."""
    shown = labels(case)
    return len(shown) == len(texts) and all(any(text in label for label in shown) for text in texts)


def type_draft(case: Case) -> None:
    started = case.browser.click_page(ASKS, "draft")
    time.sleep(0.3)
    case.desktop.type("unsaved")
    if not wait_until(lambda: any(item["data"]["value"] == "unsaved"
                                  for item in case.site.events(ASKS, "draft", since=started)), 5):
        raise BrowserError("The page did not receive the typed text")


def close_group(close: Callable[[Case], None], *staying: str) -> Callable[[Case], None]:
    """Closes open and unopened tabs together. The page with unsaved text is in front and asks."""
    def action(case: Case) -> None:
        start_saved(case, with_pages(FRONT, KEPT, OTHER, *UNOPENED, pinned=(PINNED,)), FRONT)
        click_tabs(case, KEPT, OTHER)
        case.browser.open(f"/leave.html?name={ASKS}", ASKS)
        type_draft(case)
        started = time.monotonic()
        case.look("before")
        close(case)
        asked = case.check("the page with unsaved text asks", find(case.browser, "Leave this page?"))
        case.look("asked")
        if not asked:
            return
        press(case.browser, "Cancel", "AXButton")
        stays = [f"Page {name}" for name in staying]
        alone = wait_until(lambda: has_only(case, *stays, "Unsaved page"), 8, 0.5)
        time.sleep(2)
        case.look("cancelled")
        case.check("Cancel keeps that page, and the other tabs are closed", alone and case.site.state(ASKS),
                   labels(case))
        close(case)
        if not find(case.browser, "Leave this page?"):
            raise BrowserError("The page did not ask the second time")
        press(case.browser, "Leave", "AXButton")
        alone = wait_until(lambda: has_only(case, *stays), 8, 0.5)
        time.sleep(2)
        case.look("left")
        case.check("Leave closes it too, and only the right tabs stay", alone, labels(case))
        opened = loaded_pages(case, started) & set(UNOPENED)
        case.check("no closed tab opened its page first", not opened, sorted(opened))
        check_saved(case, stays)
    return action


def check_saved(case: Case, titles: list[str]) -> None:
    quit_app(case)
    saved = [tab["title"] for tab in selected_space(saved_sessions(case)[0])["tabs"]]
    case.check("the saved session has the same tabs", saved == titles, saved)


# A pinned tab belongs to all windows, and each window has its own page in it

def pin_row(case: Case, tab: str) -> dict:
    """The first row in the window with this tab. The pinned tabs stand first."""
    rows = window_rows(window_of_tab(case.browser, f"Page {tab}"))
    if not rows:
        raise BrowserError(f"No window has a tab named Page {tab}")
    return rows[0]


def saved_pin(case: Case, tab: str) -> dict:
    """The pinned tab that the file keeps for the window with this tab."""
    for session in saved_sessions(case):
        tabs = saved_tabs(session)
        if any(item["title"] == f"Page {tab}" for item in tabs):
            return next((item for item in tabs if item["isPinned"]), {})
    return {}


def go_in_pin(case: Case, window: int, tab: str, name: str) -> None:
    """Opens another page in the pinned tab of the window that has this tab."""
    case.browser.window_id = window
    if not case.browser.bring_window_forward(window):
        raise BrowserError(f"The window with Page {tab} did not come forward")
    case.desktop.click(*center(pin_row(case, tab)["frame"]))
    if not comes_on_screen(case, PINNED, 15):
        raise BrowserError(f"The pinned tab of the window with Page {tab} did not show its page")
    case.browser.open(f"/titled.html?name={name}", name, "l")


def is_page(label: str, saved: dict, name: str) -> bool:
    """The row shows the title of this page, and the file has its title and address."""
    return f"Page {name}," in label and saved.get("title") == f"Page {name}" \
        and saved.get("url", "").endswith(f"name={name}")


def pinned_in_two_windows(case: Case) -> None:
    start_saved(case, with_pages(FRONT, pinned=(PINNED,)), FRONT)
    first = case.browser.window()["id"]
    case.browser.open_window("cmd")
    second = case.browser.window_id
    case.browser.open(f"/titled.html?name={TARGET}", TARGET, "l")
    if not side_by_side(case, first, second):
        raise BrowserError("The two windows did not go side by side")

    def check(name: str, in_first: str, in_second: str) -> None:
        time.sleep(SAVE_SECONDS)
        shown = [(pin_row(case, tab).get("label", ""), saved_pin(case, tab)) for tab in (FRONT, TARGET)]
        case.check(name, is_page(*shown[0], in_first) and is_page(*shown[1], in_second),
                   [(label, saved.get("url")) for label, saved in shown])

    check("control: the pinned tab has its title and address in both windows", PINNED, PINNED)
    go_in_pin(case, first, FRONT, "first-place")
    case.look("changed-in-first")
    check("another page in the pinned tab of one window leaves the other window alone", "first-place", PINNED)
    go_in_pin(case, second, TARGET, "second-place")
    case.look("changed-in-second")
    check("each window has its own title and address in the pinned tab", "first-place", "second-place")
    quit_app(case)
    case.browser.launch()
    wait_until(lambda: len(case.browser.large_windows()) == 2, 15)
    time.sleep(3)
    case.look("relaunched")
    check("each window keeps its own title and address after a relaunch", "first-place", "second-place")


# The app is killed while pages load

def longest_pause(times: list[float]) -> float:
    return max((later - earlier for earlier, later in zip(times, times[1:])), default=float("inf"))


def newest_saved(sessions: list[dict]) -> float:
    """When the newest page loaded that the file knows, in seconds since 1970. 0 without one."""
    found = (SAVED_TIME.match(tab["title"]) for session in sessions for tab in saved_tabs(session))
    return max((int(match[1]) / 1000 for match in found if match), default=0)


def change_times(case: Case, since: float) -> list[float]:
    """When a busy page got a new title. Each one makes the app save."""
    return sorted(item["received"] for name in BUSY for event in ("load", "title")
                  for item in case.site.events(name, event, since=since))


def kill_while_loading(case: Case) -> None:
    start_saved(case, with_busy_pages, FRONT)
    tabs = {tab["id"] for tab in saved_tabs(saved_sessions(case)[0])}
    lost, pauses, kept = [], [], True
    for number in range(KILLS):
        if number:
            case.browser.launch()
        if not wait_until(lambda: set(BUSY) <= loaded_pages(case, since=time.monotonic() - RELOAD_SECONDS), 60, 0.5):
            raise BrowserError("The pages did not load again and again")
        time.sleep(10 + 0.7 * number)  # Not always the same moment between two writes.
        case.shoot(f"loading-{number + 1}")
        pauses.append(round(longest_pause(change_times(case, time.monotonic() - 5)), 2))
        killed = time.time()
        kill(case.browser)
        sessions = saved_sessions(case)
        lost.append(round(killed - newest_saved(sessions), 2))
        kept = kept and {tab["id"] for tab in saved_tabs(sessions[0])} == tabs
    found = {"seconds lost": lost, "longest pause between two changes": pauses}
    case.save("lost.json", found)
    case.check("no tab is lost when the app is killed", kept)
    check = f"at most {MAXIMUM_LOST_SECONDS} seconds are lost when the app is killed while pages load"
    if max(pauses) >= PAUSE:
        case.not_tested(check, found)
    else:
        case.check(check, max(lost) <= MAXIMUM_LOST_SECONDS, found)
    case.browser.launch()
    case.check("the app starts again with its page", comes_on_screen(case, FRONT, 20))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "start with 3000 saved tabs": start_with_all,
        "waiting times with 1000 tabs in 2 Spaces": waiting_times(2, 2, 500),
        "waiting times with 1000 tabs in 20 Spaces": waiting_times(2, 20, 50),
        "waiting times with 3000 tabs in 30 Spaces": waiting_times(PROFILES, SPACES, TABS_PER_SPACE),
        "a tab that was never opened moves to a second window": move_and_close(leave_unopened),
        "an open tab moves to a second window": move_and_close(leave_open),
        "a sleeping tab moves to a second window": move_and_close(let_sleep),
        "Close Other Tabs with open and unopened tabs": close_group(close_others, PINNED, KEPT),
        "Clear with open and unopened tabs": close_group(clear, PINNED),
        "a pinned tab in two windows": pinned_in_two_windows,
        "killed while many pages load": kill_while_loading})
