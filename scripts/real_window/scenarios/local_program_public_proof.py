# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Real public-origin proof for local network access checks."""

from __future__ import annotations

from collections.abc import Callable
import contextlib
import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_prompt_cases, texts
from scenarios.local_program import (
    GREETING, LOCAL_NETWORK, NO_ADDRESS, PAGE, THIS_MAC, Kind, Programs,
    address_of, asked, is_right, running_programs,
)
from scenarios.permissions import allow_system_prompt
from scenarios.private_windows import close_window, open_private_window
from scenarios.session import find, press
from site_controls import click_entry, entry, open_panel
from site_server import Handler, Site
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


def _find_console_text(case: PromptCase, prefix: str) -> str | None:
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


def open_public_page(case: PromptCase) -> None:
    for _ in range(2):
        case.browser.enter_address(PUBLIC_ORIGIN, "l")
        if wait_until(lambda: _has_text(case, PUBLIC_MARKER), 20, 0.5):
            time.sleep(1)
            return
    case.shoot("public-page-failed")
    raise BrowserError(f"{PUBLIC_ORIGIN} did not load")


def open_console(case: PromptCase) -> dict:
    node = open_panel(case)
    _, window = entry(node, INSPECT_ENTRY)
    case.desktop.scroll(*center(window), -1200)
    time.sleep(0.8)
    click_entry(case, INSPECT_ENTRY)
    if not wait_until(lambda: case.browser.element("Close Inspector"), 10):
        case.shoot("inspector-failed")
        raise BrowserError("Inspector did not open")
    time.sleep(0.6)
    page_tab = wait_until(lambda: case.browser.element("Page"), 8)
    if not page_tab:
        case.shoot("inspector-no-page-tab")
        raise BrowserError("Inspector has no Page mode button")
    case.desktop.click(*center(page_tab["frame"]))
    time.sleep(0.6)
    console_btn = wait_until(lambda: case.browser.element("Console"), 8)
    if not console_btn:
        case.shoot("inspector-no-console")
        raise BrowserError("Inspector Page tools have no Console button")
    case.desktop.click(*center(console_btn["frame"]))
    time.sleep(0.6)
    field = wait_until(lambda: _find_console_input(case), 8)
    if not field:
        case.shoot("inspector-no-console-input")
        raise BrowserError("Console has no Run JavaScript input field")
    return field


def run_fetch(case: PromptCase, program: Site, tag: str) -> float:
    host, port = program.server_address[:2]
    url = f"http://{host}:{port}/greeting?page={tag}"
    expr = (
        f"fetch({url!r}).then(r=>r.text())"
        f".then(t=>console.log(LNA_OK:{tag}:+t),e=>console.log(LNA_ERR:{tag}:+e));void 0"
    )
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


def wait_console_outcome(case: PromptCase, program: Site, tag: str, since: float) -> dict:
    ok_prefix = f"LNA_OK:{tag}:"
    err_prefix = f"LNA_ERR:{tag}:"

    def found():
        ok = _find_console_text(case, ok_prefix)
        if ok is not None:
            return {"text": ok.split(ok_prefix, 1)[1].strip()}
        err = _find_console_text(case, err_prefix)
        if err is not None:
            return {"error": err.split(err_prefix, 1)[1]}
        return None

    answer = wait_until(found, ANSWER_SECONDS, 0.3)
    return {"answer": answer, "reached": asked(program, tag, since)}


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
        open_console(case)
        started = run_fetch(case, program, tag)

        sheet = case.expect_sheet(label, f"Allow {kind.title}?")
        case.check(f"{label}: the question names {PUBLIC_ORIGIN}", case.names(sheet, PUBLIC_ORIGIN), texts(sheet))
        case.check(f"{label}: nothing is reached before the answer", not asked(program, tag, started))
        case.press(button)
        case.check(f"{label}: the question closes", case.gone())
        if allowed and kind == LOCAL_NETWORK and (prompt := allow_system_prompt(case, label)):
            case.save(f"{label}-macos-question.json", prompt)
            tag = f"{tag}-retry"
            started = run_fetch(case, program, tag)

        found = wait_console_outcome(case, program, tag, started)
        case.shoot(f"{label}-answered")
        case.check(
            f"{label}: the page {'reaches the program' if allowed else 'gets an error'}",
            (found["reached"] and GREETING in str((found["answer"] or {}).get("text", ""))) if allowed else is_right(found, False),
            found,
        )
    return action


@contextlib.contextmanager
def managed_public_override(bundle_id: str, port: int):
    plist = f"/Library/Managed Preferences/{bundle_id}"
    written = False
    try:
        done = subprocess.run(
            ["sudo", "-n", "defaults", "write", plist,
             "LocalNetworkAccessIpAddressSpaceOverrides", "-array", f"127.0.0.1:{port}=public"],
            capture_output=True, text=True,
        )
        written = done.returncode == 0
        yield written, done.stderr.strip()
    finally:
        if written:
            subprocess.run(["sudo", "-n", "defaults", "delete", plist, "LocalNetworkAccessIpAddressSpaceOverrides"], capture_output=True)


def _open_privately_url(case: PromptCase, site: Site, path: str, page: str) -> None:
    started = time.monotonic()
    case.browser.enter_address(site.origin + path, "l")
    proceed = find(case.browser, "Continue with HTTP", "AXButton", timeout=5)
    if proceed:
        press(case.browser, "Continue with HTTP", "AXButton")
    if not site.wait(page, "load", since=started, timeout=20):
        raise BrowserError(f"{page} did not load in the private window")
    time.sleep(1)


def _click_site_button(case: PromptCase, site: Site, page: str, name: str) -> float:
    for _ in range(3):
        started = case.browser.click_page(page, name)
        pressed = site.wait(page, "mousedown", since=started, timeout=3)
        if pressed and pressed["data"]["target"] == name:
            return started
    raise BrowserError(f"No click reached {name!r}")


def private_window_policy_case(programs: Programs) -> Callable[[PromptCase], None]:
    def action(case: PromptCase) -> None:
        public_site = Site("127.0.0.1", Handler)
        try:
            port = public_site.server_address[1]
            with managed_public_override(case.browser.info["CFBundleIdentifier"], port) as (ok, err):
                if not case.check("managed policy override written", ok, err):
                    return
                case.browser.start_clean()
                open_private_window(case)
                case.browser.window_id = case.browser.ordinary_windows()[0]["id"]
                try:
                    original_site = case.browser.site
                    case.browser.site = public_site
                    try:
                        with typing_again(case):
                            for kind, program in programs.items():
                                page = f"priv-policy-{kind.name}"
                                _open_privately_url(case, public_site, address_of(PAGE, page, program), page)
                                started = _click_site_button(case, public_site, page, "ask")
                                case.check(f"{kind.name}: a private window asks nothing", case.no_sheet())
                                answer = public_site.wait(page, "answer", since=started, timeout=ANSWER_SECONDS)
                                found = {"answer": answer and answer["data"], "reached": asked(program, page, started)}
                                case.look(page)
                                case.check(f"{kind.name}: the page gets an error", is_right(found, False), found)
                    finally:
                        case.browser.site = original_site
                    close_window(case)
                finally:
                    case.browser.window_id = None
        finally:
            public_site.shutdown()
            public_site.server_close()
    return action


def run(browser: Browser, evidence: Evidence) -> None:
    with running_programs() as programs:
        run_prompt_cases(browser, evidence, {
            "public this-mac Block": public_case(THIS_MAC, "Block", programs),
            "public this-mac Allow": public_case(THIS_MAC, "Allow", programs),
            "public local-network Block": public_case(LOCAL_NETWORK, "Block", programs),
            "public local-network Allow": public_case(LOCAL_NETWORK, "Allow", programs),
            "private window via policy override": private_window_policy_case(programs),
        })
