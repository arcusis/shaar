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


def install_agent_controls(tool: AgentTool, tab: str, case: Case, index: int) -> None:
    """Adds an input, button, target=_blank link, and window.open trigger to an agent tab."""
    linked = titled_url(case, f"linked-{index}")
    popup = titled_url(case, f"popup-{index}")
    open_script = f"window.__popupOpened = Boolean(window.open('{popup}', '', 'width=500,height=400'))"
    html = (
        f'<div id="work-{index}">'
        f'<p><input id="box" aria-label="Agent input {index}" type="text"></p>'
        f'<p><button id="act" type="button" onclick="window.__actClicks = (window.__actClicks || 0) + 1">Act {index}</button></p>'
        f'<p><a id="blank" target="_blank" href="{linked}">Blank {index}</a></p>'
        f'<p><button id="popup" type="button" onclick="{open_script}">Popup {index}</button></p>'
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
    case: Case,
    index: int,
    tab: str,
    barrier: threading.Barrier,
) -> dict:
    """One separate agent connection performing click, fill, type, press, popup, blank, and goto."""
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

    popup_reply = click_by_id(tool, tab, "popup")
    popup_opened = bool(tool.value(tab, "Boolean(window.__popupOpened)")) or bool(popup_reply.get("openedTabs"))

    blank_reply = click_by_id(tool, tab, "blank")
    blank_opened = bool(blank_reply.get("openedTabs"))

    tool.ask("goto", "--tab", tab, titled_url(case, f"done-{index}"))
    return {
        "agent": index,
        "tab": tab,
        "ok": True,
        "filled": after_fill == f"seed-{index}",
        "typed": after_type == f"seed-{index}-typed-{index}",
        "pressed": True,
        "clicked": act_clicks == 1,
        "popupOpened": popup_opened,
        "blankOpened": blank_opened,
        "gotoDone": True,
    }


def summarize_agents(results: list[dict], windows_before: int, windows_after: int) -> dict:
    """Action counts across all 8 agent connections, included in every case check."""
    return {
        "agentsOk": sum(1 for item in results if item.get("ok")),
        "fills": sum(1 for item in results if item.get("filled")),
        "types": sum(1 for item in results if item.get("typed")),
        "presses": sum(1 for item in results if item.get("pressed")),
        "clicks": sum(1 for item in results if item.get("clicked")),
        "popupsOpened": sum(1 for item in results if item.get("popupOpened")),
        "blanksOpened": sum(1 for item in results if item.get("blankOpened")),
        "gotos": sum(1 for item in results if item.get("gotoDone")),
        "windowsBefore": windows_before,
        "windowsAfter": windows_after,
    }


def all_actions_reached(summary: dict) -> bool:
    return (
        summary["agentsOk"] == AGENTS
        and summary["fills"] == AGENTS
        and summary["types"] == AGENTS
        and summary["presses"] == AGENTS
        and summary["clicks"] == AGENTS
        and summary["popupsOpened"] == AGENTS
        and summary["blanksOpened"] == AGENTS
        and summary["gotos"] == AGENTS
        and summary["windowsAfter"] > summary["windowsBefore"]
    )


def open_agent_tabs(case: Case, include_visible: bool) -> list[str]:
    """Prepares 8 agent tabs. When include_visible is True, agent-0 is the window's visible tab."""
    tool = AgentTool(case.browser, "setup-agent")
    tabs: list[str] = []
    start_index = 0
    if include_visible:
        case.browser.open("/agent.html?name=agent-0", "agent-0", "l")
        tabs.append(tool.tab("agent-0"))
        start_index = 1
    for index in range(start_index, AGENTS):
        opened = tool.ask("tab", "open", agent_page_url(case, f"agent-{index}"))
        tabs.append(opened["id"])
    for index, tab in enumerate(tabs):
        install_agent_controls(tool, tab, case, index)
    return tabs


def run_parallel_agents(
    case: Case,
    tabs: list[str],
    type_loop: callable,
) -> list[dict]:
    """Synchronizes 8 agent connections with the caller's typing loop and returns worker results."""
    barrier = threading.Barrier(AGENTS + 1)
    with ThreadPoolExecutor(max_workers=AGENTS) as pool:
        futures = [
            pool.submit(run_agent_worker, case.browser, case, index, tab, barrier)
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
    """Another app sits in front receiving continuous typing while 8 agents work, including the visible tab."""
    tabs = open_agent_tabs(case, include_visible=True)
    visible_tab = tabs[0]
    shaar_window_before = case.browser.window()["id"]
    windows_before = len(case.browser.large_windows())
    log = case.path("frontmost.jsonl")
    with case.desktop.other_app("side") as other:
        field = wait_until(lambda: case.desktop.find(other.pid, identifier="other-app-field"), 8)
        if not field or "frame" not in field:
            raise BrowserError("The other app text field did not appear")
        case.desktop.click(*center(field["frame"]))
        if not wait_until(lambda: case.desktop.session()["frontmostPID"] == other.pid, 5):
            raise BrowserError("The other app did not become frontmost")
        time.sleep(0.3)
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
            results = run_parallel_agents(case, tabs, type_in_other_app)
            time.sleep(1.0)
            front_samples.append(case.desktop.session()["frontmostPID"])
            pointer_samples.append(case.desktop.pointer())

        case.look("other-app-after-agents")
        after_field = case.desktop.find(other.pid, identifier="other-app-field")
        typed = (after_field or {}).get("value", "")
        activated = activated_apps(log)
        drift = pointer_drift(pointer_before, pointer_samples)
        shaar_windows = [w["id"] for w in case.browser.large_windows()]
        summary = summarize_agents(results, windows_before, len(shaar_windows))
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
        case.check("all eight agents complete fill, type, click, popup, blank, and goto",
                   all_actions_reached(summary), summary)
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


def user_tab_typing(case: Case) -> None:
    """User types in one Shaar tab while 8 agents work in other tabs of the same window."""
    case.browser.open("/controls.html?name=user-tab", "user-tab", "l")
    tabs = open_agent_tabs(case, include_visible=False)
    front_window = case.browser.window()["id"]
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

    results = run_parallel_agents(case, tabs, type_in_user_tab)
    time.sleep(1.0)
    front_samples.append(case.desktop.session()["frontmostPID"])
    large = case.browser.large_windows()
    window_samples.append(large[0]["id"] if large else 0)
    pointer_samples.append(case.desktop.pointer())

    case.look("user-tab-after-agents")
    typed_events = case.site.events("user-tab", "typed")
    typed = typed_events[-1]["data"]["value"] if typed_events else ""
    drift = pointer_drift(pointer_before, pointer_samples)
    summary = summarize_agents(results, windows_before, len(large))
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
    case.check("all eight agents complete fill, type, click, popup, blank, and goto",
               all_actions_reached(summary), summary)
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

    results = run_parallel_agents(case, tabs, type_in_address_field)
    time.sleep(1.0)
    front_samples.append(case.desktop.session()["frontmostPID"])
    large = case.browser.large_windows()
    window_samples.append(large[0]["id"] if large else 0)
    pointer_samples.append(case.desktop.pointer())

    case.look("address-field-after-agents")
    typed = field_text(case, "user-front", SEARCH)
    drift = pointer_drift(pointer_before, pointer_samples)
    summary = summarize_agents(results, windows_before, len(large))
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
    case.check("all eight agents complete fill, type, click, popup, blank, and goto",
               all_actions_reached(summary), summary)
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
    """Explicit window focus, tab select, and a real user click on window.open still bring windows forward."""
    case.browser.open("/popup-opener.html?name=user-click", "user-click", "l")
    tool = AgentTool(case.browser, "focus-agent")
    first_window_id = tool.ask("window", "list")[0]["id"]
    first_cg_window = case.browser.window()["id"]

    # Open a second window behind, then explicitly focus it with window focus.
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

    # Explicitly focus the first window back and close the second window.
    tool.ask("window", "focus", first_window_id)
    first_back = bool(wait_until(
        lambda: (windows := case.browser.large_windows()) and windows[0]["id"] == first_cg_window,
        5,
    ))
    case.check("explicit window focus returns to the first window", first_back,
               {"firstWindow": first_cg_window, "windows": [w["id"] for w in case.browser.large_windows()]})
    tool.ask("window", "close", second_window_id)
    wait_until(lambda: len(case.browser.large_windows()) == 1, 8)

    # Verify tab select explicitly selects a background tab, then switch back to user-click.
    user_tab = tool.tab("user-click")
    bg_tab = tool.ask("tab", "open", titled_url(case, "bg-select"))["id"]
    tool.ask("tab", "select", bg_tab)
    selected_bg = next(item for item in tool.ask("tab", "list") if item["id"] == bg_tab)["isSelected"]
    case.check("explicit tab select activates the requested tab", selected_bg)
    tool.ask("tab", "select", user_tab)

    # Verify a real user click on window.open still opens the popup window in front.
    case.browser.bring_to_front()
    before_window = case.browser.window()["id"]
    case.browser.click_page("user-click", "open")
    popup_in_front = bool(wait_until(
        lambda: len(windows := case.browser.large_windows()) >= 2 and windows[0]["id"] != before_window,
        8,
    ))
    case.look("user-click-popup")
    case.check("a real user click still opens a popup window in front", popup_in_front,
               {"beforeWindow": before_window, "windows": [w["id"] for w in case.browser.large_windows()]})


def run(browser: Browser, evidence: Evidence) -> None:
    if not AgentTool(browser).is_in_app(evidence, "agent focus isolation"):
        return
    browser.hidden_settings = (SETTING,)
    run_cases(browser, evidence, {
        "other app typing while eight agents work": with_new_profile(other_app_typing),
        "user tab typing while eight agents work in same window": with_new_profile(user_tab_typing),
        "address field typing while eight agents work in same window": with_new_profile(address_field_typing),
        "explicit focus and user click still bring windows forward": with_new_profile(explicit_focus_and_user_click),
    })
