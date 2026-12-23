# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Alert, confirm, prompt, the leave-page question and HTTP sign-in, answered with real clicks and keys.

A local file with unsaved text has no site name, but it asks as well. A page that stays unasked could not be closed,
and the app could not quit, so that case goes on to Command-Q also when no question comes.

The other prompt scenarios use PromptCase from here.
"""

from __future__ import annotations

import base64
from collections.abc import Callable
from pathlib import Path
import time
from urllib.parse import quote

from browser import Browser, BrowserError
from desktop import PROMPT_OWNERS, center, remove, same_frame, wait_until, walk, without_isolates
from evidence import Evidence
from scenarios.file_tab_relaunch import open_file
from site_server import PAGES, Handler, listed
from steps import Case, run_cases


QUIET_SECONDS = 3
REALM = "Real window test"
USER, PASSWORD = "tester", "loopback-only"
QUESTION = "Leave this page?"
FILE = Path.home() / "Shaar unsaved page" / "draft.html"
SIGN_IN_FOLDERS = ("protected", "refused")
REFUSED = ("<!DOCTYPE html><title>Sign-in refused</title><h1>401: sign-in is needed</h1>"
           '<script src="/report.js"></script>').encode()


def texts(node: dict) -> list[str]:
    return [item[key] for item in walk(node) for key in ("title", "label", "value") if item.get(key)]


class PromptCase(Case):
    """One prompt that a page opens, and the sheet in which the app shows it."""

    def begin(self) -> None:
        """Nothing. A question of macOS can belong to the case."""

    def recover(self) -> None:
        """A sheet left open would swallow the next case's input."""
        self.refuse_system_prompts()
        super().recover()

    def end(self) -> None:
        self.refuse_system_prompts()
        self.save("page-events.json", [item for item in self.site.reports
                                       if item["event"] not in ("mousemove", "state", "permissions")])
        self.site.reports.clear()

    def open(self, url: str, page: str) -> None:
        """Opens a test page with Command-T. When the typed address is lost, the case says so and goes on."""
        started = time.monotonic()
        self.browser.enter_address(url, verify=False)
        loaded = self.site.wait(page, "load", since=started, timeout=12)
        field = None if loaded else self.browser.element("command-search")
        lost = field and not field.get("value")
        self.judge_typing(url, not lost)
        if lost:
            self.shoot("address-lost")
            self.desktop.key("escape")
            self.browser.give_keyboard_back()
            self.browser.enter_address(url)
            loaded = self.site.wait(page, "load", since=started, timeout=12)
        if not loaded:
            raise BrowserError(f"{page} did not load")
        time.sleep(1)

    def judge_typing(self, url: str, arrived: bool) -> None:
        self.check("Command-T: the typed address is not lost", arrived)

    def sheet(self) -> dict | None:
        return self.desktop.sheet(self.browser.pid)

    def wait_sheet(self, text: str, timeout: float = 8) -> dict | None:
        """The sheet once it shows this text, and only if its window is really on screen."""
        def shown():
            sheet = self.sheet()
            if not sheet or not self.names(sheet, text):
                return None
            drawn = any(same_frame(item["frame"], sheet["frame"]) for item in self.browser.windows())
            return sheet if drawn else None
        sheet = wait_until(shown, timeout)
        if sheet:
            time.sleep(0.5)  # The sheet slides in; a click during the slide misses.
        return sheet and self.sheet()

    def expect_sheet(self, name: str, text: str) -> dict:
        sheet = self.wait_sheet(text)
        self.shoot(name)
        present = self.sheet()
        self.check(f"{name}: the sheet is on screen with its text", sheet, texts(present) if present else "no sheet")
        if not sheet:
            raise BrowserError(f"No sheet shows {text!r}")
        time.sleep(0.6)  # The sheet takes no yes in its first half second.
        return sheet

    @staticmethod
    def names(sheet: dict, text: str) -> bool:
        return any(text in without_isolates(item) for item in texts(sheet))

    def click_page(self, page: str, name: str) -> float:
        """A real click that the page confirms. A click that lands beside its target is made again."""
        for _ in range(3):
            started = self.browser.click_page(page, name)
            pressed = self.site.wait(page, "mousedown", since=started, timeout=3)
            if pressed and pressed["data"]["target"] == name:
                return started
        raise BrowserError(f"No click reached {name!r}: {pressed and pressed['data']}")

    def refuse_system_prompts(self) -> None:
        """macOS asks for Bluetooth and more on its own. Such a prompt would take the next keys.

        A prompt behind the app's window is left alone: a click on it would land in the app.
        """
        for _ in range(3):
            windows = self.desktop.windows()
            front = next((item for item in windows if item["layer"] == 0 or item["owner"] in PROMPT_OWNERS), None)
            if not front or front["owner"] not in PROMPT_OWNERS:
                return
            asked = self.desktop.dismiss_system_prompt()
            if asked is None:
                return
            print(f"      note  {self.name}: refused a macOS prompt: {asked}", flush=True)

    def no_sheet(self, seconds: float = QUIET_SECONDS) -> bool:
        """Whether no sheet appears at all during this time."""
        return not wait_until(self.sheet, seconds, 0.3)

    def press(self, title: str) -> float:
        """A real click on the sheet's button or row with this title."""
        sheet = self.sheet() or {}
        keys = ("title", "label", "value", "identifier")
        node = next((item for item in walk(sheet) if "frame" in item
                     and title in (without_isolates(str(item.get(key) or "")) for key in keys)), None)
        if not node:
            raise BrowserError(f"The sheet has no {title!r}: {texts(sheet)}")
        started = time.monotonic()
        self.desktop.click(*center(node["frame"]))
        return started

    def gone(self, timeout: float = 5) -> bool:
        return bool(wait_until(lambda: not self.sheet(), timeout))


def keyboard_reaches(case: PromptCase, page: str) -> bool:
    """Whether a typed key arrives in the page."""
    started = time.monotonic()
    case.desktop.type("k")
    return bool(case.site.wait(page, "keydown", since=started, timeout=2))


def run_prompt_cases(browser: Browser, evidence: Evidence, cases: dict[str, Callable[[PromptCase], None]]) -> None:
    run_cases(browser, evidence, cases, PromptCase)


# JavaScript dialogs

def answer(case: PromptCase, since: float, timeout: float = 5) -> dict | None:
    found = case.site.wait(case.name, "answer", since=since, timeout=timeout)
    return found and found["data"]


def dialog(case: PromptCase, kind: str, label: str, text: str, respond: Callable[[], object],
           expected: object) -> None:
    started = case.click_page(case.name, kind)
    sheet = case.expect_sheet(label, text)
    case.check(f"{label}: the sheet names the site", case.names(sheet, case.site.origin), texts(sheet))
    case.check(f"{label}: the page waits for the answer", not answer(case, started, 1))
    respond()
    given = answer(case, started)
    case.check(f"{label}: the page gets the answer", given and given["answer"] == expected,
               {"expected": expected, "got": given and given["answer"]})
    case.check(f"{label}: the sheet closes", case.gone())


def open_dialogs_page(case: PromptCase) -> None:
    """Every case names its page after itself, because the tabs of earlier cases stay open."""
    case.open(f"{case.site.origin}/dialogs.html?name={quote(case.name)}", case.name)


def alert_case(case: PromptCase) -> None:
    open_dialogs_page(case)
    dialog(case, "alert", "click OK", "The alert text", lambda: case.press("OK"), "undefined")
    dialog(case, "alert", "press Return", "The alert text", lambda: case.desktop.key("return"), "undefined")
    case.shoot("answered")


def confirm_case(case: PromptCase) -> None:
    open_dialogs_page(case)
    question = "The confirm question"
    dialog(case, "confirm", "click OK", question, lambda: case.press("OK"), True)
    dialog(case, "confirm", "click Cancel", question, lambda: case.press("Cancel"), False)
    dialog(case, "confirm", "press Escape", question, lambda: case.desktop.key("escape"), False)
    case.shoot("answered")


def prompt_case(case: PromptCase) -> None:
    open_dialogs_page(case)
    question = "The prompt question"

    def type_and(finish: Callable[[], object]) -> None:
        case.desktop.type("typed answer")
        time.sleep(0.5)
        case.shoot("typed")
        finish()

    dialog(case, "prompt", "keep the suggestion", question, lambda: case.press("OK"), "suggested")
    dialog(case, "prompt", "type over the suggestion", question, lambda: type_and(lambda: case.press("OK")),
           "typed answer")
    dialog(case, "prompt", "click Cancel", question, lambda: type_and(lambda: case.press("Cancel")), None)
    case.shoot("answered")


def typed_address_arrives(case: PromptCase) -> dict | None:
    """Command-T, then text. Returns what has the keyboard when the text misses the address field."""
    case.desktop.key("t", "cmd")
    if not wait_until(lambda: case.browser.element("command-search"), 10):
        raise BrowserError("The address field did not open")
    case.desktop.type("typed")
    time.sleep(0.7)
    nodes = list(walk(case.desktop.tree(case.browser.pid)))
    field = next((node for node in nodes if node.get("identifier") == "command-search"), {})
    arrived = "typed" in (field.get("value") or "")
    if not arrived:
        case.shoot("typing-lost")
    if case.browser.element("command-search"):
        case.browser.close_address_field()
    return None if arrived else {"field": field.get("value"),
                                 "keyboard": [node.get("role") for node in nodes if node.get("focused")]}


def typing_case(prepare: Callable[[PromptCase], None]):
    """Whatever closes, Command-T and an address typed right after it must reach the address field."""
    def action(case: PromptCase) -> None:
        lost = []
        for pause in (0, 0.3, 1, 3):
            open_dialogs_page(case)
            prepare(case)
            time.sleep(pause)
            miss = typed_address_arrives(case)
            if miss:
                lost.append({"seconds in between": pause, **miss})
        case.shoot("last-turn")
        case.check("the typed address arrives every time", not lost, lost)
    return action


def close_alert(case: PromptCase) -> None:
    case.click_page(case.name, "alert")
    case.expect_sheet("alert", "The alert text")
    case.press("OK")
    case.check("alert: the sheet closes", case.gone())


def leave_draft(key: str) -> Callable[[PromptCase], None]:
    """Types into the page, then leaves it with Command and this key: the sheet's Cancel first, then Leave."""
    def prepare(case: PromptCase) -> None:
        type_draft(case)
        for answer_button in ("Cancel", "Leave"):
            case.desktop.key(key, "cmd")
            case.expect_sheet(answer_button, "Leave this page?")
            case.press(answer_button)
            case.check(f"{answer_button}: the sheet closes", case.gone())
            time.sleep(1)
    return prepare


# Leaving a page

def type_draft(case: PromptCase) -> None:
    started = case.click_page(case.name, "draft")
    time.sleep(0.3)
    case.desktop.type("unsaved")
    written = wait_until(lambda: [item for item in case.site.events(case.name, "draft", since=started)
                                  if item["data"]["value"] == "unsaved"], 5)
    if not written:
        raise BrowserError("The page did not receive the typed text")


def leave(case: PromptCase, action: str, trigger: Callable[[], object], left: Callable[[float], object]) -> None:
    """Tries to leave twice: Cancel must keep the page and its text, Leave must leave."""
    open_dialogs_page(case)
    type_draft(case)
    started = time.monotonic()
    trigger()
    case.expect_sheet(f"{action}, first time", "Leave this page?")
    case.press("Cancel")
    case.check(f"{action}: Cancel closes the sheet", case.gone())
    time.sleep(QUIET_SECONDS)
    case.shoot("stayed")
    case.check(f"{action}: Cancel keeps the page",
               case.site.state(case.name, timeout=3)
               and not case.site.events(case.name, "pagehide", since=started))
    started = time.monotonic()
    trigger()
    case.expect_sheet(f"{action}, second time", "Leave this page?")
    case.press("Leave")
    case.check(f"{action}: Leave leaves", left(started))
    time.sleep(1)
    case.shoot("left")


def reload_case(case: PromptCase) -> None:
    leave(case, "reload", lambda: case.desktop.key("r", "cmd"),
          lambda since: case.site.wait(case.name, "load", since=since, timeout=8))


def close_tab_case(case: PromptCase) -> None:
    leave(case, "close tab", lambda: case.desktop.key("w", "cmd"),
          lambda since: wait_until(lambda: not case.site.state(case.name, timeout=1.5), 8))


def quit_case(case: PromptCase) -> None:
    leave(case, "quit", lambda: case.desktop.key("q", "cmd"),
          lambda since: wait_until(lambda: not case.browser.running(), 20))


def make_local_page(case: PromptCase) -> None:
    """The page with a draft as a file. It still reports to the test site."""
    script = (PAGES / "report.js").read_text(encoding="utf-8").replace("'/report'", f"'{case.site.origin}/report'")
    page = (PAGES / "leave.html").read_text(encoding="utf-8").replace("Unsaved page", case.name)
    remove(FILE.parent)
    FILE.parent.mkdir()
    FILE.write_text(page.replace('<script src="/report.js"></script>', f"<script>{script}</script>"), encoding="utf-8")


def open_draft(case: PromptCase) -> None:
    started = time.monotonic()
    open_file(case.browser, FILE)
    if not case.site.wait(case.name, "load", since=started, timeout=12):
        raise BrowserError("The local file did not load")
    type_draft(case)


def asks_to_leave(case: PromptCase, action: str, key: str) -> bool:
    case.desktop.key(key, "cmd")
    sheet = case.wait_sheet(QUESTION)
    case.look(action)
    if not case.check(f"{action}: the local file asks", sheet, texts(sheet) if sheet else "no sheet"):
        return False
    case.check(f"{action}: the question says what is at stake", case.names(sheet, "may have unsaved changes"))
    time.sleep(0.6)  # The sheet takes no yes in its first half second.
    return True


def local_file_case(case: PromptCase) -> None:
    if not case.browser.running():
        case.browser.launch()
    make_local_page(case)
    open_draft(case)
    if asks_to_leave(case, "close tab", "w"):
        case.press("Cancel")
        time.sleep(QUIET_SECONDS)
        case.check("close tab: Cancel keeps the page", case.site.state(case.name, timeout=3))
        if asks_to_leave(case, "close tab again", "w"):
            case.press("Leave")
            ended = wait_until(lambda: not case.site.state(case.name, timeout=1.5), 8)
            case.check("close tab: Leave closes it", ended)
        open_draft(case)
    if asks_to_leave(case, "quit", "q"):
        case.press("Leave")
    ended = wait_until(lambda: not case.browser.running(), 20)
    case.look("after-quit")
    case.check("Command-Q ends the app", ended)
    remove(FILE.parent)
    if not ended:
        case.browser.start_clean()


# HTTP sign-in

class SignInHandler(Handler):
    """Asks for a name and password below /protected/ and /refused/."""

    attempts: list[tuple[str, str]] = []

    def do_GET(self) -> None:
        folder = listed(self.path.split("/")[1], SIGN_IN_FOLDERS)
        if not folder:
            return super().do_GET()
        scheme, _, token = self.headers.get("Authorization", "").partition(" ")
        given = base64.b64decode(token).decode() if scheme == "Basic" else ""
        self.attempts.append((folder, given))
        if given == f"{USER}:{PASSWORD}":
            return super().do_GET()
        self.send_response(401)
        for name, value in {"WWW-Authenticate": f'Basic realm="{REALM} {folder}"',
                            "Content-Type": "text/html; charset=utf-8", "Content-Length": str(len(REFUSED)),
                            "Cache-Control": "no-store"}.items():
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(REFUSED)


def sign_in_case(case: PromptCase) -> None:
    SignInHandler.attempts.clear()
    started = time.monotonic()
    case.browser.enter_address(case.site.origin + "/protected/plain.html?name=protected")
    sheet = case.expect_sheet("sign in", "Sign in to")
    case.check("the sheet names the server and its realm",
               case.names(sheet, f"{REALM} protected") and case.names(sheet, "127.0.0.1"), texts(sheet))
    case.press("http-auth-username")
    case.desktop.type(USER)
    case.press("http-auth-password")
    case.desktop.type("wrong")
    case.shoot("wrong-password-typed")
    case.press("Sign In")
    asked_again = wait_until(lambda: ("protected", f"{USER}:wrong") in SignInHandler.attempts, 5)
    case.check("the server receives the typed name and password", asked_again, SignInHandler.attempts)
    time.sleep(1.5)
    case.expect_sheet("wrong password asks again", "Sign in to")
    case.check("the page stays closed with a wrong password", not case.site.events("protected", "load", since=started))
    # This time by keyboard alone, as most people sign in.
    case.desktop.type(USER)
    case.desktop.key("tab")
    case.desktop.type(PASSWORD)
    case.shoot("right-password-typed")
    case.desktop.key("return")
    loaded = case.site.wait("protected", "load", since=started, timeout=8)
    time.sleep(1)
    case.shoot("signed-in")
    case.check("typing without a click signs in and the page loads", loaded,
               [item[1].replace(PASSWORD, "right password") for item in SignInHandler.attempts])
    if not loaded:
        raise BrowserError("The protected page did not load")
    started = time.monotonic()
    case.desktop.key("r", "cmd")
    again = case.site.wait("protected", "load", since=started, timeout=8)
    case.check("a reload does not ask again", again and case.no_sheet())


def cancel_sign_in_case(case: PromptCase) -> None:
    started = time.monotonic()
    case.browser.enter_address(case.site.origin + "/refused/plain.html?name=refused")
    case.expect_sheet("sign in", "Sign in to")
    case.press("Cancel")
    case.check("Cancel closes the sheet", case.gone())
    body = case.site.wait("refused", "load", since=started, timeout=8)
    time.sleep(1)
    case.shoot("cancelled")
    case.check("the server's 401 page is shown after Cancel", body)
    case.check("no second sheet follows", case.no_sheet())
    case.browser.open("/plain.html?name=afterwards", "afterwards")
    case.check("other pages still open", True)


def run(browser: Browser, evidence: Evidence) -> None:
    # Set before the first page opens, so every connection gets this handler.
    browser.site.RequestHandlerClass = SignInHandler
    try:
        run_prompt_cases(browser, evidence, {
            "alert": alert_case,
            "confirm": confirm_case,
            "prompt": prompt_case,
            "typing after an alert": typing_case(close_alert),
            "typing after closing a tab": typing_case(leave_draft("w")),
            "typing after a reload": typing_case(leave_draft("r")),
            "HTTP sign-in": sign_in_case,
            "HTTP sign-in cancelled": cancel_sign_in_case,
            "leave page by reload": reload_case,
            "leave page by closing the tab": close_tab_case,
            "leave page by quitting": quit_case,
            "leave a local file": local_file_case,
        })
    finally:
        browser.site.RequestHandlerClass = Handler
