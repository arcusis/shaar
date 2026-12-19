# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Links and documents handed over by another app, with Shaar running and not running, and the Mini
window that shows them."""

from __future__ import annotations

from pathlib import Path
import plistlib
import subprocess
import tempfile
import time

from browser import Browser, BrowserError
from desktop import DesktopError, center, wait_until
from evidence import Evidence
from scenarios.shortcuts import Bench, PAGE
from view import View, changes


DOCUMENT_COLOUR = (16, 160, 96)
DOCUMENT = """<!DOCTYPE html><html lang="en"><meta charset="utf-8"><title>{title}</title>
<body style="margin:0;background:rgb(16,160,96);font:24px system-ui"><h1>{title}</h1></body></html>"""


class LinkCase(Bench):
    def __init__(self, browser: Browser, evidence: Evidence, case: str):
        super().__init__(browser, evidence, case, PAGE)
        self.files = Path(tempfile.mkdtemp())

    def check(self, name: str, passed: bool, detail: object = "") -> bool:
        return self.evidence.check(self.case, name, passed, detail)

    def url(self, page: str) -> str:
        return f"{self.site.origin}/keys.html?name={page}"

    def hand_over(self, *items: object) -> None:
        """What another app does: Launch Services sends Shaar an open-URL or open-document event."""
        subprocess.run(["open", "-a", self.browser.app, *map(str, items)], check=True)

    def document(self, title: str, file_name: str = "") -> Path:
        path = self.files / (file_name or f"{title}.html")
        path.write_text(DOCUMENT.format(title=title), encoding="utf-8")
        return path

    def start(self) -> None:
        """A new profile with one open page."""
        self.stop_app()
        self.browser.reset_profile()
        self.browser.launch()
        self.browser.skip_first_run()
        self.open_tab("main")

    def wait_for_app(self) -> None:
        self.browser.pid = wait_until(self.browser.running, 30)
        if not self.browser.pid:
            raise BrowserError("The app did not start")

    def drawn(self, page: str) -> bool:
        """Whether the page really has the pixels of its own background on screen."""
        view = self.view()
        if page not in view.visible or not view.windows:
            return False
        origin = self.browser.origin(page, center(view.windows[0]["frame"]))
        if not origin:
            return False
        image = self.evidence.path(self.case, f"drawn {page}.png")
        self.desktop.screenshot(image)
        state = view.pages[page]
        corner = (origin[0] + state["innerWidth"] - 30, origin[1] + state["innerHeight"] - 30)
        return all(abs(got - want) <= 12 for got, want in zip(self.desktop.pixels(image, [corner])[0], (223, 230, 238)))

    def check_link(self, page: str, minis: int = 1) -> None:
        loaded = wait_until(lambda: page in self.view().visible, 15)
        time.sleep(2)
        view = self.view()
        self.shoot(page)
        self.evidence.save(self.case, f"{page}.json", {"windows": view.windows, "tabs": view.tabs, "visible": view.visible})
        self.check(f"{page}: the page is loaded once", self.loads(page) == 1, self.loads(page))
        self.check(f"{page}: the page is on screen", bool(loaded) and self.drawn(page), view.visible)
        self.check(f"{page}: Mini windows open", view.titled("Mini window") == minis, view.titled("Mini window"))
        self.check(f"{page}: the new window is in front", bool(view.windows) and
                   (view.windows[0]["title"] == "Mini window") == bool(minis), [item["title"] for item in view.windows])
        front = self.desktop.session()["frontmostPID"]
        self.check(f"{page}: Shaar is the active app", front == self.browser.pid, [front, self.browser.pid])

    def check_document(self, title: str, tabs: int) -> None:
        wait_until(lambda: title in self.view().tabs, 10)
        time.sleep(2)
        self.shoot(f"document {tabs}")
        alert = self.dismiss_alert()
        self.check(f"{title}: no error appears", not alert, alert)
        view = self.view()
        self.check(f"{title}: opens one tab", view.tabs.count(title) == 1 and len(view.tabs) == tabs, view.tabs)
        image = self.evidence.path(self.case, "document.png")
        self.desktop.screenshot(image)
        colour = self.desktop.pixels(image, [center(view.windows[0]["frame"])])[0] if view.windows else []
        self.check(f"{title}: the document is drawn", len(colour) == 3 and
                   all(abs(got - want) <= 12 for got, want in zip(colour, DOCUMENT_COLOUR)), colour)
        front = self.desktop.session()["frontmostPID"]
        self.check(f"{title}: Shaar is the active app", front == self.browser.pid, [front, self.browser.pid])


def while_running(case: LinkCase) -> None:
    case.hand_over(case.url("link"))
    case.check_link("link")
    case.check("link: the page behind keeps its tab", case.view().tabs == ["main"], case.view().tabs)
    case.focus_page("link")
    case.desktop.type("typed")
    time.sleep(0.5)
    case.check("link: the Mini window takes typing", case.state("link").get("field") == "typed",
               case.state("link").get("field"))
    case.browser.click_control("Open in Space")
    moved = wait_until(lambda: "link" in case.view().tabs and not case.view().titled("Mini window"), 10)
    time.sleep(1)
    view = case.view()
    case.shoot("opened in space")
    case.check("link: Open in Space moves the page into a tab", bool(moved) and view.visible == ["link"]
               and view.tabs == ["main", "link"], {"tabs": view.tabs, "visible": view.visible})


def several_links(case: LinkCase) -> None:
    case.hand_over(case.url("first"), case.url("second"))
    wait_until(lambda: case.view().titled("Mini window") == 2, 15)
    time.sleep(2)
    case.shoot("two links")
    view = case.view()
    case.check("two links at once: two Mini windows", view.titled("Mini window") == 2, view.titled("Mini window"))
    case.check("two links at once: each is loaded once", [case.loads("first"), case.loads("second")] == [1, 1],
               [case.loads("first"), case.loads("second")])


def own_mini_window(case: LinkCase) -> None:
    case.press("cmd+alt+n")
    if not wait_until(lambda: case.view().titled("Mini window"), 8):
        raise BrowserError("No Mini window")
    time.sleep(0.5)
    case.browser.click_control("Enter address")
    case.desktop.type(case.url("typed-address"))
    case.press("return")
    case.check_link("typed-address")
    frame = next(item["frame"] for item in case.view().windows if item["title"] == "Mini window")
    case.close_window(frame)
    wait_until(lambda: not case.view().titled("Mini window"), 5)
    case.check("typed-address: the red button closes the Mini window", not case.view().titled("Mini window"))
    wait_until(lambda: "typed-address" not in case.view().pages, 30)
    case.check("typed-address: the page of the closed window ends", "typed-address" not in case.view().pages,
               {"after 30 seconds it still reports": case.state("typed-address").get("hidden", "nothing"),
                "tabs": case.view().tabs})
    case.shoot("Mini window closed")


def while_hidden(case: LinkCase) -> None:
    case.press("cmd+h")
    if not wait_until(lambda: not case.view().windows, 5):
        raise BrowserError("The app did not hide")
    case.hand_over(case.url("link-hidden"))
    case.check_link("link-hidden")


def without_windows(case: LinkCase) -> None:
    case.press("cmd+shift+w")
    if not wait_until(lambda: not case.view().windows, 5):
        raise BrowserError("The window did not close")
    case.hand_over(case.url("link-no-window"))
    case.check_link("link-no-window")


def in_main_window(case: LinkCase) -> None:
    """The setting "Links from other apps open in", changed by mouse."""
    case.press("cmd+,")
    label = "Links from other apps open in"
    if not wait_until(lambda: case.view().titled("Settings"), 8):
        raise BrowserError("Settings did not open")
    popup = next((node for node in case.view().nodes if node.get("role") == "AXPopUpButton"
                  and node.get("value") == "Mini window"), None)
    case.shoot("setting before")
    if not popup:
        raise BrowserError(f"No menu for {label!r}")
    case.desktop.click(*center(popup["frame"]))
    time.sleep(0.6)
    case.shoot("setting menu")
    case.browser.click_control("Main window")
    time.sleep(0.5)
    case.press("cmd+w")
    time.sleep(0.5)
    case.hand_over(case.url("link-main"))
    case.check_link("link-main", minis=0)
    case.check("link-main: the page is a new tab", case.view().tabs == ["main", "link-main"], case.view().tabs)


def documents(case: LinkCase) -> None:
    case.hand_over(case.document("Opened document"))
    case.check_document("Opened document", tabs=2)
    hebrew = "מסמך עברי"
    case.hand_over(case.document(hebrew, f"{hebrew} 100% #1.html"))
    case.check_document(hebrew, tabs=3)


def link_file(case: LinkCase) -> None:
    """A .webloc file, which a link becomes when it is dragged to the desktop. Shaar says it opens them."""
    path = case.files / "link.webloc"
    path.write_bytes(plistlib.dumps({"URL": case.url("link-file")}))
    case.hand_over(path)
    case.check_link("link-file", minis=case.view().titled("Mini window"))


def link_starts_app(case: LinkCase) -> None:
    quit_app(case)
    case.hand_over(case.url("link-start"))
    case.wait_for_app()
    case.check_link("link-start")
    view = case.view()
    case.check("link-start: the window from before is restored too", "main" in view.tabs, view.tabs)


def document_starts_app(case: LinkCase) -> None:
    path = case.document("Document that starts Shaar")
    quit_app(case)
    case.hand_over(path)
    case.wait_for_app()
    case.check_document("Document that starts Shaar", tabs=2)


def link_on_first_run(case: LinkCase) -> None:
    """Shaar was never started, and a link starts it."""
    quit_app(case)
    case.browser.reset_profile()
    case.hand_over(case.url("link-first-run"))
    case.wait_for_app()
    wait_until(case.browser.window, 30)
    time.sleep(3)
    case.shoot("first run")
    case.browser.skip_first_run()
    case.check_link("link-first-run")


def quit_app(case: LinkCase) -> None:
    time.sleep(1.5)
    case.stop_app()
    case.site.reports.clear()


def control(case: LinkCase) -> None:
    """The same observations for a link that nobody opened."""
    view = case.view()
    case.check("control: a page that was not opened is not found",
               not case.loads("never") and "never" not in view.visible and not case.drawn("never")
               and not view.titled("Mini window"), view.visible)


CASES = {
    "links while running": while_running,
    "links, several": several_links,
    "links, own Mini window": own_mini_window,
    "links while hidden": while_hidden,
    "links without a window": without_windows,
    "links into the main window": in_main_window,
    "documents while running": documents,
    "link file": link_file,
    "link starts the app": link_starts_app,
    "document starts the app": document_starts_app,
    "link on first run": link_on_first_run,
    "links control": control,
}


def run(browser: Browser, evidence: Evidence) -> None:
    for name, action in CASES.items():
        case = LinkCase(browser, evidence, name)
        try:
            case.start()
            action(case)
        except (BrowserError, DesktopError) as error:
            case.shoot("stopped")
            evidence.check(name, "the case runs to its end", False, str(error))
        case.dismiss_alert()
        browser.site.reports.clear()
