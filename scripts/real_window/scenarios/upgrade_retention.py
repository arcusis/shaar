# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Camera, microphone, screen recording, notifications, and Keychain storage survive upgrading from v0.3.4."""

from __future__ import annotations

from http.cookies import SimpleCookie
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import time

from browser import Browser, BrowserError
from desktop import center, static_text, wait_until, walk
from evidence import Evidence
from install_build import install
from scenarios.dialogs import PromptCase, texts
from scenarios.notifications import (alerts, allow_questions, banner, close_alerts, question_title,
                                     start_notification_center)
from scenarios.permissions import (TITLES, allow_system_prompt, capture_devices, decision, save_system_state,
                                   worked)
from scenarios.screen_sharing import PICKER, allow_screen_access
from scenarios.session import find, press
from scenarios.update import (KEYCHAIN_SERVICES, NEW_ARCHIVE, download, forget_keychain_item, read_info,
                              replaced_app, stop)
from site_server import Handler
from tabs import tab_count
import toolchain


TEST_USER = "upgrade-user"
TEST_PASS = "upgrade-test-1"
COOKIE_NAME = "upgrade_session"
COOKIE_VALUE = "retained-035"
NCPREFS_PATH = Path.home() / "Library/Preferences/com.apple.ncprefs.plist"
CROSS_SIG_REASON = ("candidate is ad-hoc signed while v0.3.4 uses Developer ID; "
                    "macOS SecurityAgent/TCC csreq checks require matching release signatures")


def is_cross_signature_adhoc(v034_signing: str, candidate_signing: str) -> bool:
    """True when candidate is ad-hoc signed while v0.3.4 used a different (e.g. Developer ID) signature."""
    return candidate_signing == "adhoc" and v034_signing != candidate_signing


class LoginHandler(Handler):
    """Accepts the local login form POST, sets a persistent cookie, and exposes /who-upgrade."""

    def do_GET(self) -> None:
        if self.path.split("?", 1)[0] == "/who-upgrade":
            jar = SimpleCookie(self.headers.get("Cookie", ""))
            value = jar[COOKIE_NAME].value if COOKIE_NAME in jar else None
            body = json.dumps({"cookie": value}).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        super().do_GET()

    def do_POST(self) -> None:
        if self.path.split("?", 1)[0] == "/sign-in":
            length = int(self.headers.get("Content-Length", "0"))
            if length > 0:
                self.rfile.read(length)
            self.send_response(303)
            self.send_header("Set-Cookie", f"{COOKIE_NAME}={COOKIE_VALUE}; Max-Age=3600; HttpOnly; Path=/")
            self.send_header("Location", "/login.html?name=upgrade-login&signed=1")
            self.end_headers()
            return
        super().do_POST()


def parse_keychain_metadata(output: str) -> dict[str, object]:
    """Parse non-secret metadata from `security find-generic-password` (never called with -w)."""
    if not output.strip():
        return {"found": False}
    info: dict[str, object] = {"found": True}
    if match := re.search(r'keychain:\s*"([^"]+)"', output):
        info["keychain"] = match.group(1)
    for key in ("acct", "svce", "labl"):
        if match := re.search(rf'"{key}"<blob>="([^"]*)"', output):
            info[key] = match.group(1)
    return info


def inspect_keychain_storage() -> dict[str, dict[str, object]]:
    """Inspect Shaar/legacy Safe Storage Keychain entry metadata without reading any secret value."""
    results: dict[str, dict[str, object]] = {}
    for service in KEYCHAIN_SERVICES:
        try:
            done = subprocess.run(["security", "find-generic-password", "-s", service],
                                  capture_output=True, text=True, timeout=15)
        except (OSError, subprocess.SubprocessError) as error:
            results[service] = {"found": False, "error": str(error)}
            continue
        if done.returncode != 0:
            results[service] = {"found": False, "returncode": done.returncode}
        else:
            results[service] = parse_keychain_metadata(done.stdout)
    return results


def inspect_ncprefs(path: Path | None = None) -> dict[str, object]:
    """Read Shaar-related entries from Notification Center preferences if accessible without FDA/TCC."""
    target = path or NCPREFS_PATH
    try:
        data = plistlib.loads(target.read_bytes())
    except (OSError, plistlib.InvalidFileException, ValueError) as error:
        return {"readable": False, "reason": str(error)}
    entries: list[dict[str, object]] = []
    for item in data.get("apps", []):
        if not isinstance(item, dict):
            continue
        bundle_id = str(item.get("bundle-id", ""))
        if "shaar" in bundle_id.lower() or "arcusis" in bundle_id.lower():
            entries.append({
                "bundle-id": bundle_id,
                "path": item.get("path"),
                "flags": item.get("flags"),
            })
    return {"readable": True, "entries": entries}


def security_agents(case: PromptCase) -> set[int]:
    """The processes that show a question about the keychain."""
    return {item["pid"] for item in case.desktop.windows() if item["owner"] == "SecurityAgent" and item["alpha"] > 0}


def keychain_prompts(case: PromptCase) -> list[str]:
    return [static_text(case.desktop.tree(pid)).strip() or "SecurityAgent prompt" for pid in security_agents(case)]


def dismiss_security_agent(case: PromptCase) -> None:
    """Refuses every question about the keychain, so that later steps have the keyboard."""
    for _ in range(3):
        agents = security_agents(case)
        if not agents:
            return
        refusal = next((node for pid in agents for node in walk(case.desktop.tree(pid))
                        if node.get("role") == "AXButton" and "frame" in node
                        and {"Deny", "Cancel"} & {node.get("title"), node.get("label")}), None)
        if refusal:
            case.desktop.click(*center(refusal["frame"]))
        else:
            case.desktop.key("escape")
        time.sleep(0.5)


def install_v034(browser: Browser, directory: Path) -> None:
    """Installs the published v0.3.4 in the place of the build under test."""
    install(download(NEW_ARCHIVE, directory), browser.app.parent)
    browser.info = read_info(browser)


def swap_to_candidate(browser: Browser) -> None:
    """Replaces v0.3.4 with the candidate bundle while keeping the user profile untouched."""
    stored = browser.app.with_name("Shaar build under test")
    if not stored.exists():
        raise BrowserError("The backed-up candidate bundle is missing")
    stop(browser)
    subprocess.run(["rm", "-rf", browser.app], check=True)
    stored.rename(browser.app)
    browser.info = read_info(browser)


def grant_on_v034(case: PromptCase, page: str, name: str) -> bool:
    """Grants one permission on v0.3.4 and answers any macOS prompt. Returns True if granted."""
    started = case.click_page(page, name)
    if not case.wait_sheet(TITLES[name], 4):
        allow_system_prompt(case, f"v034-{name}-early", timeout=5)
    sheet = case.expect_sheet(f"v034-{name}-asked", TITLES[name])
    buttons = [item.get("title") or item.get("label") for item in walk(sheet) if item.get("role") == "AXButton"]
    case.press(next((item for item in buttons if item and item.startswith("Allow")), "Allow"))
    case.gone()
    if name == "notifications":
        wait_until(lambda: any(question_title(item) for item in alerts(case)), 10, 0.5)
        allow_questions(case)
        close_alerts(case)
        case.browser.give_keyboard_back()
    else:
        allow_system_prompt(case, f"v034-{name}-late", timeout=8)
    outcome = case.site.wait(page, "outcome", since=started, timeout=17)
    state = decision(case, page, name)
    case.shoot(f"v034-{name}-granted")
    return state == "granted" and worked(name, outcome and outcome["data"])


def sign_in_on_v034(case: PromptCase) -> tuple[bool, bool]:
    """Submits login.html on v0.3.4. Returns (cookie_stored, password_saved)."""
    browser = case.browser
    browser.open("/login.html?name=upgrade-login", "upgrade-login")
    user_field = find(browser, "Username", "AXTextField", timeout=5)
    pass_field = find(browser, "Password", "AXTextField", timeout=5) or find(
        browser, "Password", "AXSecureTextField", timeout=5)
    submit = find(browser, "Sign in", "AXButton", timeout=5)
    if not (user_field and pass_field and submit):
        case.not_tested("saved password survives upgrade to candidate",
                        "login form fields were not reachable in accessibility tree")
        return False, False
    started = time.monotonic()
    browser.desktop.click(*center(user_field["frame"]))
    time.sleep(0.2)
    browser.desktop.type(TEST_USER)
    browser.desktop.click(*center(pass_field["frame"]))
    time.sleep(0.2)
    browser.desktop.type(TEST_PASS)
    browser.desktop.click(*center(submit["frame"]))
    cookie_event = case.site.wait("upgrade-login", "cookie", since=started, timeout=10)
    cookie_stored = bool(cookie_event and cookie_event["data"].get("cookie") == COOKIE_VALUE)
    case.check("setup on v0.3.4: persistent session cookie is stored", cookie_stored,
               cookie_event and cookie_event["data"])
    prompt = find(browser, "Save password?", timeout=5)
    case.shoot("v034-save-password")
    if not prompt:
        case.not_tested("saved password survives upgrade to candidate",
                        "v0.3.4 did not show a Save password? prompt")
        return cookie_stored, False
    save_button = find(browser, "Save", "AXButton", timeout=3)
    if not save_button:
        case.not_tested("saved password survives upgrade to candidate",
                        "Save password? prompt showed no Save button")
        return cookie_stored, False
    press(browser, "Save", "AXButton")
    time.sleep(1)
    return cookie_stored, True


def verify_permission_after_upgrade(case: PromptCase, page: str, name: str,
                                    signatures: dict[str, str]) -> None:
    """Asserts a permission granted on v0.3.4 stays granted, usable, and prompt-free on the candidate."""
    cross_sig = is_cross_signature_adhoc(signatures.get("v034", ""), signatures.get("candidate", ""))
    state = decision(case, page, name)
    started = case.click_page(page, name)
    asked = case.wait_sheet(TITLES[name], 5)
    if name == "notifications":
        nc_prompts = wait_until(lambda: [q for q in map(question_title, alerts(case)) if q], 3, 0.3) or []
        macos_prompt = (", ".join(nc_prompts) if nc_prompts
                        else allow_system_prompt(case, f"candidate-{name}-macos", timeout=1))
    else:
        macos_prompt = allow_system_prompt(case, f"candidate-{name}-macos", timeout=3)
    case.shoot(f"candidate-{name}-after")
    if asked:
        case.press("Not now")
    if name == "notifications" and macos_prompt:
        allow_questions(case)
        close_alerts(case)
        case.browser.give_keyboard_back()
    outcome = case.site.wait(page, "outcome", since=started, timeout=17)
    case.check(f"{name}: permission stays granted without a new Shaar sheet after upgrade",
               state == "granted" and not asked,
               {"state": state, "sheet": asked is not None})
    if asked:
        case.not_tested(f"{name}: macOS does not re-prompt under the upgraded bundle",
                        "Shaar showed its own sheet and Not now was pressed, so macOS TCC was not reached")
    elif macos_prompt is not None and cross_sig:
        case.not_tested(f"{name}: macOS does not re-prompt under the upgraded bundle",
                        f"{CROSS_SIG_REASON} (observed: {macos_prompt})")
    else:
        case.check(f"{name}: macOS does not re-prompt under the upgraded bundle",
                   macos_prompt is None, macos_prompt)
    case.check(f"{name}: page can still use {name} after upgrade",
               worked(name, outcome and outcome["data"]), outcome and outcome["data"])


def verify_notification_delivery_after_upgrade(case: PromptCase) -> None:
    """Verifies a real website notification banner appears on candidate without an NC re-prompt."""
    close_alerts(case)
    case.check("notifications: Notification Center has no stale alerts before delivery",
               not alerts(case), [texts(item) for item in alerts(case)])
    case.open(f"{case.site.origin}/notifications.html?name=upgrade-notify", "upgrade-notify")
    started = case.click_page("upgrade-notify", "from-page")
    case.browser.open("/plain.html?name=upgrade-other", "upgrade-other")
    shown = wait_until(lambda: banner(case, "Real window page note"), 15, 0.3)
    nc_prompts = [q for q in map(question_title, alerts(case)) if q]
    case.shoot("candidate-notification-banner")
    case.check("notifications: a real notification banner appears after upgrade",
               shown is not None, texts(shown) if shown else "no banner")
    case.check("notifications: no macOS Notification Center re-prompt on delivery after upgrade",
               not nc_prompts, nc_prompts)
    close_alerts(case)
    case.browser.give_keyboard_back()
    case.site.wait("upgrade-notify", "note-show", since=started, timeout=2)


def share_screen(case: PromptCase, build: str) -> tuple[str | None, dict | None] | None:
    """Shares the whole screen once and answers macOS. Returns its question and what the page received.

    None when the picker lists no screen.
    """
    page = f"{build}-share"
    # Keep only one tab open so "Screen: Main Display" is not pushed below the picker sheet's scroll viewport.
    for _ in range(12):
        if tab_count(case.browser) <= 1:
            break
        case.browser.close_tab()
        time.sleep(0.2)
    case.open(f"{case.site.origin}/sharing.html?name={page}", page)
    case.click_page(page, "share")
    sheet = case.expect_sheet(f"{build}-share-picker", PICKER)
    screen = next((item for item in texts(sheet) if item.startswith("Screen: ")), None)
    if not screen:
        case.press("Cancel")
        return None
    started = case.press(screen)
    question = allow_system_prompt(case, f"{build}-screen-macos", timeout=8)
    shared = case.site.wait(page, "shared", since=started, timeout=8)
    case.shoot(f"{build}-screen-shared")
    if shared:
        case.click_page(page, "stop")
    elif case.wait_sheet(PICKER, 1):
        case.press("Cancel")
    return question, shared and shared["data"]


def is_live(result: tuple[str | None, dict | None] | None) -> bool:
    return bool(result and result[1] and result[1].get("state") == "live")


def verify_screen_recording_after_upgrade(case: PromptCase, shared_before: bool, signatures: dict[str, str]) -> None:
    """Verifies screen sharing still lists and captures the screen on candidate without re-prompting."""
    cross_sig = is_cross_signature_adhoc(signatures.get("v034", ""), signatures.get("candidate", ""))
    result = share_screen(case, "candidate")
    if not case.check("screen recording: picker still lists Screen after upgrade", result is not None):
        return
    macos_prompt, received = result
    if not shared_before:
        case.not_tested("screen recording: macOS does not re-prompt after upgrade",
                        {"the screen was not shared on v0.3.4": macos_prompt})
    elif macos_prompt is not None and cross_sig:
        case.not_tested("screen recording: macOS does not re-prompt after upgrade",
                        f"{CROSS_SIG_REASON} (observed: {macos_prompt})")
    else:
        case.check("screen recording: macOS does not re-prompt after upgrade", macos_prompt is None, macos_prompt)
    case.check("screen recording: page receives a live monitor stream after upgrade", is_live(result), received)


def verify_ncprefs_after_upgrade(case: PromptCase, ncprefs: dict[str, object]) -> None:
    """Checks Notification Center helper path metadata if ncprefs is readable without FDA."""
    if not ncprefs.get("readable"):
        case.not_tested("notifications: ncprefs helper path refreshed after upgrade",
                        ncprefs.get("reason", "ncprefs not readable"))
        return
    entries = ncprefs.get("entries") or []
    alerts_entries = [item for item in entries if "alert" in str(item.get("bundle-id", "")).lower()]
    if not alerts_entries:
        case.not_tested("notifications: ncprefs helper path refreshed after upgrade",
                        {"no alerts helper entry in ncprefs": entries})
        return
    stale = [item for item in alerts_entries
             if item.get("path") and ("Aperitif" in str(item["path"]) or "Chromium Helper" in str(item["path"]))]
    case.check("notifications: ncprefs helper path refreshed after upgrade", not stale, alerts_entries)


def verify_keychain_and_session_after_upgrade(case: PromptCase, cookie_stored: bool, password_saved: bool,
                                              signatures: dict[str, str]) -> None:
    """Verifies Shaar Safe Storage Keychain access, cookie decryption, and saved password after upgrade."""
    cross_sig = is_cross_signature_adhoc(signatures.get("v034", ""), signatures.get("candidate", ""))
    prompts = keychain_prompts(case)
    if prompts and cross_sig:
        dismiss_security_agent(case)
        case.not_tested("keychain: no macOS SecurityAgent prompt appears on candidate launch",
                        f"{CROSS_SIG_REASON} (prompts: {prompts})")
    else:
        case.check("keychain: no macOS SecurityAgent prompt appears on candidate launch", not prompts,
                   {"prompts": prompts, "signatures": signatures})
        if prompts:
            dismiss_security_agent(case)
    kc = inspect_keychain_storage()
    case.save("keychain-candidate.json", kc)
    case.check("keychain: Safe Storage entry exists",
               any(entry.get("found") for entry in kc.values()), kc)

    started = time.monotonic()
    case.open(f"{case.site.origin}/login.html?name=upgrade-login-after", "upgrade-login-after")
    cookie_event = case.site.wait("upgrade-login-after", "cookie", since=started, timeout=10)
    time.sleep(1.5)
    case.shoot("candidate-login-after")
    if cookie_stored:
        cookie_ok = bool(cookie_event and cookie_event["data"].get("cookie") == COOKIE_VALUE)
        if not cookie_ok and prompts and cross_sig:
            case.not_tested("keychain: encrypted cookie survives upgrade to candidate",
                            CROSS_SIG_REASON)
        else:
            case.check("keychain: encrypted cookie survives upgrade to candidate",
                       cookie_ok, cookie_event and cookie_event["data"])
    if password_saved:
        events = case.site.events("upgrade-login-after", "credentials")
        latest = events[-1]["data"] if events else {}
        case.check("saved password survives upgrade to candidate",
                   latest.get("username") == TEST_USER and bool(latest.get("hasPassword")),
                   latest)


def run(browser: Browser, evidence: Evidence) -> None:
    case = PromptCase(browser, evidence, "upgrade retention v0.3.4 to candidate")
    has_camera = bool(capture_devices()["SPCameraDataType"])
    browser.site.RequestHandlerClass = LoginHandler
    try:
        with tempfile.TemporaryDirectory() as directory, replaced_app(browser):
            forget_keychain_item()
            install_v034(browser, Path(directory))
            start_notification_center(case)
            screen_problem = allow_screen_access(browser)
            if screen_problem:
                case.not_tested("screen recording: picker still lists Screen after upgrade",
                                f"could not grant Screen Recording TCC on runner: {screen_problem}")
            browser.reset_profile()
            browser.launch()
            browser.skip_first_run()

            browser.open("/permissions.html?name=upgrade-before", "upgrade-before")
            granted: list[str] = []
            for name in ("notifications", "microphone", "camera"):
                if name == "camera" and not has_camera:
                    case.not_tested("camera: permission stays granted after upgrade", "this Mac has no camera")
                    continue
                if case.check(f"setup on v0.3.4: {name} is granted", grant_on_v034(case, "upgrade-before", name)):
                    granted.append(name)
            save_system_state(case, "v034")
            v034_signing = toolchain.inspect_bundle(browser.app).get("signing", "unknown")
            case.save("ncprefs-v034.json", inspect_ncprefs())
            case.save("keychain-v034.json", inspect_keychain_storage())
            cookie_stored, password_saved = sign_in_on_v034(case)
            close_alerts(case)
            shared_before = False
            if not screen_problem:  # macOS asks at the first sharing of the screen, with or without an upgrade.
                result = share_screen(case, "v034")
                shared_before = case.check("setup on v0.3.4: the screen is shared", is_live(result), result)

            swap_to_candidate(browser)
            candidate_signing = toolchain.inspect_bundle(browser.app).get("signing", "unknown")
            signatures = {"v034": v034_signing, "candidate": candidate_signing}
            case.save("signatures.json", signatures)
            browser.launch()
            time.sleep(2)
            case.shoot("candidate-relaunched")
            verify_keychain_and_session_after_upgrade(case, cookie_stored, password_saved, signatures)

            case.open(f"{case.site.origin}/permissions.html?name=upgrade-after", "upgrade-after")
            for name in granted:
                verify_permission_after_upgrade(case, "upgrade-after", name, signatures)
            if "notifications" in granted:
                verify_notification_delivery_after_upgrade(case)
            ncprefs_after = inspect_ncprefs()
            case.save("ncprefs-candidate.json", ncprefs_after)
            verify_ncprefs_after_upgrade(case, ncprefs_after)
            if not screen_problem:
                verify_screen_recording_after_upgrade(case, shared_before, signatures)
            save_system_state(case, "candidate")
    finally:
        browser.site.RequestHandlerClass = Handler
