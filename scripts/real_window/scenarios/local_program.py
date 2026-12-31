# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What happens when a web page wants to reach a program on this Mac or a device on the local network (#4146).

Chromium lets a public page do that only after the user has agreed, with one question for this Mac and another for
the local network. A browser that does not know the questions asks nothing, and the page waits for ever. Each site is
asked once: Allow reaches the program and Block does not, also after a reload. A private window refuses at once.

The program is a second server on this Mac. For the local network it listens on the Mac's own address there, which
Chromium judges like any other device. Public cases run from real public origins (example.com and example.org). The
control is the local test page from this Mac.
"""

from __future__ import annotations

from collections.abc import Callable
import contextlib
from dataclasses import dataclass
import ipaddress
import json
from pathlib import Path
import re
import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_prompt_cases, texts
from scenarios.permissions import allow_system_prompt
from scenarios.private_windows import close_window, open_private_window, open_privately
from site_controls import click_entry, entry, open_panel
from site_server import ROOT, Handler, Site
from tabs import quit_app, typing_again


GREETING = "The harbour app is here"
PAGE = "/local_program.html"
PUBLIC_ORIGINS = ("https://example.com", "https://example.org")
PUBLIC_MARKER = "Example Domain"
INSPECT_ENTRY = "site-inspect-element"
ANSWER_SECONDS = 12
CATALOG = ROOT / "Sources/BrowserCore/Resources/Panels.xcstrings"
INSPECTOR_CATALOG = ROOT / "Sources/BrowserCore/Resources/Inspector.xcstrings"
INSPECTOR_TOOLS_CATALOG = ROOT / "Sources/BrowserCore/Resources/InspectorTools.xcstrings"
LANGUAGES = {"English": "en", "Hebrew": "he"}
NO_ADDRESS = "this Mac has no address on a local network"


@dataclass(frozen=True)
class Kind:
    """What the page wants to reach, and how the question names it."""

    name: str
    title: str
    purpose: str


THIS_MAC = Kind("this-mac", "access to apps on this Mac", "connect to apps on this Mac")
LOCAL_NETWORK = Kind("local-network", "access to your local network", "connect to devices on your local network")
Programs = dict[Kind, Site]


class ProgramHandler(Handler):
    """Greets every page, keeps who asked, and takes nothing. On the local network others can reach it too."""

    def do_GET(self) -> None:
        self.server.receive({"page": "program", "event": "asked", "data": self.query(), "state": {}})
        self.respond(GREETING.encode(), headers={"Access-Control-Allow-Origin": "*"})

    def do_POST(self) -> None:
        self.send_error(405)


def local_address(interfaces: str | None = None) -> str | None:
    """The address of this Mac on its local network. Tunnels, which name both of their ends, do not count."""
    listed = interfaces or subprocess.run(["ifconfig"], capture_output=True, text=True, check=True).stdout
    found = [ipaddress.ip_address(text) for text in re.findall(r"^\s+inet (\S+) netmask", listed, re.MULTILINE)]
    return next((str(address) for address in found if address.is_private and not address.is_loopback), None)


def said_in(catalog: Path, text: str, language: str) -> str:
    """The app's own text in this language from a string catalog."""
    entry_data = json.loads(catalog.read_text(encoding="utf-8"))["strings"][text]
    return entry_data["localizations"][language]["stringUnit"]["value"] if language != "en" else text


def said(text: str, language: str) -> str:
    """The app's own text in this language."""
    return said_in(CATALOG, text, language)


def start_in(case: PromptCase, language: str) -> None:
    """A new profile in this language. Setup is left in English first."""
    case.browser.start_clean()
    if language == "en":
        return
    quit_app(case)
    subprocess.run(["defaults", "write", case.browser.info["CFBundleIdentifier"], "BrowserLanguage.selection",
                    language], check=True)
    case.browser.launch()


def address_of(path: str, page: str, program: Site) -> str:
    host, port = program.server_address[:2]
    return f"{path}?name={page}&program={host}:{port}"


def asked(program: Site, page: str, since: float) -> bool:
    """Whether the program heard from the page."""
    return any(item["data"].get("page") == page for item in program.events("program", since=since))


def outcome(case: PromptCase, program: Site, page: str, since: float) -> dict:
    """What the local control page learned, and whether the program heard from it."""
    answer = case.site.wait(page, "answer", since=since, timeout=ANSWER_SECONDS)
    return {"answer": answer and answer["data"], "reached": asked(program, page, since)}


def is_right(found: dict, allowed: bool) -> bool:
    """With Allow the page gets the greeting. Otherwise it gets an error, and the program hears nothing."""
    answer = found["answer"] or {}
    if allowed:
        return found["reached"] and GREETING in str(answer.get("text", ""))
    return not found["reached"] and bool(answer.get("error"))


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


def _find_console_input(case: PromptCase, language: str = "en") -> dict | None:
    prompt_label = said_in(INSPECTOR_TOOLS_CATALOG, "Run JavaScript", language)
    fields: list[dict] = []
    for node in walk(case.desktop.tree(case.browser.pid)):
        frame = node.get("frame")
        if not frame or frame.get("width", 0) <= 0 or frame.get("height", 0) <= 0:
            continue
        if node.get("role") == "AXTextField":
            if any(prompt_label in value for value in _node_texts(node)):
                return node
            fields.append(node)
    return max(fields, key=lambda item: item["frame"]["y"]) if fields else None


def _find_devtools_prompt(case: PromptCase) -> dict | None:
    candidates: list[dict] = []
    for node in walk(case.desktop.tree(case.browser.pid)):
        frame = node.get("frame")
        if not frame or frame.get("width", 0) <= 0 or frame.get("height", 0) <= 0:
            continue
        if node.get("role") in ("AXTextArea", "AXTextField", "AXComboBox"):
            if any("Console prompt" in value for value in _node_texts(node)):
                return node
            candidates.append(node)
    return max(candidates, key=lambda item: item["frame"]["y"]) if candidates else None


def open_public_page(case: PromptCase, origin: str, shortcut: str = "t") -> None:
    for _ in range(2):
        case.browser.enter_address(origin, shortcut)
        if wait_until(lambda: _has_text(case, PUBLIC_MARKER), 20, 0.5):
            time.sleep(1)
            return
    case.shoot("public-page-failed")
    raise BrowserError(f"{origin} did not load")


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


def open_console(case: PromptCase, language: str = "en") -> str:
    """Opens Shaar Inspector Page Console, falling back to Chromium DevTools dock."""
    close_label = said_in(INSPECTOR_CATALOG, "Close Inspector", language)
    page_label = said_in(INSPECTOR_CATALOG, "Page", language)
    console_label = said_in(INSPECTOR_TOOLS_CATALOG, "Console", language)
    node = open_panel(case)
    _, window = entry(node, INSPECT_ENTRY)
    case.desktop.scroll(*center(window), -1200)
    time.sleep(0.8)
    click_entry(case, INSPECT_ENTRY)
    close_btn = wait_until(lambda: case.browser.element(close_label), 10)
    if close_btn:
        time.sleep(0.6)
        page_tab = wait_until(lambda: case.browser.element(page_label), 5)
        if page_tab:
            case.desktop.click(*center(page_tab["frame"]))
            time.sleep(0.6)
            console_btn = wait_until(lambda: case.browser.element(console_label), 6)
            if console_btn:
                case.desktop.click(*center(console_btn["frame"]))
                time.sleep(0.6)
                if wait_until(lambda: _find_console_input(case, language), 6):
                    return "inspector"
        case.desktop.click(*center(close_btn["frame"]))
        time.sleep(0.5)
    return open_devtools_console(case)


def fetch_expression(program: Site, tag: str) -> str:
    """Single-quoted fetch whose runtime marker cannot match the echoed console input."""
    host, port = program.server_address[:2]
    url = f"http://{host}:{port}/greeting?page={tag}"
    return (
        f"fetch('{url}').then(r=>r.text())"
        f".then(t=>{{const m='LNA_'+'OK:{tag}:'+t;document.body.innerText=m;console.log(m)}})"
        f".catch(e=>{{const m='LNA_'+'ERR:{tag}:'+e;document.body.innerText=m;console.log(m)}});void 0"
    )


def control_fetch_expression(url: str) -> str:
    """Same-origin fetch in a private window proving console execution works before testing refusals."""
    return (
        f"fetch('{url}').then(r=>{{const m='LNA_'+'CTRL:'+r.status;document.body.innerText=m;console.log(m)}})"
        f".catch(e=>{{const m='LNA_'+'CTRL_ERR:'+e;document.body.innerText=m;console.log(m)}});void 0"
    )


def _submit_console(case: PromptCase, mode: str, expr: str, language: str = "en") -> float:
    if mode == "inspector":
        field = wait_until(lambda: _find_console_input(case, language), 6)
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


def run_fetch(case: PromptCase, mode: str, program: Site, tag: str, language: str = "en") -> float:
    return _submit_console(case, mode, fetch_expression(program, tag), language)


def run_control_fetch(case: PromptCase, mode: str, url: str) -> str | None:
    _submit_console(case, mode, control_fetch_expression(url))

    def found():
        ok = _find_text_with(case, "LNA_CTRL:")
        if ok is not None:
            return ok.split("LNA_CTRL:", 1)[1].strip()
        err = _find_text_with(case, "LNA_CTRL_ERR:")
        if err is not None:
            return f"error:{err.split('LNA_CTRL_ERR:', 1)[1].strip()}"
        return None

    return wait_until(found, ANSWER_SECONDS, 0.3)


def public_outcome(case: PromptCase, program: Site, tag: str, since: float) -> dict:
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


def answer_question(case: PromptCase, kind: Kind, program: Site, origin: str, language: str, button: str) -> None:
    """Asks from one public site, answers, and asks again after a reload."""
    allowed, label = button == "Allow", f"{kind.name}, {button}"
    tag = f"{kind.name}-{button.lower()}"
    open_public_page(case, origin)
    mode = open_console(case, language)
    started = run_fetch(case, mode, program, tag, language)

    sheet = case.expect_sheet(label, said("Allow %@?", language).replace("%@", said(kind.title, language)))
    purpose = said("This site wants to %@.", language).replace("%@", said(kind.purpose, language))
    case.check(f"{label}: the question says what the site wants", case.names(sheet, purpose), texts(sheet))
    case.check(f"{label}: the question names the site", case.names(sheet, origin), texts(sheet))
    case.check(f"{label}: nothing is reached before the answer", not asked(program, tag, started))
    case.press(said(button, language))
    case.check(f"{label}: the question closes", case.gone())
    if allowed and kind == LOCAL_NETWORK and (prompt := allow_system_prompt(case, label)):
        case.save(f"{label}-macos-question.json", prompt)
        tag = f"{tag}-retry"
        started = run_fetch(case, mode, program, tag, language)
    found = public_outcome(case, program, tag, started)
    case.shoot(f"{label}-answered")
    case.check(f"{label}: the page {'reaches the program' if allowed else 'gets an error'}",
               is_right(found, allowed), found)

    case.desktop.key("r", "cmd")
    if not wait_until(lambda: _has_text(case, PUBLIC_MARKER), 15, 0.5):
        raise BrowserError(f"{origin} did not reload")
    time.sleep(1)
    again_tag = f"{tag}-again"
    started = run_fetch(case, mode, program, again_tag, language)
    case.check(f"{label}: the site is asked only once", case.no_sheet())
    found = public_outcome(case, program, again_tag, started)
    case.shoot(f"{label}-again")
    case.check(f"{label}: the answer still counts after a reload", is_right(found, allowed), found)


def questions(kind: Kind, language: str, programs: Programs) -> Callable[[PromptCase], None]:
    """One site is allowed and the other is blocked, so the second question shows that each site is asked."""
    def action(case: PromptCase) -> None:
        if kind not in programs:
            case.not_tested("the question appears", NO_ADDRESS)
            return
        start_in(case, language)
        answer_question(case, kind, programs[kind], PUBLIC_ORIGINS[0], language, "Allow")
        answer_question(case, kind, programs[kind], PUBLIC_ORIGINS[1], language, "Block")
    return action


def separate_questions(programs: Programs) -> Callable[[PromptCase], None]:
    """Allow for this Mac says nothing about the local network."""
    def action(case: PromptCase) -> None:
        if LOCAL_NETWORK not in programs:
            case.not_tested("the same site is asked for the local network as well", NO_ADDRESS)
            return
        case.browser.start_clean()
        open_public_page(case, PUBLIC_ORIGINS[0])
        mode = open_console(case)
        for kind in (THIS_MAC, LOCAL_NETWORK):
            run_fetch(case, mode, programs[kind], f"sep-{kind.name}")
            sheet = case.wait_sheet(kind.title)
            case.shoot(kind.name)
            if not case.check(f"the site is asked for {kind.name}", sheet):
                return
            case.press("Allow")
            case.gone()
            if kind == LOCAL_NETWORK:
                allow_system_prompt(case, kind.name)
    return action


def local_page(programs: Programs) -> Callable[[PromptCase], None]:
    def action(case: PromptCase) -> None:
        case.browser.start_clean()
        for kind, program in programs.items():
            page = f"local-{kind.name}"
            case.open(case.site.origin + address_of(PAGE, page, program), page)
            found = outcome(case, program, page, case.click_page(page, "ask"))
            case.check(f"control: a page from this Mac reaches the program ({kind.name})", is_right(found, True), found)
    return action


def ask_privately(case: PromptCase, programs: Programs) -> None:
    open_privately(case, address_of(PAGE, "private-local", programs[THIS_MAC]), "private-local")
    found = outcome(case, programs[THIS_MAC], "private-local", case.click_page("private-local", "ask"))
    case.check("control: a page from this Mac reaches the program", is_right(found, True), found)

    open_public_page(case, PUBLIC_ORIGINS[0], "l")
    mode = open_devtools_console(case)
    control_status = run_control_fetch(case, mode, f"{PUBLIC_ORIGINS[0]}/")
    case.check("control: a public page in a private window can fetch itself",
               control_status == "200", control_status)
    for kind, program in programs.items():
        tag = f"private-{kind.name}"
        started = run_fetch(case, mode, program, tag)
        case.check(f"{kind.name}: a private window asks nothing", case.no_sheet())
        found = public_outcome(case, program, tag, started)
        case.look(tag)
        case.check(f"{kind.name}: the page gets an error", is_right(found, False), found)


def private_window(programs: Programs) -> Callable[[PromptCase], None]:
    def action(case: PromptCase) -> None:
        case.browser.start_clean()
        open_private_window(case)
        case.browser.window_id = case.browser.ordinary_windows()[0]["id"]
        try:
            with typing_again(case):
                ask_privately(case, programs)
            close_window(case)
        finally:
            case.browser.window_id = None
    return action


@contextlib.contextmanager
def running_programs():
    """The program on this Mac and, when the Mac has an address there, the one on the local network."""
    addresses = {THIS_MAC: "127.0.0.1", LOCAL_NETWORK: local_address()}
    programs = {kind: Site(address, ProgramHandler) for kind, address in addresses.items() if address}
    try:
        yield programs
    finally:
        for program in programs.values():
            program.shutdown()
            program.server_close()


def run(browser: Browser, evidence: Evidence) -> None:
    with running_programs() as programs:
        run_prompt_cases(browser, evidence, {
            "page from this Mac": local_page(programs),
            **{f"{kind.name} in {name}": questions(kind, language, programs)
               for name, language in LANGUAGES.items() for kind in (THIS_MAC, LOCAL_NETWORK)},
            "two questions for one site": separate_questions(programs),
            "private window": private_window(programs)})
