# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A site asks for a certificate of the person, as some company and bank sites do.

The certificate is made for this run and lies in a keychain of its own, on hosted runners only. The site notes which
certificate it received, so the test sees what the answer of the person really did. Two controls load the same page:
from a site that does not ask, and from one that asks while there is no certificate to choose.
"""

from __future__ import annotations

from collections.abc import Iterator
import contextlib
from pathlib import Path
import re
import ssl
import subprocess
import tempfile
import time
from urllib.parse import urlsplit

from browser import Browser, BrowserError
from desktop import require_hosted_runner, wait_until
from evidence import Evidence
from scenarios.certificate_and_media import WARNING, SecureSite
from site_server import Handler, Site
from steps import Case, run_cases, wait_for_control, with_new_profile


PERSON = "Shaar window test"
PASSWORD = "only-for-this-run"
LOAD_SECONDS = 15
CHOICE_TITLE = "Select a certificate"
LINE_HEIGHT = 17  # Of the link that leaves the warning.
LONG_NAME = "sign-in.a-very-long-name-of-a-department.of-a-company-with-many-offices.in-many-countries.localhost"


class AskingHandler(Handler):
    def do_GET(self) -> None:
        if urlsplit(self.path).path == "/titled.html":
            self.server.received.append(self.connection.getpeercert(binary_form=True))
        super().do_GET()


class AskingSite(SecureSite):
    """Asks every visitor for a certificate, and lets in those who have none."""

    def __init__(self, directory: Path, accepted: Path, host: str = "localhost"):
        super().__init__(directory)
        self.host = host
        self.received: list[bytes | None] = []
        self.RequestHandlerClass = AskingHandler
        self.socket.context.load_verify_locations(accepted)
        self.socket.context.verify_mode = ssl.CERT_OPTIONAL

    @property
    def origin(self) -> str:
        return f"https://{self.host}:{self.server_port}"


def make_certificate(directory: Path) -> tuple[Path, Path]:
    """The certificate of a person, and the file with its key that a keychain takes."""
    key, certificate, bundle = (directory / name for name in ("person.key", "person.pem", "person.p12"))
    subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj",
                    f"/CN={PERSON}", "-keyout", key, "-out", certificate], check=True, capture_output=True)
    subprocess.run(["/usr/bin/openssl", "pkcs12", "-export", "-inkey", key, "-in", certificate, "-out", bundle,
                    "-name", PERSON, "-passout", f"pass:{PASSWORD}"], check=True, capture_output=True)
    return certificate, bundle


def security(*arguments: object) -> str:
    return subprocess.run(["security", *map(str, arguments)], check=True, capture_output=True, text=True).stdout


def signature(details: str) -> str:
    """How a keychain names the app: by its team, or by its own code when it has none."""
    team = re.search(r"^TeamIdentifier=(\w+)$", details, re.M)
    return f"teamid:{team[1]}" if team else "cdhash:" + re.search(r"^CDHash=(\w+)$", details, re.M)[1]


def app_signature(app: Path) -> str:
    return signature(subprocess.run(["codesign", "-dvvv", app], check=True, capture_output=True, text=True).stderr)


def named_keychains(listing: str) -> list[str]:
    return [line.strip().strip('"') for line in listing.splitlines()]


@contextlib.contextmanager
def own_keychain(keychain: Path, *, isolated: bool = False) -> Iterator[None]:
    """A temporary keychain, searched first or, when isolated, used alone for both reads and writes."""
    require_hosted_runner()
    before = named_keychains(security("list-keychains", "-d", "user"))
    default = named_keychains(security("default-keychain", "-d", "user")) if isolated else []
    with contextlib.ExitStack() as cleanup:
        security("create-keychain", "-p", PASSWORD, keychain)
        cleanup.callback(security, "delete-keychain", keychain)
        cleanup.callback(security, "list-keychains", "-d", "user", "-s", *before)
        security("unlock-keychain", "-p", PASSWORD, keychain)
        if isolated:
            security("set-keychain-settings", keychain)  # Keep it open across relaunches.
            cleanup.callback(security, "default-keychain", "-d", "user", "-s", *default)
            security("default-keychain", "-d", "user", "-s", keychain)
            security("list-keychains", "-d", "user", "-s", keychain)
        else:
            security("list-keychains", "-d", "user", "-s", keychain, *before)
        yield


@contextlib.contextmanager
def keychain_with(bundle: Path, app: str) -> Iterator[Path]:
    """A keychain with the certificate, which this app may use without a question of macOS."""
    keychain = bundle.with_name("person.keychain-db")
    with own_keychain(keychain):
        security("import", bundle, "-k", keychain, "-P", PASSWORD, "-A")
        security("set-key-partition-list", "-S", f"apple-tool:,apple:,{app}", "-s", "-k", PASSWORD, keychain)
        yield keychain


def visit(case: Case, site: Site) -> bool:
    """Goes past the warning about the site's own certificate. Whether the page then loads."""
    case.browser.enter_address(f"{site.origin}/titled.html?name=asked", "l")
    wait_for_control(case, WARNING)
    time.sleep(1)
    case.browser.click_control("Advanced")
    time.sleep(1)
    started = time.monotonic()
    link = case.browser.control(f"Proceed to {urlsplit(site.origin).hostname} (unsafe)")
    case.desktop.click(*start_of_link(link["frame"]))
    # The warning stays behind the question, so only the toolbar tells that the page is on its way.
    left = wait_until(lambda: case.browser.element("Stop Loading") or site.events("asked", "load", since=started), 5)
    if not case.check("control: the warning is left", left, link["frame"]):
        raise BrowserError("The warning about the site's certificate is still there")
    return bool(wait_until(lambda: site.events("asked", "load", since=started) or choice_shown(case), LOAD_SECONDS, 0.5)
                and site.events("asked", "load", since=started))


def start_of_link(frame: dict) -> tuple[float, float]:
    """A place in the first line. A long name makes two lines, and between them a click meets nothing."""
    return frame["x"] + 20, frame["y"] + min(frame["height"], LINE_HEIGHT) / 2


def choice_shown(case: Case) -> bool:
    """Whether a person can see the question which certificate to use."""
    return bool(case.browser.element(CHOICE_TITLE)
                or any(item["title"] == CHOICE_TITLE for item in case.browser.windows()))


def site_that_does_not_ask(case: Case) -> None:
    with tempfile.TemporaryDirectory() as directory:
        loaded = visit(case, SecureSite(Path(directory)))
        case.look("page")
        case.check("control: the page loads", loaded)


def nothing_to_choose(case: Case) -> None:
    with tempfile.TemporaryDirectory() as directory:
        certificate, _ = make_certificate(Path(directory))
        loaded = visit(case, AskingSite(Path(directory), certificate))
        case.look("page")
        case.check("control: without a certificate the page loads and nothing is asked",
                   loaded and not choice_shown(case))


def answer(case: Case, button: str, host: str) -> tuple[bytes, list[bytes | None]] | None:
    """Answers the question with this button. The person's certificate, and what the site received for the page."""
    with tempfile.TemporaryDirectory() as directory:
        certificate, bundle = make_certificate(Path(directory))
        with keychain_with(bundle, app_signature(case.browser.app)) as keychain:
            case.check("control: the keychain has the certificate and its key",
                       PERSON in security("find-identity", "-p", "ssl-client", keychain))
            known = {item["id"] for item in case.browser.all_windows()}
            site = AskingSite(Path(directory), certificate, host)
            loaded = visit(case, site)
            shown = choice_shown(case)
            case.look("choice")
            added = [item for item in case.browser.all_windows() if item["id"] not in known]
            case.save("windows-added.json", added)
            print(f"MEASURED {case.name}: loaded: {loaded}, shown: {shown}, new windows: {added}", flush=True)
            if not case.check("the choice of a certificate is on the screen", shown, {"page loaded": loaded}):
                return None
            case.check("the question names the whole site", case.browser.element(question(site)))
            case.check("control: the page waits for the answer", not loaded and not site.received, site.received)
            started = time.monotonic()
            case.browser.click_control(button)
            loaded = bool(site.wait("asked", "load", since=started, timeout=LOAD_SECONDS))
            case.look("answered")
            case.check("the page loads after the answer", loaded)
            case.check("the question is gone", not choice_shown(case))
            return ssl.PEM_cert_to_DER_cert(certificate.read_text()), site.received


def question(site: Site) -> str:
    return f"Select a certificate to authenticate yourself to {urlsplit(site.origin).netloc}"


def one_chosen(case: Case) -> None:
    if result := answer(case, "OK", "localhost"):
        certificate, received = result
        case.check("the site receives the chosen certificate", received == [certificate], len(received))


def cancelled(case: Case) -> None:
    if result := answer(case, "Cancel", LONG_NAME):
        _, received = result
        case.check("the site receives no certificate", received == [None], len(received))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "a site that asks for none": with_new_profile(site_that_does_not_ask),
        "nothing to choose": with_new_profile(nothing_to_choose),
        "one is chosen": with_new_profile(one_chosen),
        "the question is cancelled": with_new_profile(cancelled),
    })
