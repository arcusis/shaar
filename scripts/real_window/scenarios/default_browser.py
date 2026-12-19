# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Makes Shaar the default browser through its Settings and the macOS question, then opens links that
name no app."""

from __future__ import annotations

import plistlib
import subprocess
import time

from browser import Browser, BrowserError
from desktop import DesktopError, center, wait_until, walk
from evidence import Evidence
from scenarios.links import LinkCase, quit_app


CASE = "default browser"
TEXT_EDIT = "com.apple.TextEdit"


class DefaultCase(LinkCase):
    def question(self) -> tuple[dict, list[dict]] | None:
        """The macOS window that asks about the default browser, with its controls."""
        for window in self.desktop.windows():
            if window["owner"] in ("CoreServicesUIAgent", "UserNotificationCenter"):
                nodes = list(walk(self.desktop.tree(window["pid"])))
                if any(node.get("role") == "AXButton" and "frame" in node and node.get("title") for node in nodes):
                    return window, nodes
        return None

    def answer(self, start: str) -> list[str]:
        """Answers every question with the button whose title starts like this. Returns the texts."""
        seen: list[str] = []
        while len(seen) < 5 and wait_until(self.question, 8 if not seen else 4):
            window, nodes = self.question()
            self.shoot(f"macOS question {len(seen) + 1}")
            seen.append(" ".join(node["value"] for node in nodes
                                 if node.get("role") == "AXStaticText" and node.get("value")))
            buttons = {node["title"]: node for node in nodes if node.get("role") == "AXButton" and node.get("title")}
            button = next((node for title, node in buttons.items() if title.startswith(start)), None)
            if not button:
                raise BrowserError(f"The macOS question has the buttons {list(buttons)}")
            self.desktop.click(*center(button["frame"]))
            wait_until(lambda: not self.question() or self.question()[0]["id"] != window["id"], 5)
        return seen

    def handlers(self) -> list[str]:
        return [self.desktop.call("default-app", f"{scheme}://example.com/")["bundle"] for scheme in ("http", "https")]

    def open_settings(self) -> None:
        self.press("cmd+,")
        if not wait_until(lambda: self.view().shows("Make Default"), 8):
            raise BrowserError("Settings does not show Make Default")
        time.sleep(0.5)

    def status(self) -> list[str]:
        words = self.view().words()
        return sorted(words & {"Default", "Not default", "Could not set the default browser."})


def refuse(case: DefaultCase, own: str) -> None:
    before = case.handlers()
    case.check("another browser is the default at first", own not in before, before)
    case.open_settings()
    case.shoot("settings before")
    case.check("Settings says Not default", case.status() == ["Not default"], case.status())
    case.browser.click_control("Make Default")
    asked = case.answer("Keep")
    time.sleep(1.5)
    case.shoot("refused")
    case.check("macOS asks, and a refusal changes nothing", bool(asked) and case.handlers() == before,
               {"questions": asked, "default": case.handlers()})
    case.check("Settings still says Not default", "Not default" in case.status(), case.status())
    case.press("cmd+w")  # A new Settings window shows no message from this refusal.
    wait_until(lambda: not case.view().titled("Settings"), 5)


def accept(case: DefaultCase, own: str) -> None:
    quit_app(case)
    case.browser.launch()
    case.wait_for_app()
    wait_until(lambda: case.view().windows, 20)
    time.sleep(2)
    case.open_settings()
    case.check("Settings shows no error before the next try", case.status() == ["Not default"], case.status())
    case.browser.click_control("Make Default")
    asked = case.answer("Use")
    done = wait_until(lambda: case.handlers() == [own, own], 10)
    time.sleep(1)
    case.shoot("accepted")
    case.check("after the macOS question Shaar opens http and https", bool(done), case.handlers())
    case.check("macOS asks once", len(asked) == 1, asked)
    case.check("Settings says Default without an error", case.status() == ["Default"], case.status())
    button = case.view().node("Make Default")
    case.check("Make Default is off afterwards", bool(button) and button.get("enabled") is False, button)
    case.press("cmd+w")


def open_by_system(case: DefaultCase) -> None:
    subprocess.run(["open", case.url("system-link")], check=True)
    case.check_link("system-link")
    case.browser.click_control("Open in Space")
    time.sleep(1.5)


def click_in_text_edit(case: DefaultCase) -> None:
    """A real click on a link in another app's window."""
    link = case.url("clicked-link")
    path = case.files / "link.rtf"
    path.write_text(r'{\rtf1\ansi\fs72 {\field{\*\fldinst{HYPERLINK "' + link + r'"}}{\fldrslt Click this link}}\par}')
    subprocess.run(["open", "-b", TEXT_EDIT, path], check=True)

    def found() -> dict | None:
        pid = (case.desktop.call("pid", TEXT_EDIT) or [0])[0]
        nodes = walk(case.desktop.tree(pid)) if pid else []
        return next((node for node in nodes if node.get("role") == "AXLink" and "frame" in node), None)

    target = wait_until(found, 15)
    time.sleep(1)
    case.shoot("link in TextEdit")
    if not target:
        case.evidence.not_tested(CASE, "a click on a link in TextEdit", "TextEdit shows no link to click")
        return
    case.desktop.click(*center(target["frame"]))
    case.check_link("clicked-link")


def open_files(case: DefaultCase, own: str) -> None:
    path = case.files / "system.webloc"
    path.write_bytes(plistlib.dumps({"URL": case.url("system-link-file")}))
    subprocess.run(["open", path], check=True)
    time.sleep(1)
    case.check_link("system-link-file", minis=max(case.view().titled("Mini window"), 0))
    document = case.document("System document")
    handler = case.desktop.call("default-app", document.as_uri())["bundle"]
    if handler == own:
        count = len(case.view().tabs)
        subprocess.run(["open", document], check=True)
        case.check_document("System document", tabs=count + 1)
    else:
        case.evidence.not_tested(CASE, "an .html document opened by the system", f"macOS opens it with {handler}")


def start_by_system(case: DefaultCase) -> None:
    quit_app(case)
    subprocess.run(["open", case.url("system-start")], check=True)
    case.wait_for_app()
    case.check_link("system-start")


def run(browser: Browser, evidence: Evidence) -> None:
    case = DefaultCase(browser, evidence, CASE)
    own = browser.info["CFBundleIdentifier"]
    case.open_tab("main")
    for name, part in {
        "refusing": lambda: refuse(case, own), "accepting": lambda: accept(case, own),
        "a link from the system": lambda: open_by_system(case),
        "a link in TextEdit": lambda: click_in_text_edit(case),
        "files from the system": lambda: open_files(case, own),
        "a link that starts the app": lambda: start_by_system(case),
    }.items():
        try:
            part()
        except (BrowserError, DesktopError) as error:
            case.shoot(f"{name} stopped")
            case.check(f"{name} runs to its end", False, str(error))
        case.dismiss_alert()
