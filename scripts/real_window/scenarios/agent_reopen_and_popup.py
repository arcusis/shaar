# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""External link, Dock reopen, and visible-page login popup while an agent uses a tab (#4630)."""

from __future__ import annotations

import json
import subprocess
import time

from agent_tool import SETTING, AgentTool
from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from steps import Case, click_dock_icon, run_cases, with_new_profile


AWAY_SECONDS = 7.0  # Past ARCActivationGuard's 5-second leave window so _hasActiveAgentTabs is tested.


def agent_page_url(case: Case, name: str) -> str:
    return f"{case.site.origin}/agent.html?name={name}"


def open_agent_tab(case: Case, tool: AgentTool, name: str) -> str:
    url = agent_page_url(case, name)
    tool.ask("tab", "open", "--url", url)
    tab = tool.tab(name)
    tool.value(tab, "document.title")
    return tab


def activate_finder(case: Case) -> int:
    finder = case.desktop.call("pid", "com.apple.finder")[0]
    case.desktop.activate(finder)
    if not wait_until(lambda: case.desktop.session()["frontmostPID"] == finder, 6):
        raise BrowserError("Finder did not become frontmost")
    return finder


def external_link_while_agent_active(case: Case) -> None:
    """An external link (`open -a Shaar.app <url>`) brings Shaar forward while an agent uses a tab."""
    case.browser.open("/agent.html?name=user-base", "user-base")
    tool = AgentTool(case.browser, "reopen-agent")
    tab = open_agent_tab(case, tool, "agent-ext-link")
    tool.value(tab, "window.__agentActive = true")

    activate_finder(case)
    time.sleep(AWAY_SECONDS)
    # Keep the agent actively working in its tab past the 5s leave window.
    tool.value(tab, "window.__agentPing = (window.__agentPing || 0) + 1")

    link_url = f"{case.site.origin}/plain.html?name=from-other-app"
    subprocess.run(["open", "-a", case.browser.app, link_url], check=True)
    came_forward = bool(
        wait_until(lambda: case.desktop.session()["frontmostPID"] == case.browser.pid, 10, 0.2)
    )
    case.look("external-link-front")
    front_pid = case.desktop.session()["frontmostPID"]
    case.save("external-link-results.json", {
        "cameForward": came_forward,
        "frontPID": front_pid,
        "browserPID": case.browser.pid,
    })
    case.check(
        "external link brings Shaar to the front while an agent actively uses a tab",
        came_forward,
        {"frontPID": front_pid, "browserPID": case.browser.pid},
    )


def dock_reopen_while_agent_active(case: Case) -> None:
    """Dock reopen brings Shaar forward while an agent actively uses a tab."""
    case.browser.open("/agent.html?name=user-dock-base", "user-dock-base")
    tool = AgentTool(case.browser, "dock-agent")
    tab = open_agent_tab(case, tool, "agent-dock")
    tool.value(tab, "window.__agentActive = true")

    activate_finder(case)
    time.sleep(AWAY_SECONDS)
    tool.value(tab, "window.__agentPing = (window.__agentPing || 0) + 1")

    if not click_dock_icon(case, case.browser.info["CFBundleName"]):
        subprocess.run(["open", "-a", case.browser.app], check=True)
    came_forward = bool(
        wait_until(lambda: case.desktop.session()["frontmostPID"] == case.browser.pid, 10, 0.2)
    )
    case.look("dock-reopen-front")
    front_pid = case.desktop.session()["frontmostPID"]
    case.save("dock-reopen-results.json", {
        "cameForward": came_forward,
        "frontPID": front_pid,
        "browserPID": case.browser.pid,
    })
    case.check(
        "Dock reopen brings Shaar to the front while an agent actively uses a tab",
        came_forward,
        {"frontPID": front_pid, "browserPID": case.browser.pid},
    )


def login_popup_when_user_sees_agent_page(case: Case) -> None:
    """A login popup opened while the user is looking at an agent-used page opens in front with keyboard."""
    case.browser.open("/popup-opener.html?name=visible-login-host", "visible-login-host")
    case.browser.bring_to_front()
    tool = AgentTool(case.browser, "popup-agent")
    tab = tool.tab("visible-login-host")
    # Replace #open click listener so it opens an about:blank popup with width/height and writes its own form.
    replace_js = (
        "(() => {"
        " const oldBtn = document.getElementById('open');"
        " const btn = oldBtn.cloneNode(true);"
        " oldBtn.replaceWith(btn);"
        " btn.addEventListener('click', () => {"
        "   const w = window.open('about:blank', 'login-popup', 'width=460,height=420');"
        "   window.__loginPopup = w;"
        "   if (w && w.document) {"
        "     w.document.open();"
        "     w.document.write('<!doctype html><title>Login popup</title><input id=popup-field autocomplete=off autofocus style=font-size:20px;width:300px;height:36px>');"
        "     w.document.close();"
        "     const input = w.document.getElementById('popup-field');"
        "     if (input) input.focus();"
        "   }"
        " });"
        " return true;"
        "})()"
    )
    tool.value(tab, replace_js)
    # Mark this visible tab as actively used by an agent (read-only) before the user clicks.
    tool.ask("snapshot", "--tab", tab)

    before_ids = {win["id"] for win in case.browser.large_windows()}
    case.browser.click_page("visible-login-host", "open")

    def opened_window_in_front() -> bool:
        large = case.browser.large_windows()
        return bool(large) and large[0]["id"] not in before_ids

    def opened_foreground_tab() -> bool:
        tabs = tool.ask("tab", "list")
        return any(item.get("title") == "Login popup" and item.get("isSelected") for item in tabs)

    popup_in_front = bool(
        wait_until(lambda: opened_window_in_front() or opened_foreground_tab(), 10, 0.2)
    )
    popup_opened = popup_in_front
    time.sleep(0.4)
    large_after = case.browser.large_windows()
    front_win_id = large_after[0]["id"] if large_after else 0

    typed = ""
    if popup_in_front:
        case.desktop.type("login-ok")
        wait_until(
            lambda: tool.value(
                tab, "window.__loginPopup?.document?.getElementById('popup-field')?.value || ''"
            ) == "login-ok",
            6,
            0.2,
        )
        typed = str(
            tool.value(
                tab, "window.__loginPopup?.document?.getElementById('popup-field')?.value || ''"
            )
        )

    case.look("login-popup-in-front")
    front_pid = case.desktop.session()["frontmostPID"]
    case.save("login-popup-results.json", {
        "popupOpened": popup_opened,
        "popupInFront": popup_in_front,
        "typed": typed,
        "frontPID": front_pid,
        "browserPID": case.browser.pid,
        "beforeIDs": sorted(before_ids),
        "frontWindowID": front_win_id,
    })
    case.check(
        "login popup opens in front when the user sees the agent-used page",
        popup_in_front and front_pid == case.browser.pid,
        {"popupOpened": popup_opened, "popupInFront": popup_in_front, "frontPID": front_pid},
    )
    case.check(
        "login popup receives keyboard input",
        typed == "login-ok",
        {"typed": typed},
    )


def run(browser: Browser, evidence: Evidence) -> None:
    if not AgentTool(browser).is_in_app(evidence, "agent reopen and popup"):
        return
    browser.hidden_settings = (SETTING,)
    run_cases(browser, evidence, {
        "external link brings Shaar forward while agent uses a tab": with_new_profile(
            external_link_while_agent_active
        ),
        "Dock reopen brings Shaar forward while agent uses a tab": with_new_profile(
            dock_reopen_while_agent_active
        ),
        "login popup opens in front with keyboard when user sees agent page": with_new_profile(
            login_popup_when_user_sees_agent_page
        ),
    })
