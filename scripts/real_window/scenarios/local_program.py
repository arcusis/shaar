# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What happens when a web page wants to reach a program on this Mac or a device on the local network (#4146).

Chromium lets a public page do that only after the user has agreed, with one question for this Mac and another for
the local network. A browser that does not know the questions asks nothing, and the page waits for ever. Each site is
asked once: Allow reaches the program and Block does not, also after a reload. A private window refuses at once.

The program is a second server on this Mac. For the local network it listens on the Mac's own address there, which
Chromium judges like any other device. The page comes from this Mac too, so it says itself that it counts as public
(Content-Security-Policy: treat-as-public-address). The control is the same page without that sentence.
"""

from __future__ import annotations

from collections.abc import Callable
import contextlib
from dataclasses import dataclass
import ipaddress
import json
import re
import subprocess
import time

from browser import Browser, BrowserError
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_prompt_cases, texts
from scenarios.permissions import allow_system_prompt
from scenarios.private_windows import close_window, open_private_window, open_privately
from site_server import ROOT, Handler, Site
from tabs import quit_app, typing_again


GREETING = "The harbour app is here"
PAGE = "/local_program.html"
PUBLIC_PAGE = f"/public{PAGE}"
ANSWER_SECONDS = 8
CATALOG = ROOT / "Sources/BrowserCore/Resources/Panels.xcstrings"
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


class PageHandler(Handler):
    """Serves the pages below /public/ as public ones."""

    def respond(self, body: bytes, content_type: str = "text/plain", headers: dict | None = None) -> None:
        public = {"Content-Security-Policy": "treat-as-public-address"} if self.path.startswith("/public/") else {}
        super().respond(body, content_type, {**public, **(headers or {})})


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


def said(text: str, language: str) -> str:
    """The app's own text in this language."""
    entry = json.loads(CATALOG.read_text(encoding="utf-8"))["strings"][text]
    return entry["localizations"][language]["stringUnit"]["value"] if language != "en" else text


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
    """What the page learned, and whether the program heard from it."""
    answer = case.site.wait(page, "answer", since=since, timeout=ANSWER_SECONDS)
    return {"answer": answer and answer["data"], "reached": asked(program, page, since)}


def is_right(found: dict, allowed: bool) -> bool:
    """With Allow the page gets the greeting. Otherwise it gets an error, and the program hears nothing."""
    answer = found["answer"] or {}
    if allowed:
        return found["reached"] and answer.get("text") == GREETING
    return not found["reached"] and bool(answer.get("error"))


def answer_question(case: PromptCase, kind: Kind, program: Site, origin: str, language: str, button: str) -> None:
    """Asks from one site, answers, and asks again after a reload."""
    allowed, label = button == "Allow", f"{kind.name}, {button}"
    page = f"{kind.name}-{button.lower()}"
    case.open(origin + address_of(PUBLIC_PAGE, page, program), page)
    started = case.click_page(page, "ask")
    sheet = case.expect_sheet(label, said("Allow %@?", language).replace("%@", said(kind.title, language)))
    purpose = said("This site wants to %@.", language).replace("%@", said(kind.purpose, language))
    case.check(f"{label}: the question says what the site wants", case.names(sheet, purpose), texts(sheet))
    case.check(f"{label}: the question names the site", case.names(sheet, origin), texts(sheet))
    case.check(f"{label}: nothing is reached before the answer", not asked(program, page, started))
    case.press(said(button, language))
    case.check(f"{label}: the question closes", case.gone())
    if allowed and kind == LOCAL_NETWORK and (prompt := allow_system_prompt(case, label)):
        case.save(f"{label}-macos-question.json", prompt)
        started = case.click_page(page, "ask")  # The first try can end while macOS asks.
    found = outcome(case, program, page, started)
    case.shoot(f"{label}-answered")
    case.check(f"{label}: the page {'reaches the program' if allowed else 'gets an error'}",
               is_right(found, allowed), found)

    started = time.monotonic()
    case.desktop.key("r", "cmd")
    if not case.site.wait(page, "load", since=started, timeout=10):
        raise BrowserError(f"{page} did not reload")
    time.sleep(1)
    started = case.click_page(page, "ask")
    case.check(f"{label}: the site is asked only once", case.no_sheet())
    found = outcome(case, program, page, started)
    case.shoot(f"{label}-again")
    case.check(f"{label}: the answer still counts after a reload", is_right(found, allowed), found)


def questions(kind: Kind, language: str, programs: Programs) -> Callable[[PromptCase], None]:
    """One site is allowed and the other is blocked, so the second question shows that each site is asked."""
    def action(case: PromptCase) -> None:
        if kind not in programs:
            case.not_tested("the question appears", NO_ADDRESS)
            return
        start_in(case, language)
        answer_question(case, kind, programs[kind], case.site.origin, language, "Allow")
        answer_question(case, kind, programs[kind], case.site.other_origin, language, "Block")
    return action


def separate_questions(programs: Programs) -> Callable[[PromptCase], None]:
    """Allow for this Mac says nothing about the local network."""
    def action(case: PromptCase) -> None:
        if LOCAL_NETWORK not in programs:
            case.not_tested("the same site is asked for the local network as well", NO_ADDRESS)
            return
        case.browser.start_clean()
        for kind in (THIS_MAC, LOCAL_NETWORK):
            case.open(case.site.origin + address_of(PUBLIC_PAGE, kind.name, programs[kind]), kind.name)
            case.click_page(kind.name, "ask")
            sheet = case.wait_sheet(kind.title)
            case.shoot(kind.name)
            if not case.check(f"the site is asked for {kind.name}", sheet):
                return
            case.press("Allow")
            case.gone()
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
    for kind, program in programs.items():
        page = f"private-{kind.name}"
        open_privately(case, address_of(PUBLIC_PAGE, page, program), page)
        started = case.click_page(page, "ask")
        case.check(f"{kind.name}: a private window asks nothing", case.no_sheet())
        found = outcome(case, program, page, started)
        case.look(page)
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
    browser.site.RequestHandlerClass = PageHandler
    try:
        with running_programs() as programs:
            run_prompt_cases(browser, evidence, {
                "page from this Mac": local_page(programs),
                **{f"{kind.name} in {name}": questions(kind, language, programs)
                   for name, language in LANGUAGES.items() for kind in (THIS_MAC, LOCAL_NETWORK)},
                "two questions for one site": separate_questions(programs),
                "private window": private_window(programs)})
    finally:
        browser.site.RequestHandlerClass = Handler
