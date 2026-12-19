# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The certificate warning, and H.264 and AAC playback."""

from __future__ import annotations

from pathlib import Path
import ssl
import subprocess
import tempfile
import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from site_server import Site
from steps import Case, run_cases, wait_for_control


class SecureSite(Site):
    """The test site over HTTPS, with a certificate that nobody trusts."""

    def __init__(self, directory: Path):
        super().__init__()
        key, certificate = directory / "key.pem", directory / "certificate.pem"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "30", "-subj",
                        "/CN=localhost", "-keyout", key, "-out", certificate], check=True, capture_output=True)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(certificate, key)
        # The handshake belongs to the connection's own thread, so one idle client cannot block the rest.
        self.socket = context.wrap_socket(self.socket, server_side=True, do_handshake_on_connect=False)

    @property
    def origin(self) -> str:
        return f"https://localhost:{self.server_port}"


WARNING = "Your connection is not private"
REFUSED = "/windows.html?name=secure"
SAFE_COLOUR = (224, 96, 16)
PROCEEDED_COLOUR = (223, 230, 238)
GREEN, MAGENTA = (40, 160, 90), (200, 50, 180)


def near(got: list[int], wanted: tuple[int, int, int], tolerance: int = 30) -> bool:
    return all(abs(first - second) <= tolerance for first, second in zip(got, wanted))


def middle(case: Case, name: str) -> list[int]:
    return case.desktop.pixels(case.shoot(name), [center(case.browser.window()["frame"])])[0]


def visit(case: Case, secure: SecureSite, shortcut: str) -> None:
    """Goes to the untrusted site and waits for the warning."""
    case.browser.enter_address(secure.origin + REFUSED, shortcut)
    wait_for_control(case, WARNING)
    time.sleep(1)


def check_safe_page(case: Case, name: str) -> None:
    time.sleep(2)
    case.check(name, near(middle(case, "safe"), SAFE_COLOUR) and not case.browser.element(WARNING))


def shown_address(case: Case) -> str:
    return next(iter(case.browser.elements("browser.chrome.address")), {}).get("label", "")


def warning(case: Case) -> None:
    with tempfile.TemporaryDirectory() as directory:
        secure = SecureSite(Path(directory))
        case.browser.open("/plain.html?name=safe", "safe")
        case.check("control: a page without a problem has no warning", not case.browser.element(WARNING))
        visit(case, secure, "l")
        case.look("warning")
        case.check("the warning covers the page, which is not loaded", not secure.events("secure"))
        case.check("control: the address names the page behind the warning", REFUSED in shown_address(case))
        case.browser.click_control("Back to safety")
        check_safe_page(case, "Back to safety returns to the page before")
        visit(case, secure, "l")
        case.browser.click_control("browser.chrome.back")
        check_safe_page(case, "the Back button returns to the page before")

        visit(case, secure, "t")
        case.browser.click_control("Back to safety")
        time.sleep(3)
        case.look("new-tab-left")
        case.check("Back to safety leaves the warning in a new tab", not case.browser.element(WARNING))
        address = shown_address(case)
        case.check("the address no longer names the refused page",
                   bool(address) and REFUSED not in address and "chrome://" not in address.lower(), address)
        case.check("the untrusted page was never loaded", not secure.events("secure"))

        visit(case, secure, "t")
        case.browser.click_control("Advanced")
        time.sleep(1)
        case.look("advanced")
        case.browser.click_control("Proceed to localhost (unsafe)")
        loaded = bool(secure.wait("secure", "load", timeout=10))
        time.sleep(1)
        proceeded_shot = case.look("proceeded")
        frame = case.browser.window()["frame"]
        pixel = case.desktop.pixels(proceeded_shot, [(frame["x"] + frame["width"] - 100, center(frame)[1])])[0]
        warning_gone = not case.browser.element(WARNING)
        case.check("only Proceed loads the page",
                   loaded and warning_gone and near(pixel, PROCEEDED_COLOUR, tolerance=12),
                   {"loaded": loaded, "warning gone": warning_gone, "pixel": pixel})
        case.browser.click_control("Show site controls for this page")
        time.sleep(2)
        case.look("site-controls")
        case.check("the site controls offer the certificate", bool(case.browser.element("Show certificate")))
        case.desktop.key("escape")


def open_media(case: Case, name: str) -> None:
    """The page has the name of its player, so that an older tab cannot answer for this one."""
    case.browser.open(f"/media.html?name={name}", name)


def player(case: Case, name: str) -> dict:
    reports = case.site.wait(name, "media", since=time.monotonic(), timeout=5)
    if not reports:
        raise BrowserError("The media page does not report")
    return reports["data"][name]


def check_plays(case: Case, name: str, counters: tuple[str, ...]) -> None:
    still = player(case, name)
    case.check("control: nothing plays before the click", still["paused"] and still["time"] == 0, still)
    case.browser.click_page(name, name)
    time.sleep(1)
    first = player(case, name)
    time.sleep(2)
    second = player(case, name)
    case.check("the time rises with the clock", 1.5 <= second["time"] - first["time"] <= 3 and not second["paused"],
               [first["time"], second["time"]])
    for counter in counters:
        case.check(f"more is decoded ({counter})", second[counter] > first[counter] > 0,
                   [first[counter], second[counter]])


def video(case: Case) -> None:
    open_media(case, "video")
    picture = center(case.browser.box("video", "video-player"))
    check_plays(case, "video", ("frames", "videoBytes", "audioBytes"))
    early = case.desktop.pixels(case.shoot("early"), [picture])[0]
    case.check("the first part is on screen in green", near(early, GREEN) and not near(early, MAGENTA), early)
    wait_until(lambda: player(case, "video")["time"] > 5, 10)
    late = case.desktop.pixels(case.shoot("late"), [picture])[0]
    case.check("the second part is on screen in magenta", near(late, MAGENTA), late)
    ended = wait_until(lambda: player(case, "video")["ended"], 10)
    case.check("the video plays to its end", bool(ended), player(case, "video"))


def audio(case: Case) -> None:
    open_media(case, "audio")
    check_plays(case, "audio", ("audioBytes",))
    case.shoot("playing")
    decoded = case.site.wait("audio", "decoded", timeout=10)
    sound = decoded["data"] if decoded else {}
    case.check("the decoded sound is the 440 Hz tone of the file",
               abs(sound.get("hertz", 0) - 440) <= 2 and sound.get("peak", 0) > 0.05, sound)


def damaged(case: Case) -> None:
    """Shows that the checks above would notice a file that does not play."""
    open_media(case, "broken")
    case.browser.click_page("broken", "broken")
    time.sleep(3)
    case.shoot("damaged")
    state = player(case, "broken")
    case.check("control: a damaged file gives an error and no time", bool(state["error"]) and state["time"] == 0, state)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"certificate warning": warning, "H.264 with AAC": video, "AAC sound": audio,
                                  "damaged media": damaged})
