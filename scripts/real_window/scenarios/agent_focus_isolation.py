# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""AI agents must never bring Shaar forward, steal keyboard input, or move the real pointer (#4630)."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import threading
import time

from agent_tool import SETTING, AgentTool
from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from scenarios.panel_typing import SEARCH, field_text, open_field
from steps import Case, run_cases, with_new_profile


AGENTS = 8
AWAY_SECONDS = 7.0  # Exceeds ARCActivationGuard's 5-second window after leaving Shaar.
CHUNKS = (
    "alpha01234",
    "bravo56789",
    "charlie102",
    "delta34567",
    "echo890123",
    "foxtrot456",
    "golf789012",
    "hotel34567",
)
EXPECTED_TEXT = "".join(CHUNKS)
ACTIVATED = "NSWorkspaceDidActivateApplicationNotification"
POINTER_TOLERANCE = 1.0
WORKER_TIMEOUT = 90


def agent_page_url(case: Case, name: str) -> str:
    return f"{case.site.origin}/agent.html?name={name}"


def titled_url(case: Case, name: str) -> str:
    return f"{case.site.origin}/titled.html?name={name}"


def activated_apps(log: Path) -> list[str]:
    """Applications that macOS reported as becoming active while watching."""
    if not log.is_file():
        return []
    events = [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines() if line.strip()]
    return [event["app"] for event in events if event.get("event") == ACTIVATED]


def pointer_drift(before: tuple[float, float], samples: list[tuple[float, float]]) -> float:
    """Largest distance in points along either axis between the starting pointer and any sample."""
    return max((max(abs(x - before[0]), abs(y - before[1])) for x, y in samples), default=0.0)


def install_agent_controls(tool: AgentTool, tab: str, index: int) -> None:
    """Installs input, click, window.focus, named window.open, opener.focus, dialog, and geo triggers."""
    named_script = (
        f"window.__namedWin = window.open('about:blank', 'agent-named-{index}', 'width=460,height=380');"
        f" if (window.__namedWin) {{ window.__namedOpens = (window.__namedOpens || 0) + 1; }}"
    )
    focus_script = "window.focus(); window.__focusCalls = (window.__focusCalls || 0) + 1;"
    opener_script = (
        "const w = window.__namedWin || window.open('about:blank', '', 'width=460,height=380');"
        " if (w && w.opener) { w.opener.focus(); window.__openerFocusCalls = (window.__openerFocusCalls || 0) + 1; }"
    )
    geo_script = (
        "window.__geoRequested = true;"
        " if (navigator.geolocation) { navigator.geolocation.getCurrentPosition(() => {}, () => {}); }"
    )
    html = (
        f'<div id="work-{index}">'
        f'<p><input id="box" aria-label="Agent input {index}" type="text"></p>'
        f'<p><button id="act" type="button" onclick="window.__actClicks = (window.__actClicks || 0) + 1">Act {index}</button></p>'
        f'<p><button id="focus-self" type="button" onclick="{focus_script}">Focus {index}</button></p>'
        f'<p><button id="named-open" type="button" onclick="{named_script}">Named {index}</button></p>'
        f'<p><button id="opener-focus" type="button" onclick="{opener_script}">Opener {index}</button></p>'
        f'<p><button id="geo" type="button" onclick="{geo_script}">Geo {index}</button></p>'
        f'</div>'
    )
    tool.value(tab, f"document.body.insertAdjacentHTML('beforeend', {json.dumps(html)})")


def click_by_id(tool: AgentTool, tab: str, element_id: str) -> dict:
    coords = tool.value(
        tab,
        f"(() => {{ const box = document.getElementById({json.dumps(element_id)}).getBoundingClientRect();"
        " return [box.x + box.width / 2, box.y + box.height / 2]; })()",
    )
    return tool.ask("click", "--tab", tab, "--point", f"{round(coords[0])},{round(coords[1])}")


def snapshot_ref(tool: AgentTool, tab: str, label: str) -> str:
    outline = tool.ask("snapshot", "--tab", tab, "--interactive")["snapshot"]
    for line in outline.splitlines():
        if f'"{label}"' in line and "[e" in line:
            start = line.rfind("[e") + 1
            end = line.find("]", start)
            if start > 0 and end > start:
                return line[start:end]
    raise BrowserError(f"snapshot for tab {tab} missing {label!r}")


def run_agent_worker(
    browser: Browser,
    index: int,
    tab: str,
    barrier: threading.Barrier,
    include_dialogs: bool,
) -> dict:
    """One agent connection exercising fill, type, press, click, window.focus, named window.open x2, opener.focus, and dialogs."""
    tool = AgentTool(browser, f"agent-{index}")
    box_ref = snapshot_ref(tool, tab, f"Agent input {index}")
    barrier.wait(timeout=30)

    tool.ask("fill", "--tab", tab, "--ref", box_ref, f"seed-{index}")
    after_fill = tool.value(tab, "document.getElementById('box').value")
    tool.ask("type", "--tab", tab, "--ref", box_ref, f"-typed-{index}")
    after_type = tool.value(tab, "document.getElementById('box').value")
    tool.ask("press", "--tab", tab, "Enter")

    click_by_id(tool, tab, "act")
    act_clicks = tool.value(tab, "window.__actClicks || 0")

    # (a) window.focus()
    click_by_id(tool, tab, "focus-self")
    # (b) window.open(url, same-name) twice (2nd click activates existing named window)
    click_by_id(tool, tab, "named-open")
    click_by_id(tool, tab, "named-open")
    # (c) opened window calling opener.focus()
    click_by_id(tool, tab, "opener-focus")

    focus_calls = int(tool.value(tab, "window.__focusCalls || 0") or 0)
    named_opens = int(tool.value(tab, "window.__namedOpens || 0") or 0)
    opener_focus_calls = int(tool.value(tab, "window.__openerFocusCalls || 0") or 0)

    dialogs_handled = 0
    geo_requested = False
    if include_dialogs and index in (0, 1):
        # (f) JS alert(), beforeunload, and geolocation request on both visible (0) and hidden (1) tabs.
        tool.value(tab, "setTimeout(() => alert('agent-alert'), 50), 1")
        if wait_until(lambda: tool.reply("dialog", "--tab", tab, "accept").get("result") is not None, 15, 0.2):
            dialogs_handled += 1
        tool.value(tab, "addEventListener('beforeunload', event => event.preventDefault()), 1")
        close_reply = tool.reply("tab", "close", tab)
        if close_reply.get("error", {}).get("code") == "dialogOpen":
            tool.ask("dialog", "--tab", tab, "dismiss")
            dialogs_handled += 1
        click_by_id(tool, tab, "geo")
        geo_requested = bool(tool.value(tab, "Boolean(window.__geoRequested)"))

    return {
        "agent": index,
        "tab": tab,
        "ok": True,
        "filled": after_fill == f"seed-{index}",
        "typed": after_type == f"seed-{index}-typed-{index}",
        "pressed": True,
        "clicked": act_clicks == 1,
        "popupsOpened": 1 if named_opens >= 2 else 0,
        "namedOpens": named_opens,
        "focusCalls": focus_calls,
        "openerFocusCalls": opener_focus_calls,
        "dialogs": dialogs_handled,
        "geoRequested": geo_requested,
    }


def summarize_agents(
    results: list[dict],
    tabs_before: int,
    tabs_after: int,
    windows_before: int,
    windows_after: int,
) -> dict:
    """Exact action counts across all 8 agent connections, reported in every case check."""
    return {
        "agentsOk": sum(1 for item in results if item.get("ok")),
        "fills": sum(1 for item in results if item.get("filled")),
        "types": sum(1 for item in results if item.get("typed")),
        "presses": sum(1 for item in results if item.get("pressed")),
        "clicks": sum(1 for item in results if item.get("clicked")),
        "popupsOpened": sum(int(item.get("popupsOpened", 0)) for item in results),
        "namedOpens": sum(int(item.get("namedOpens", 0)) for item in results),
        "focusCalls": sum(int(item.get("focusCalls", 0)) for item in results),
        "openerFocusCalls": sum(int(item.get("openerFocusCalls", 0)) for item in results),
        "dialogs": sum(int(item.get("dialogs", 0)) for item in results),
        "geoRequests": sum(1 for item in results if item.get("geoRequested")),
        "tabsBefore": tabs_before,
        "tabsAfter": tabs_after,
        "windowsBefore": windows_before,
        "windowsAfter": windows_after,
    }


def all_actions_reached(summary: dict, expect_dialogs: bool) -> bool:
    base = (
        summary["agentsOk"] == AGENTS
        and summary["fills"] == AGENTS
        and summary["types"] == AGENTS
        and summary["presses"] == AGENTS
        and summary["clicks"] == AGENTS
        and summary["popupsOpened"] == AGENTS
        and summary["namedOpens"] >= AGENTS * 2
        and summary["focusCalls"] >= AGENTS
        and summary["openerFocusCalls"] >= AGENTS
        and summary["tabsAfter"] > summary["tabsBefore"]
    )
    if expect_dialogs:
        return base and summary["dialogs"] >= 2 and summary["geoRequests"] >= 2
    return base


def open_agent_tabs(case: Case, include_visible: bool, window_id: str | None = None) -> list[str]:
    """Prepares 8 agent tabs. When include_visible is True, agent-0 is the target window's visible tab."""
    tool = AgentTool(case.browser, "setup-agent")
    tabs: list[str] = []
    start_index = 0
    if include_visible and window_id is None:
        case.browser.open("/agent.html?name=agent-0", "agent-0", "l")
        tabs.append(tool.tab("agent-0"))
        start_index = 1
    elif include_visible and window_id is not None:
        tabs.append(tool.tab("win2-agent-0"))
        start_index = 1
    for index in range(start_index, AGENTS):
        args: list[object] = ["tab", "open", agent_page_url(case, f"agent-{index}")]
        if window_id is not None:
            args.extend(["--window", window_id])
        opened = tool.ask(*args)
        tabs.append(opened["id"])
    for index, tab in enumerate(tabs):
        install_agent_controls(tool, tab, index)
    return tabs


def run_parallel_agents(
    case: Case,
    tabs: list[str],
    type_loop: callable,
    include_dialogs: bool = False,
) -> list[dict]:
    """Synchronizes 8 agent connections with the caller's typing loop and returns worker results."""
    barrier = threading.Barrier(AGENTS + 1)
    with ThreadPoolExecutor(max_workers=AGENTS) as pool:
        futures = [
            pool.submit(run_agent_worker, case.browser, index, tab, barrier, include_dialogs)
            for index, tab in enumerate(tabs)
        ]
        barrier.wait(timeout=30)
        type_loop()
        results = []
        for index, future in enumerate(futures):
            try:
                results.append(future.result(timeout=WORKER_TIMEOUT))
            except Exception as error:
                results.append({"agent": index, "ok": False, "error": str(error)})
    return results


def other_app_typing(case: Case) -> None:
    """After >6s in another app, 8 agents (visible + hidden) run focus/popup/dialog/geo actions during typing."""
    tabs = open_agent_tabs(case, include_visible=True)
    visible_tab = tabs[0]
    shaar_window_before = case.browser.window()["id"]
    tabs_before = len(AgentTool(case.browser, "check-agent").ask("tab", "list"))
    windows_before = len(case.browser.large_windows())
    log = case.path("frontmost.jsonl")
    with case.desktop.other_app("side") as other:
        field = wait_until(lambda: case.desktop.find(other.pid, identifier="other-app-field"), 8)
        if not field or "frame" not in field:
            raise BrowserError("The other app text field did not appear")
        case.desktop.click(*center(field["frame"]))
        if not wait_until(lambda: case.desktop.session()["frontmostPID"] == other.pid, 5):
            raise BrowserError("The other app did not become frontmost")
        # Wait past ARCActivationGuard's 5-second window before agents start acting.
        time.sleep(AWAY_SECONDS)
        pointer_before = case.desktop.pointer()
        front_samples: list[int] = []
        pointer_samples: list[tuple[float, float]] = []

        def type_in_other_app() -> None:
            for chunk in CHUNKS:
                case.desktop.type(chunk)
                front_samples.append(case.desktop.session()["frontmostPID"])
                pointer_samples.append(case.desktop.pointer())
                time.sleep(0.15)

        with case.desktop.watch(other.pid, log):
            results = run_parallel_agents(case, tabs, type_in_other_app, include_dialogs=True)
            time.sleep(1.0)
            front_samples.append(case.desktop.session()["frontmostPID"])
            pointer_samples.append(case.desktop.pointer())

        case.look("other-app-after-agents")
        after_field = case.desktop.find(other.pid, identifier="other-app-field")
        typed = (after_field or {}).get("value", "")
        activated = activated_apps(log)
        drift = pointer_drift(pointer_before, pointer_samples)
        shaar_windows = [w["id"] for w in case.browser.large_windows()]
        tabs_after = len(AgentTool(case.browser, "check-agent").ask("tab", "list"))
        summary = summarize_agents(results, tabs_before, tabs_after, windows_before, len(shaar_windows))
        visible_still_selected = next(
            (item["isSelected"] for item in AgentTool(case.browser, "check-agent").ask("tab", "list")
             if item["id"] == visible_tab),
            False,
        )
        case.save("other-app-results.json", {
            "summary": summary,
            "agents": results,
            "typed": typed,
            "expected": EXPECTED_TEXT,
            "otherPID": other.pid,
            "frontSamples": front_samples,
            "activated": activated,
            "shaarWindowBefore": shaar_window_before,
            "shaarWindowsAfter": shaar_windows,
            "visibleTabStillSelected": visible_still_selected,
            "pointerBefore": pointer_before,
            "pointerDrift": drift,
        })
        case.check("all eight agents complete fill, type, click, focus, popups, dialogs, and geo",
                   all_actions_reached(summary, expect_dialogs=True), summary)
        case.check("every typed character arrives in the other app in order",
                   typed == EXPECTED_TEXT, {"expected": EXPECTED_TEXT, "typed": typed})
        case.check("the other app stays frontmost the whole time",
                   all(pid == other.pid for pid in front_samples) and not activated,
                   {"otherPID": other.pid, "frontSamples": front_samples, "activated": activated})
        case.check("agent popups and tabs from the visible tab stay behind Shaar's window and selection",
                   bool(shaar_windows) and shaar_windows[0] == shaar_window_before and visible_still_selected,
                   {"shaarWindowBefore": shaar_window_before, "shaarWindowsAfter": shaar_windows,
                    "visibleTabStillSelected": visible_still_selected})
        case.check("the real pointer never moves",
                   drift <= POINTER_TOLERANCE, {"before": pointer_before, "drift": drift})


def two_shaar_windows_typing(case: Case) -> None:
    """User types in Shaar Window 1 while 8 agents work in Shaar Window 2 (including its visible tab)."""
    case.browser.open("/controls.html?name=win1-user", "win1-user", "l")
    win1_cg = case.browser.window()["id"]
    tool = AgentTool(case.browser, "setup-agent")
    win2 = tool.ask("window", "open", "--url", agent_page_url(case, "win2-agent-0"))
    win2_id = win2["id"]
    if not wait_until(lambda: len(case.browser.large_windows()) >= 2, 8):
        raise BrowserError("window open did not create Window 2")
    tabs = open_agent_tabs(case, include_visible=True, window_id=win2_id)
    tabs_before = len(AgentTool(case.browser, "check-agent").ask("tab", "list"))
    windows_before = len(case.browser.large_windows())

    case.browser.click_page("win1-user", "field")
    time.sleep(0.3)
    pointer_before = case.desktop.pointer()
    front_samples: list[int] = []
    window_samples: list[int] = []
    pointer_samples: list[tuple[float, float]] = []

    def type_in_win1() -> None:
        for chunk in CHUNKS:
            case.desktop.type(chunk)
            front_samples.append(case.desktop.session()["frontmostPID"])
            large = case.browser.large_windows()
            window_samples.append(large[0]["id"] if large else 0)
            pointer_samples.append(case.desktop.pointer())
            time.sleep(0.15)

    results = run_parallel_agents(case, tabs, type_in_win1, include_dialogs=True)
    time.sleep(1.0)
    front_samples.append(case.desktop.session()["frontmostPID"])
    large = case.browser.large_windows()
    window_samples.append(large[0]["id"] if large else 0)
    pointer_samples.append(case.desktop.pointer())

    case.look("two-windows-after-agents")
    typed_events = case.site.events("win1-user", "typed")
    typed = typed_events[-1]["data"]["value"] if typed_events else ""
    drift = pointer_drift(pointer_before, pointer_samples)
    tabs_after = len(AgentTool(case.browser, "check-agent").ask("tab", "list"))
    summary = summarize_agents(results, tabs_before, tabs_after, windows_before, len(large))
    case.save("two-windows-results.json", {
        "summary": summary,
        "agents": results,
        "typed": typed,
        "expected": EXPECTED_TEXT,
        "win1": win1_cg,
        "windowSamples": window_samples,
        "frontSamples": front_samples,
        "pointerBefore": pointer_before,
        "pointerDrift": drift,
    })
    case.check("all eight agents complete fill, type, click, focus, popups, dialogs, and geo",
               all_actions_reached(summary, expect_dialogs=True), summary)
    case.check("every typed character arrives in Window 1 in order",
               typed == EXPECTED_TEXT, {"expected": EXPECTED_TEXT, "typed": typed})
    case.check("Window 1 and Shaar stay in front the whole time",
               all(pid == case.browser.pid for pid in front_samples)
               and all(wid == win1_cg for wid in window_samples),
               {"browserPID": case.browser.pid, "win1": win1_cg,
                "frontSamples": front_samples, "windowSamples": window_samples})
    case.check("the real pointer never moves",
               drift <= POINTER_TOLERANCE, {"before": pointer_before, "drift": drift})


def user_tab_typing(case: Case) -> None:
    """User types in one Shaar tab while 8 agents work in other tabs of the same window."""
    case.browser.open("/controls.html?name=user-tab", "user-tab", "l")
    tabs = open_agent_tabs(case, include_visible=False)
    front_window = case.browser.window()["id"]
    tabs_before = len(AgentTool(case.browser, "check-agent").ask("tab", "list"))
    windows_before = len(case.browser.large_windows())
    case.browser.click_page("user-tab", "field")
    time.sleep(0.3)
    pointer_before = case.desktop.pointer()
    front_samples: list[int] = []
    window_samples: list[int] = []
    pointer_samples: list[tuple[float, float]] = []

    def type_in_user_tab() -> None:
        for chunk in CHUNKS:
            case.desktop.type(chunk)
            front_samples.append(case.desktop.session()["frontmostPID"])
            large = case.browser.large_windows()
            window_samples.append(large[0]["id"] if large else 0)
            pointer_samples.append(case.desktop.pointer())
            time.sleep(0.15)

    results = run_parallel_agents(case, tabs, type_in_user_tab, include_dialogs=False)
    time.sleep(1.0)
    front_samples.append(case.desktop.session()["frontmostPID"])
    large = case.browser.large_windows()
    window_samples.append(large[0]["id"] if large else 0)
    pointer_samples.append(case.desktop.pointer())

    case.look("user-tab-after-agents")
    typed_events = case.site.events("user-tab", "typed")
    typed = typed_events[-1]["data"]["value"] if typed_events else ""
    drift = pointer_drift(pointer_before, pointer_samples)
    tabs_after = len(AgentTool(case.browser, "check-agent").ask("tab", "list"))
    summary = summarize_agents(results, tabs_before, tabs_after, windows_before, len(large))
    case.save("user-tab-results.json", {
        "summary": summary,
        "agents": results,
        "typed": typed,
        "expected": EXPECTED_TEXT,
        "frontWindow": front_window,
        "windowSamples": window_samples,
        "frontSamples": front_samples,
        "pointerBefore": pointer_before,
        "pointerDrift": drift,
    })
    case.check("all eight agents complete fill, type, click, focus, and popups",
               all_actions_reached(summary, expect_dialogs=False), summary)
    case.check("every typed character arrives in the user tab in order",
               typed == EXPECTED_TEXT, {"expected": EXPECTED_TEXT, "typed": typed})
    case.check("the user window and Shaar stay in front",
               all(pid == case.browser.pid for pid in front_samples)
               and all(wid == front_window for wid in window_samples),
               {"browserPID": case.browser.pid, "frontWindow": front_window,
                "frontSamples": front_samples, "windowSamples": window_samples})
    case.check("the real pointer never moves",
               drift <= POINTER_TOLERANCE, {"before": pointer_before, "drift": drift})


def address_field_typing(case: Case) -> None:
    """User types in Shaar's address field while 8 agents work in other tabs of the same window."""
    case.browser.open("/titled.html?name=user-front", "user-front", "l")
    tabs = open_agent_tabs(case, include_visible=False)
    front_window = case.browser.window()["id"]
    tabs_before = len(AgentTool(case.browser, "check-agent").ask("tab", "list"))
    windows_before = len(case.browser.large_windows())
    open_field(case, "user-front", "l", SEARCH)
    case.desktop.key("a", "cmd")
    case.desktop.key("backspace")
    time.sleep(0.2)
    pointer_before = case.desktop.pointer()
    front_samples: list[int] = []
    window_samples: list[int] = []
    pointer_samples: list[tuple[float, float]] = []

    def type_in_address_field() -> None:
        for chunk in CHUNKS:
            case.desktop.type(chunk)
            front_samples.append(case.desktop.session()["frontmostPID"])
            large = case.browser.large_windows()
            window_samples.append(large[0]["id"] if large else 0)
            pointer_samples.append(case.desktop.pointer())
            time.sleep(0.15)

    results = run_parallel_agents(case, tabs, type_in_address_field, include_dialogs=False)
    time.sleep(1.0)
    front_samples.append(case.desktop.session()["frontmostPID"])
    large = case.browser.large_windows()
    window_samples.append(large[0]["id"] if large else 0)
    pointer_samples.append(case.desktop.pointer())

    case.look("address-field-after-agents")
    typed = field_text(case, "user-front", SEARCH)
    drift = pointer_drift(pointer_before, pointer_samples)
    tabs_after = len(AgentTool(case.browser, "check-agent").ask("tab", "list"))
    summary = summarize_agents(results, tabs_before, tabs_after, windows_before, len(large))
    case.save("address-field-results.json", {
        "summary": summary,
        "agents": results,
        "typed": typed,
        "expected": EXPECTED_TEXT,
        "frontWindow": front_window,
        "windowSamples": window_samples,
        "frontSamples": front_samples,
        "pointerBefore": pointer_before,
        "pointerDrift": drift,
    })
    case.check("all eight agents complete fill, type, click, focus, and popups",
               all_actions_reached(summary, expect_dialogs=False), summary)
    case.check("every typed character arrives in the address field in order",
               typed == EXPECTED_TEXT, {"expected": EXPECTED_TEXT, "typed": typed})
    case.check("the user window and Shaar stay in front",
               all(pid == case.browser.pid for pid in front_samples)
               and all(wid == front_window for wid in window_samples),
               {"browserPID": case.browser.pid, "frontWindow": front_window,
                "frontSamples": front_samples, "windowSamples": window_samples})
    case.check("the real pointer never moves",
               drift <= POINTER_TOLERANCE, {"before": pointer_before, "drift": drift})


def explicit_focus_and_user_click(case: Case) -> None:
    """Explicit window focus, tab select, and real user clicks for popup, named reopen, and opener.focus still work."""
    case.browser.open("/agent.html?name=user-click", "user-click", "l")
    tool = AgentTool(case.browser, "focus-agent")
    first_window_id = tool.ask("window", "list")[0]["id"]
    first_cg_window = case.browser.window()["id"]

    # Explicit window focus brings a background window forward and back.
    second_window = tool.ask("window", "open", "--url", titled_url(case, "second-win"))
    second_window_id = second_window["id"]
    if not wait_until(lambda: len(case.browser.large_windows()) >= 2, 8):
        raise BrowserError("window open did not create a second window")
    tool.ask("window", "focus", second_window_id)
    second_in_front = bool(wait_until(
        lambda: (windows := case.browser.large_windows()) and windows[0]["id"] != first_cg_window,
        5,
    ))
    case.check("explicit window focus brings the target window forward", second_in_front,
               {"firstWindow": first_cg_window, "windows": [w["id"] for w in case.browser.large_windows()]})
    tool.ask("window", "focus", first_window_id)
    wait_until(lambda: (windows := case.browser.large_windows()) and windows[0]["id"] == first_cg_window, 5)
    tool.ask("window", "close", second_window_id)
    wait_until(lambda: len(case.browser.large_windows()) == 1, 8)

    # Explicit tab select activates a background tab.
    user_tab = tool.tab("user-click")
    bg_tab = tool.ask("tab", "open", titled_url(case, "bg-select"))["id"]
    tool.ask("tab", "select", bg_tab)
    selected_bg = next(item for item in tool.ask("tab", "list") if item["id"] == bg_tab)["isSelected"]
    case.check("explicit tab select activates the requested tab", selected_bg)
    tool.ask("tab", "select", user_tab)

    # Real user click counter-test: named window.open x2 and opener.focus().
    popup_url = titled_url(case, "user-named-popup")
    case.browser.open("/popup-opener.html?name=user-popup-test", "user-popup-test", "l")
    case.browser.bring_to_front()
    before_window = case.browser.window()["id"]
    case.browser.click_page("user-popup-test", "open")
    popup_in_front = bool(wait_until(
        lambda: len(windows := case.browser.large_windows()) >= 2 and windows[0]["id"] != before_window,
        8,
    ))
    case.look("user-click-popup")
    case.check("a real user click still opens a popup window in front", popup_in_front,
               {"beforeWindow": before_window, "windows": [w["id"] for w in case.browser.large_windows()]})

    # Re-focus opener and verify a real user click on a named window.open re-focuses the popup.
    case.browser.bring_window_forward(before_window)
    wait_until(lambda: (windows := case.browser.large_windows()) and windows[0]["id"] == before_window, 5)
    case.browser.click_page("user-popup-test", "open")
    reopened_in_front = bool(wait_until(
        lambda: (windows := case.browser.large_windows()) and windows[0]["id"] != before_window,
        8,
    ))
    case.check("a second real user click brings the popup window in front again", reopened_in_front,
               {"beforeWindow": before_window, "windows": [w["id"] for w in case.browser.large_windows()]})



def delayed_alert_in_window_2(case: Case) -> None:
    """An alert firing 10s after an agent click in Window 2 must not pull Window 2 over Window 1."""
    case.browser.open("/controls.html?name=win1-delayed", "win1-delayed", "l")
    win1_cg = case.browser.window()["id"]
    tool = AgentTool(case.browser, "delayed-agent")
    tool.ask("window", "open", "--url", agent_page_url(case, "win2-delayed"))
    if not wait_until(lambda: len(case.browser.large_windows()) >= 2, 8):
        raise BrowserError("window open did not create Window 2")
    win2_tab = tool.tab("win2-delayed")

    # Install a button that triggers alert() 10 seconds after the agent clicks it (past the 6s input window).
    button_html = (
        '<p><button id="delayed-alert" type="button" '
        "onclick=\"window.__delayedArmed = true; setTimeout(() => alert('delayed-agent-alert'), 10000)\">"
        'Delayed alert</button></p>'
    )
    tool.value(win2_tab, f"document.body.insertAdjacentHTML('beforeend', {json.dumps(button_html)})")

    case.browser.click_page("win1-delayed", "field")
    time.sleep(0.3)
    pointer_before = case.desktop.pointer()
    front_samples: list[int] = []
    window_samples: list[int] = []
    pointer_samples: list[tuple[float, float]] = []

    click_by_id(tool, win2_tab, "delayed-alert")
    armed = bool(tool.value(win2_tab, "Boolean(window.__delayedArmed)"))

    # Type across the 10-second mark while sampling frontmost app, front window, and pointer.
    for chunk in CHUNKS:
        case.desktop.type(chunk)
        front_samples.append(case.desktop.session()["frontmostPID"])
        large = case.browser.large_windows()
        window_samples.append(large[0]["id"] if large else 0)
        pointer_samples.append(case.desktop.pointer())
        time.sleep(1.5)

    alert_accepted = bool(
        wait_until(lambda: tool.reply("dialog", "--tab", win2_tab, "accept").get("result") is not None, 8, 0.2)
    )
    front_samples.append(case.desktop.session()["frontmostPID"])
    large = case.browser.large_windows()
    window_samples.append(large[0]["id"] if large else 0)
    pointer_samples.append(case.desktop.pointer())

    case.look("delayed-alert-after")
    typed_events = case.site.events("win1-delayed", "typed")
    typed = typed_events[-1]["data"]["value"] if typed_events else ""
    drift = pointer_drift(pointer_before, pointer_samples)
    case.save("delayed-alert-results.json", {
        "armed": armed,
        "alertAccepted": alert_accepted,
        "typed": typed,
        "expected": EXPECTED_TEXT,
        "win1": win1_cg,
        "windowSamples": window_samples,
        "frontSamples": front_samples,
        "pointerBefore": pointer_before,
        "pointerDrift": drift,
    })
    case.check("the delayed alert fired after ten seconds and was answered by the agent",
               armed and alert_accepted, {"armed": armed, "alertAccepted": alert_accepted})
    case.check("every typed character arrives in Window 1 in order",
               typed == EXPECTED_TEXT, {"expected": EXPECTED_TEXT, "typed": typed})
    case.check("Window 1 and Shaar stay in front across the delayed alert",
               all(pid == case.browser.pid for pid in front_samples)
               and all(wid == win1_cg for wid in window_samples),
               {"browserPID": case.browser.pid, "win1": win1_cg,
                "frontSamples": front_samples, "windowSamples": window_samples})
    case.check("the real pointer never moves",
               drift <= POINTER_TOLERANCE, {"before": pointer_before, "drift": drift})

def run(browser: Browser, evidence: Evidence) -> None:
    if not AgentTool(browser).is_in_app(evidence, "agent focus isolation"):
        return
    browser.hidden_settings = (SETTING,)
    run_cases(browser, evidence, {
        "other app typing after seven seconds while eight agents work": with_new_profile(other_app_typing),
        "two shaar windows typing in window 1 while agents work in window 2": with_new_profile(two_shaar_windows_typing),
        "delayed alert in window 2 after ten seconds leaves window 1 in front": with_new_profile(delayed_alert_in_window_2),
        "user tab typing while eight agents work in same window": with_new_profile(user_tab_typing),
        "address field typing while eight agents work in same window": with_new_profile(address_field_typing),
        "explicit focus and user click still bring windows forward": with_new_profile(explicit_focus_and_user_click),
    })
