# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Real public-origin proof for local network access checks."""

from __future__ import annotations

from collections.abc import Callable
import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_prompt_cases, texts
from scenarios.local_program import (
    GREETING, LOCAL_NETWORK, NO_ADDRESS, THIS_MAC, Kind, Programs,
    asked, running_programs,
)
from scenarios.permissions import allow_system_prompt
from scenarios.private_windows import close_window, open_private_window
from site_controls import click_entry, entry, open_panel
from site_server import Site
from tabs import typing_again


PUBLIC_ORIGIN = "https://example.com"
PUBLIC_MARKER = "Example Domain"
INSPECT_ENTRY = "site-inspect-element"
ANSWER_SECONDS = 12


def _node_texts(node: dict) -> tuple[str, ...]:
    return tuple(str(node[k]) for k in ("title", "label", "value") if node.get(k))


def _has_text(case: PromptCase, needle: str) -> bool:
    for node in walk(case.desktop.tree(case.browser.pid)):
        if any(needle in value for value in _node_texts(node)):
            return True
    return False


def _find_text_with(case: PromptCase, prefix: str) -> str | None:
    for node in walk(case.desktop.tree(case.browser.pid)):
        for value in _node_texts(node):
            if prefix in value:
                return value
    return None


def _find_console_input(case: PromptCase) -> dict | None:
    fields: list[dict] = []
    for node in walk(case.desktop.tree(case.browser.pid)):
        frame = node.get("frame")
        if not frame or frame.get("width", 0) <= 0 or frame.get("height", 0) <= 0:
            continue
        if node.get("role") == "AXTextField":
            if any("Run JavaScript" in value for value in _node_texts(node)):
                return node
            fields.append(node)
    return max(fields, key=lambda item: item["frame"]["y"]) if fields else None


def _find_devtools_prompt(case: PromptCase) -> dict | None:
    candidates: list[dict] = []
    for node in walk(case.desktop.tree(case.browser.pid)):
        frame = node.get("frame")
        if not frame or frame.get("width", 0) <= 0 or frame.get("height", 0) <= 0:
            continue
        role = node.get("role")
        if role in ("AXTextArea", "AXTextField", "AXComboBox"):
            if any("Console prompt" in value for value in _node_texts(node)):
                return node
            candidates.append(node)
    return max(candidates, key=lambda item: item["frame"]["y"]) if candidates else None


def open_public_page(case: PromptCase) -> None:
    for _ in range(2):
        case.browser.enter_address(PUBLIC_ORIGIN, "l")
        if wait_until(lambda: _has_text(case, PUBLIC_MARKER), 20, 0.5):
            time.sleep(1)
            return
    case.shoot("public-page-failed")
    raise BrowserError(f"{PUBLIC_ORIGIN} did not load")


def open_devtools_console(case: PromptCase) -> str:
    """Opens the Chromium DevTools dock and selects its Console tab."""
    case.desktop.key("i", "cmd+alt+shift")
    console_tab = wait_until(lambda: case.browser.element("Console"), 10, 0.4)
    if not console_tab:
        case.shoot("devtools-no-console-tab")
        raise BrowserError("Chromium DevTools dock has no Console tab")
    case.desktop.click(*center(console_tab["frame"]))
    time.sleep(0.8)
    prompt = wait_until(lambda: _find_devtools_prompt(case), 8, 0.3)
    if prompt:
        case.desktop.click(*center(prompt["frame"]))
        time.sleep(0.3)
    return "devtools"


def open_console(case: PromptCase) -> str:
    """Opens Shaar Inspector Page Console, falling back to Chromium DevTools dock."""
    node = open_panel(case)
    _, window = entry(node, INSPECT_ENTRY)
    case.desktop.scroll(*center(window), -1200)
    time.sleep(0.8)
    click_entry(case, INSPECT_ENTRY)
    close_btn = wait_until(lambda: case.browser.element("Close Inspector"), 10)
    if close_btn:
        time.sleep(0.6)
        page_tab = wait_until(lambda: case.browser.element("Page"), 5)
        if page_tab:
            case.desktop.click(*center(page_tab["frame"]))
            time.sleep(0.6)
            console_btn = wait_until(lambda: case.browser.element("Console"), 6)
            if console_btn:
                case.desktop.click(*center(console_btn["frame"]))
                time.sleep(0.6)
                if wait_until(lambda: _find_console_input(case), 6):
                    return "inspector"
        case.desktop.click(*center(close_btn["frame"]))
        time.sleep(0.5)
    return open_devtools_console(case)


def _fetch_expr(program: Site, tag: str) -> str:
    host, port = program.server_address[:2]
    url = f"http://{host}:{port}/greeting?page={tag}"
    return (
        f"fetch('{url}').then(r=>r.text())"
        f".then(t=>{{document.body.innerText='LNA_OK:{tag}:'+t;console.log('LNA_OK:{tag}:'+t)}})"
        f".catch(e=>{{document.body.innerText='LNA_ERR:{tag}:'+e;console.log('LNA_ERR:{tag}:'+e)}});void 0"
    )


def run_fetch(case: PromptCase, mode: str, program: Site, tag: str) -> float:
    expr = _fetch_expr(program, tag)
    if mode == "inspector":
        field = wait_until(lambda: _find_console_input(case), 6)
        if not field:
            raise BrowserError("Console input field disappeared")
        subprocess.run(["pbcopy"], input=expr, text=True, check=True)
        case.desktop.click(*center(field["frame"]))
        time.sleep(0.2)
        case.desktop.key("a", "cmd")
        case.desktop.key("v", "cmd")
        time.sleep(0.2)
        started = time.monotonic()
        case.desktop.key("return")
        return started

    prompt = wait_until(lambda: _find_devtools_prompt(case), 6)
    if prompt:
        case.desktop.click(*center(prompt["frame"]))
        time.sleep(0.2)
    case.desktop.type(expr)
    time.sleep(0.2)
    started = time.monotonic()
    case.desktop.key("return")
    return started


def wait_outcome(case: PromptCase, program: Site, tag: str, since: float) -> dict:
    ok_prefix = f"LNA_OK:{tag}:"
    err_prefix = f"LNA_ERR:{tag}:"

    def found():
        ok = _find_text_with(case, ok_prefix)
        if ok is not None:
            return {"text": ok.split(ok_prefix, 1)[1].strip()}
        err = _find_text_with(case, err_prefix)
        if err is not None:
            return {"error": err.split(err_prefix, 1)[1].strip()}
        return None

    answer = wait_until(found, ANSWER_SECONDS, 0.3)
    return {"answer": answer, "reached": asked(program, tag, since)}


def _is_expected(found: dict, allowed: bool) -> bool:
    answer = found["answer"] or {}
    if allowed:
        return found["reached"] and GREETING in str(answer.get("text", ""))
    return not found["reached"] and bool(answer.get("error"))


def public_case(kind: Kind, button: str, programs: Programs) -> Callable[[PromptCase], None]:
    def action(case: PromptCase) -> None:
        if kind not in programs:
            case.not_tested("the question appears", NO_ADDRESS)
            return
        allowed = button == "Allow"
        label = f"{kind.name}, {button}"
        tag = f"pub-{kind.name}-{button.lower()}"
        program = programs[kind]

        case.browser.start_clean()
        open_public_page(case)
        mode = open_console(case)
        started = run_fetch(case, mode, program, tag)

        sheet = case.expect_sheet(label, f"Allow {kind.title}?")
        case.check(f"{label}: the question names {PUBLIC_ORIGIN}", case.names(sheet, PUBLIC_ORIGIN), texts(sheet))
        case.check(f"{label}: nothing is reached before the answer", not asked(program, tag, started))
        case.press(button)
        case.check(f"{label}: the question closes", case.gone())
        if allowed and kind == LOCAL_NETWORK and (prompt := allow_system_prompt(case, label)):
            case.save(f"{label}-macos-question.json", prompt)
            tag = f"{tag}-retry"
            started = run_fetch(case, mode, program, tag)

        found = wait_outcome(case, program, tag, started)
        case.shoot(f"{label}-answered")
        case.check(
            f"{label}: the page {'reaches the program' if allowed else 'gets an error'}",
            _is_expected(found, allowed),
            found,
        )
    return action


def private_window_case(programs: Programs) -> Callable[[PromptCase], None]:
    def action(case: PromptCase) -> None:
        case.browser.start_clean()
        open_private_window(case)
        case.browser.window_id = case.browser.ordinary_windows()[0]["id"]
        try:
            with typing_again(case):
                open_public_page(case)
                mode = open_devtools_console(case)
                for kind, program in programs.items():
                    tag = f"priv-{kind.name}"
                    started = run_fetch(case, mode, program, tag)
                    case.check(f"{kind.name}: a private window asks nothing", case.no_sheet())
                    found = wait_outcome(case, program, tag, started)
                    case.look(tag)
                    case.check(f"{kind.name}: the page gets an error", _is_expected(found, False), found)
            close_window(case)
        finally:
            case.browser.window_id = None
    return action


def run(browser: Browser, evidence: Evidence) -> None:
    with running_programs() as programs:
        run_prompt_cases(browser, evidence, {
            "public this-mac Block": public_case(THIS_MAC, "Block", programs),
            "public this-mac Allow": public_case(THIS_MAC, "Allow", programs),
            "public local-network Block": public_case(LOCAL_NETWORK, "Block", programs),
            "public local-network Allow": public_case(LOCAL_NETWORK, "Allow", programs),
            "private window": private_window_case(programs),
        })
