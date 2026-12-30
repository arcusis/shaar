# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""macOS Secure Event Input, AutoFillPanelService, and keyboard/IME focus isolation across transitions."""

from __future__ import annotations

import re
import time

from agent_tool import SETTING, AgentTool
from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from steps import Case, another_app_active, run_cases, with_new_profile


FILE = "password-field.html"
FIELD_LABEL = "Passphrase"
SETTLE_SECONDS = 2.0


def password_url(case: Case, name: str) -> str:
    return f"{case.site.origin}/{FILE}?name={name}"


def password_ref(tool: AgentTool, tab: str) -> str:
    outline = tool.ask("snapshot", "--tab", tab)["snapshot"]
    line = next((row for row in outline.splitlines() if f'"{FIELD_LABEL}"' in row and "[e" in row), "")
    found = re.search(r"\[(e\d+)\]", line)
    if not found:
        raise BrowserError(f"The snapshot has no {FIELD_LABEL!r}: {outline[:2000]}")
    return found[1]


def autofill_windows(state: dict) -> list[dict]:
    return list((state.get("autoFillPanel") or {}).get("windows") or [])


def autofill_pids(state: dict) -> set[int]:
    return set((state.get("autoFillPanel") or {}).get("pids") or [])


def is_leaked(state: dict, shaar_pid: int) -> bool:
    holder = state.get("pid")
    return bool(state.get("enabled")) or holder == shaar_pid or (holder in autofill_pids(state) and holder is not None)


def is_protected(state: dict, shaar_pid: int) -> bool:
    holder = state.get("pid")
    return bool(state.get("enabled")) and (holder == shaar_pid or holder in autofill_pids(state))


def snapshot_detail(state: dict, shaar_pid: int) -> dict:
    panel = state.get("autoFillPanel") or {}
    return {
        "shaar_pid": shaar_pid,
        "enabled": state.get("enabled"),
        "pid": state.get("pid"),
        "frontmost": state.get("frontmost"),
        "frontmostPID": state.get("frontmostPID"),
        "autoFillPanel": {
            "running": panel.get("running", False),
            "pids": panel.get("pids", []),
            "windows": panel.get("windows", []),
        },
    }


def check_no_leak(case: Case, label: str, shaar_pid: int, *, disallow_autofill_windows: bool = False) -> dict:
    state = case.desktop.secure_input()
    ok = not is_leaked(state, shaar_pid)
    if disallow_autofill_windows:
        ok = ok and not autofill_windows(state)
    case.check(label, ok, snapshot_detail(state, shaar_pid))
    return state


def check_protected(case: Case, label: str, shaar_pid: int) -> dict:
    state = wait_until(lambda: (s if is_protected(s := case.desktop.secure_input(), shaar_pid) else None),
                       SETTLE_SECONDS, 0.1) or case.desktop.secure_input()
    case.check(label, is_protected(state, shaar_pid), snapshot_detail(state, shaar_pid))
    return state


def check_released(case: Case, label: str, shaar_pid: int) -> dict:
    state = wait_until(lambda: (s if not is_leaked(s := case.desktop.secure_input(), shaar_pid) else None),
                       SETTLE_SECONDS, 0.1) or case.desktop.secure_input()
    case.check(label, not is_leaked(state, shaar_pid), snapshot_detail(state, shaar_pid))
    return state


def focus_password_as_person(case: Case, name: str, shaar_pid: int, shortcut: str = "l") -> dict:
    case.browser.open(f"/{FILE}?name={name}", name, shortcut)
    case.browser.bring_to_front()
    case.browser.click_page(name, "pw")
    focused = wait_until(lambda: (case.site.state(name) or {}).get("focus") == "pw", 5, 0.1)
    case.check(f"control: real click focused password field ({name})", focused, case.site.state(name))
    return check_protected(case, f"secure input enabled while person focuses password field ({name})", shaar_pid)


def person_password_field_transitions(case: Case) -> None:
    """Case 1: real person focuses password field, switches apps and types without re-clicking, then transitions."""
    shaar_pid = case.browser.pid
    tool = AgentTool(case.browser)
    observed_autofill = False

    # 1. Focus password field, switch to another app and back, and keep typing without clicking.
    initial = focus_password_as_person(case, "person-app", shaar_pid, shortcut="l")
    observed_autofill = observed_autofill or bool((initial.get("autoFillPanel") or {}).get("running"))
    with another_app_active(case, "corner"):
        s = check_released(case, "secure input clears when switching to another app", shaar_pid)
        observed_autofill = observed_autofill or bool((s.get("autoFillPanel") or {}).get("running"))
    case.browser.bring_to_front()
    check_protected(case, "secure input re-enables when switching back to Shaar", shaar_pid)
    case.desktop.type("abc")
    person_tab = tool.tab("person-app")
    typed_pw = wait_until(lambda: (v if (v := tool.value(person_tab, "document.getElementById(\x27pw\x27).value")) == "abc" else None), 3, 0.1)
    case.check("password field kept cursor after switching back from another app", typed_pw == "abc", typed_pw)

    # 2. Switch to another tab.
    case.browser.open("/agent.html?name=other-tab", "other-tab", "t")
    check_released(case, "secure input clears when switching to another tab", shaar_pid)

    # 3. Navigate away from password field, then switch to another app and back.
    focus_password_as_person(case, "person-nav", shaar_pid, shortcut="l")
    case.browser.open("/agent.html?name=away", "away", "l")
    check_released(case, "secure input clears when navigating away from password page", shaar_pid)
    with another_app_active(case, "corner"):
        check_released(case, "secure input stays clear in another app after navigating away", shaar_pid)
    case.browser.bring_to_front()
    check_released(case, "secure input stays clear after returning to Shaar on non-password page", shaar_pid)

    # 4. Close the password tab.
    focus_password_as_person(case, "person-close-tab", shaar_pid, shortcut="t")
    case.browser.close_tab()
    check_released(case, "secure input clears when closing the password tab", shaar_pid)

    # 5. Close a second window that had a focused password field.
    before_ids = {item["id"] for item in case.browser.large_windows()}
    case.browser.open_window("cmd")
    second_window = wait_until(
        lambda: next((item for item in case.browser.large_windows() if item["id"] not in before_ids), None),
        10, 0.2,
    )
    if not second_window:
        raise BrowserError("Second window did not open")
    previous_window_id = case.browser.window_id
    case.browser.window_id = second_window["id"]
    try:
        focus_password_as_person(case, "person-close-win", shaar_pid, shortcut="l")
        case.browser.close_window(second_window["id"])
        check_released(case, "secure input clears when closing window with focused password field", shaar_pid)
    finally:
        case.browser.window_id = previous_window_id

    # 6. Quit Shaar while password field is focused and secure input is active.
    focus_password_as_person(case, "person-quit", shaar_pid, shortcut="l")
    quit_ok = case.browser.quit()
    case.check("Shaar quit while password field was focused", quit_ok)
    after_quit = check_released(case, "secure input clears immediately after quitting Shaar", shaar_pid)
    observed_autofill = observed_autofill or bool((after_quit.get("autoFillPanel") or {}).get("running"))

    case.save("autofill-panel-observation.json", {
        "observed_autofill_panel_service": observed_autofill,
        "note": (
            "AutoFillPanelService was observed on this runner."
            if observed_autofill
            else "AutoFillPanelService did not spawn on this runner (expected on CI Macs without Touch ID / Keychain credentials)."
        ),
    })


def touch_password_field(case: Case, tool: AgentTool, tab: str, label: str, value: str, shaar_pid: int) -> None:
    ref = password_ref(tool, tab)
    tool.ask("click", "--tab", tab, "--ref", ref)
    check_no_leak(case, f"no secure input or AutoFillPanel leak after agent click ({label})", shaar_pid,
                  disallow_autofill_windows=True)
    tool.ask("fill", "--tab", tab, "--ref", ref, value)
    check_no_leak(case, f"no secure input or AutoFillPanel leak after agent fill ({label})", shaar_pid,
                  disallow_autofill_windows=True)
    filled = tool.value(tab, "document.getElementById(\x27pw\x27).value")
    case.check(f"agent filled invented password field ({label})", filled == value, filled)


def agent_background_password_field(case: Case) -> None:
    """Case 2: agent clicks and fills password fields in hidden and visible tabs while another app is active."""
    shaar_pid = case.browser.pid
    case.browser.open(f"/{FILE}?name=visible", "visible", "l")
    tool = AgentTool(case.browser)
    visible_tab = tool.tab("visible")

    hidden_tab = tool.ask("tab", "open", password_url(case, "hidden"))["id"]
    tool.ask("wait", "--tab", hidden_tab, "--load")

    with another_app_active(case, "corner"):
        check_no_leak(case, "control: no secure input before agent touches password fields", shaar_pid,
                      disallow_autofill_windows=True)
        touch_password_field(case, tool, hidden_tab, "hidden tab", "invented-hidden-1", shaar_pid)
        touch_password_field(case, tool, visible_tab, "visible tab", "invented-visible-2", shaar_pid)

        tool.ask("goto", "--tab", visible_tab, f"{case.site.origin}/agent.html?name=away")
        tool.ask("wait", "--tab", visible_tab, "--load")
        check_no_leak(case, "no secure input leak after agent navigates away", shaar_pid,
                      disallow_autofill_windows=True)

        tool.ask("tab", "close", hidden_tab)
        check_no_leak(case, "no secure input leak after agent closes hidden password tab", shaar_pid,
                      disallow_autofill_windows=True)

        time.sleep(0.5)
        check_no_leak(case, "no secure input leak after agent finishes", shaar_pid,
                      disallow_autofill_windows=True)


def replace_state_keeps_typing_and_cursor(case: Case) -> None:
    """Typing in a field while the page calls history.replaceState on each key loses no chars or focus."""
    case.browser.open("/replace-state-typing.html?name=replace", "replace", "l")
    case.browser.bring_to_front()
    case.browser.click_page("replace", "search")
    wait_until(lambda: (case.site.state("replace") or {}).get("focus") == "search", 5, 0.1)
    tool = AgentTool(case.browser)
    tab = tool.tab("replace")
    case.desktop.type("harbour-notes")
    got = wait_until(
        lambda: (v if (v := tool.value(tab, "document.getElementById(\x27search\x27).value")) == "harbour-notes" else None),
        5, 0.1,
    ) or tool.value(tab, "document.getElementById(\x27search\x27).value")
    replaces = tool.value(tab, "window.replaceCount")
    focused = (case.site.state("replace") or {}).get("focus") == "search"
    case.check("typing while history.replaceState runs loses no characters", got == "harbour-notes",
               {"value": got, "replaceCount": replaces})
    case.check("cursor stays in the field after history.replaceState", focused and (replaces or 0) >= 10,
               {"focused": focused, "replaceCount": replaces})


def address_bar_survives_page_reload(case: Case) -> None:
    """Typing in the address panel while the page reloads itself keeps address bar focus and all chars."""
    case.browser.open("/self-reloading.html?name=reloader", "reloader", "l")
    case.browser.bring_to_front()
    case.desktop.key("l", "cmd")
    wait_until(lambda: case.browser.typed_address() is not None, 5, 0.1)
    case.desktop.type("address-stays-")
    reloaded = wait_until(
        lambda: any(e["data"].get("count", 0) >= 2 for e in case.site.events("reloader", "reloaded")),
        5, 0.1,
    )
    case.check("control: page reloaded while address bar was open", reloaded)
    case.desktop.type("intact")
    typed = wait_until(
        lambda: (v if (v := case.browser.typed_address()) and "address-stays-intact" in v else None),
        5, 0.1,
    ) or case.browser.typed_address()
    case.check("address bar kept focus and all typed characters across page reload",
               bool(typed and "address-stays-intact" in typed), typed)


def link_navigation_restores_autofocus_and_space_scroll(case: Case) -> None:
    """Following a link restores keyboard to the new document so autofocus typing and Space scroll work without clicking."""
    case.browser.open("/autofocus-link.html?name=link-start", "link-start", "l")
    case.browser.bring_to_front()
    started = case.browser.click_page("link-start", "go-auto")
    case.check("control: autofocus target committed", bool(case.site.wait("auto-target", "load", since=started, timeout=10)))
    time.sleep(0.4)
    case.desktop.type("after-link")
    typed = wait_until(
        lambda: next((e["data"]["value"] for e in reversed(case.site.events("auto-target", "typed"))
                      if e["data"].get("value") == "after-link"), None),
        5, 0.1,
    )
    case.check("typing into autofocus input works after link navigation without clicking",
               typed == "after-link", case.site.events("auto-target", "typed"))

    scroll_started = case.browser.click_page("auto-target", "go-scroll")
    case.check("control: scrollable target committed",
               bool(case.site.wait("scroll-target", "load", since=scroll_started, timeout=10)))
    time.sleep(0.4)
    space_started = time.monotonic()
    case.desktop.key("space")
    scrolled = case.site.wait("scroll-target", "scrolled", since=space_started, timeout=5)
    scroll_y = (scrolled or {}).get("data", {}).get("y", 0)
    case.check("Space scrolls the new document after link navigation without clicking",
               scroll_y > 0, scrolled)


def background_window_agent_does_not_disturb_window_a_typing(case: Case) -> None:
    """Typing in Window A (including Japanese text) is untouched while an agent navigates and closes a tab in Window B."""
    case.browser.open("/replace-state-typing.html?name=winA&noreplace=1", "winA", "l")
    case.browser.bring_to_front()
    case.browser.click_page("winA", "search")
    wait_until(lambda: (case.site.state("winA") or {}).get("focus") == "search", 5, 0.1)
    tool = AgentTool(case.browser)
    tab_a = tool.tab("winA")
    case.desktop.type("にほん")

    tool.ask("window", "open", "--url", f"{case.site.origin}/agent.html?name=winB1")
    tab_b1 = tool.tab("winB1")
    tool.ask("goto", "--tab", tab_b1, f"{case.site.origin}/password-field.html?name=winB2")
    tool.ask("wait", "--tab", tab_b1, "--load")
    tool.ask("tab", "close", tab_b1)

    case.desktop.type("ご")
    got = wait_until(
        lambda: (v if (v := tool.value(tab_a, "document.getElementById(\x27search\x27).value")) == "にほんご" else None),
        5, 0.1,
    ) or tool.value(tab_a, "document.getElementById(\x27search\x27).value")
    focused = (case.site.state("winA") or {}).get("focus") == "search"
    case.check("Window A kept focus and Japanese text while agent navigated and closed tab in Window B",
               got == "にほんご" and focused, {"value": got, "focused": focused})


def run(browser: Browser, evidence: Evidence) -> None:
    if not AgentTool(browser).is_in_app(evidence, "secure input isolation"):
        return
    browser.hidden_settings = (SETTING,)
    run_cases(browser, evidence, {
        "person password field transitions": with_new_profile(person_password_field_transitions),
        "agent background password field": with_new_profile(agent_background_password_field),
        "history.replaceState keeps typing and cursor": with_new_profile(replace_state_keeps_typing_and_cursor),
        "address bar survives self-reloading page": with_new_profile(address_bar_survives_page_reload),
        "link navigation restores autofocus and Space scroll": with_new_profile(link_navigation_restores_autofocus_and_space_scroll),
        "background window agent does not disturb Window A typing": with_new_profile(background_window_agent_does_not_disturb_window_a_typing),
    })
