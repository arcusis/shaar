# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A website notification reaches the screen, and a click on it brings back the tab that sent it."""

from __future__ import annotations

from datetime import datetime
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
import time

from alert_delivery import alert_evidence
from browser import Browser, BrowserError
from desktop import center, remove, require_hosted_runner, wait_until, walk
from evidence import Evidence
from scenarios.dialogs import PromptCase, keyboard_reaches, run_prompt_cases, texts
from scenarios.session import close_settings, open_settings


PAGE = "notifier"
CONTROL_TITLE = "Real window control note"
CONTROL_TRIES = 3
ALERT_TITLE = "Real window persistent alert"
OUTCOME_HELPER_ALLOWED = "helper asked, person allows"
OUTCOME_HELPER_FALLBACK = "helper rejected, shown through Shaar"
OUTCOME_HELPER_REFUSED = "helper asked, person refused"
OUTCOME_HELPER_REJECTED_MAIN_REFUSED = "helper rejected, main app refused"
LOG_MARKERS = ("UNUserNotificationCenter", "requestAuthorization", "status_before",
               "status_after", "MacNotificationService")
# From macOS 27 on, other programs cannot read the open menu of a question. Its entries are this far below "Options".
BELOW_OPTIONS = {"Allow": 27, "Don’t Allow": 51}
# Another app that asks for and posts a notification through the same macOS interface as Chromium.
CONTROL_SOURCE = f"""
import AppKit
import UserNotifications

let center = UNUserNotificationCenter.current()
center.requestAuthorization(options: [.alert, .sound, .badge]) {{ granted, error in
  print("granted", granted, error.map(String.init(describing:)) ?? "")
  let content = UNMutableNotificationContent()
  content.title = "{CONTROL_TITLE}"
  content.body = "Sent by the control app"
  center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) {{ error in
    print("added", error.map(String.init(describing:)) ?? "")
  }}
}}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
DispatchQueue.main.asyncAfter(deadline: .now() + 40) {{ app.terminate(nil) }}
app.run()
"""
CONTROL_PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.arcusis.realwindow.control</string>
<key>CFBundleName</key><string>Control</string>
<key>CFBundleExecutable</key><string>control</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
"""


def banner(case: PromptCase, title: str) -> dict | None:
    """The macOS banner with this title, from the accessibility tree of the process that draws it."""
    window = next((item for item in case.desktop.windows() if item["owner"] == "Notification Center"), None)
    if not window:
        return None
    found = [node for node in walk(case.desktop.tree(window["pid"]))
             if "frame" in node and node["frame"]["width"] < 600 and any(title in text for text in texts(node))]
    return found[-1] if found else None


def alerts(case: PromptCase) -> list[dict]:
    """Everything that lies at the top right of the screen, notifications and macOS questions alike."""
    window = next((item for item in case.desktop.windows() if item["owner"] == "Notification Center"), None)
    nodes = walk(case.desktop.tree(window["pid"])) if window else []
    return [node for node in nodes if (node.get("subrole") or "").startswith("AXNotificationCenter")]


def question_title(alert: dict) -> str | None:
    """The app name in a question such as: "Shaar" Notifications."""
    title = next((text for text in texts(alert) if text.endswith("\u201d Notifications")), None)
    return title and title.removeprefix("\u201c").removesuffix("\u201d Notifications")


def helper_question(case: PromptCase) -> str | None:
    """The alert helper permission question, shown as "Shaar" or "Shaar Helper..." Notifications."""
    return next((name for name in map(question_title, alerts(case))
                 if name and name.startswith("Shaar")), None)


def is_tips_banner(alert: dict) -> bool:
    """A macOS Tips banner (not a permission question) that can sit on top of Shaar prompts."""
    if question_title(alert) is not None:
        return False
    return any("Tips" in text or "Welcome to macOS" in text for text in texts(alert))


def dismiss_alert(case: PromptCase, alert: dict) -> None:
    """Hovers one Notification Center banner and clicks its Close control."""
    frame = alert["frame"]
    case.desktop.move(*center(frame))
    time.sleep(0.7)
    close_button = menu_item(case, "Close")
    if close_button:
        case.desktop.click(*center(close_button["frame"]))
    else:
        case.desktop.click(frame["x"] + 3, frame["y"] + 5)
    time.sleep(0.7)


def dismiss_tips_banners(case: PromptCase) -> int:
    """Closes any macOS Tips banners at the top right so they never sit on top of Shaar prompts."""
    dismissed = 0
    for _ in range(4):
        tips = next((item for item in alerts(case) if "frame" in item and is_tips_banner(item)), None)
        if not tips:
            break
        dismiss_alert(case, tips)
        dismissed += 1
    return dismissed


def menu_item(case: PromptCase, title: str) -> dict | None:
    window = next((item for item in case.desktop.windows() if item["owner"] == "Notification Center"), None)
    nodes = walk(case.desktop.tree(window["pid"])) if window else []
    return next((node for node in nodes if "frame" in node and node.get("role") in ("AXMenuItem", "AXButton")
                 and title in (node.get("title"), node.get("label")) and node["frame"]["width"] > 0), None)


def answer_question(case: PromptCase, name: str, answer: str = "Allow") -> None:
    """Points at the question, opens its Options menu and clicks the answer, as a person does."""
    dismiss_tips_banners(case)
    alert = next(item for item in alerts(case) if question_title(item) == name)
    frame = alert["frame"]
    case.desktop.move(*center(frame))
    time.sleep(1)
    options = menu_item(case, "Options")
    corner = frame["x"] + frame["width"] - 51, frame["y"] + frame["height"] - 17
    case.desktop.click(*(center(options["frame"]) if options else corner))
    time.sleep(1)
    case.shoot(f"{name}-options")
    choice = menu_item(case, answer)
    if not choice and int(platform.mac_ver()[0].partition(".")[0]) >= 27:
        def questions() -> int:
            return [question_title(item) for item in alerts(case)].count(name)

        before = questions()  # 0.3.5 can ask twice.
        case.desktop.click(corner[0], corner[1] + BELOW_OPTIONS[answer])
        if wait_until(lambda: questions() < before, 5, 0.3):
            return
    if not choice:
        window = next(item for item in case.desktop.windows() if item["owner"] == "Notification Center")
        case.save(f"{name}-options.json", case.desktop.tree(window["pid"]))
        case.desktop.key("escape")
        raise BrowserError(f"The macOS question about {name} shows no {answer!r}")
    case.desktop.click(*center(choice["frame"]))
    time.sleep(1)


def allow_questions(case: PromptCase, owner: str | None = None) -> list[str]:
    """Allows macOS notification questions, optionally filtered by owner prefix. Returns the names macOS shows."""
    def matching() -> list[str]:
        return [name for name in map(question_title, alerts(case))
                if name and (owner is None or name.startswith(owner))]

    asked = []
    for _ in range(4):
        names = matching()
        if not names:
            break
        asked.append(names[0])
        answer_question(case, names[0])
        wait_until(matching, 2, 0.3)
    return asked


def answer_macos(case: PromptCase, seconds: float = 10) -> list[str]:
    """Allows the app to show notifications once macOS asks. A page hears its own answer only after that."""
    def asked_yet() -> bool:
        dismiss_tips_banners(case)
        return any(question_title(item) for item in alerts(case))

    wait_until(asked_yet, seconds, 0.5)
    asked = allow_questions(case)
    close_alerts(case)
    case.browser.give_keyboard_back()
    return asked


def close_alerts(case: PromptCase) -> None:
    """Closes what is left at the top right, which would cover the page's and the sheets' controls."""
    for _ in range(6):
        left = alerts(case)
        if not left:
            return
        frame = left[0]["frame"]
        case.desktop.move(*center(frame))
        time.sleep(0.7)
        case.desktop.click(frame["x"] + 3, frame["y"] + 5)
        time.sleep(1)
    case.shoot("alerts-left")


def system_log(case: PromptCase, name: str, minutes: int = 1) -> None:
    """The notification services' own messages about this app."""
    query = ('(process == "usernoted" OR process == "NotificationCenter" OR process BEGINSWITH "Shaar" '
             'OR process BEGINSWITH "Chromium") AND (eventMessage CONTAINS[c] "com.arcusis" '
             'OR subsystem CONTAINS "com.apple.UserNotifications" '
             'OR eventMessage CONTAINS[c] "requestAuthorization" '
             'OR eventMessage CONTAINS[c] "status_before")')
    done = subprocess.run(["log", "show", "--last", f"{minutes}m", "--info", "--debug", "--style", "compact",
                           "--predicate", query], capture_output=True, text=True, timeout=90)
    case.save(f"{name}-system-log.json", done.stdout.splitlines()[-400:])


def chromium_log(case: PromptCase, name: str) -> None:
    """Preserves Chromium stderr and chrome_debug.log lines (including status_before/status_after/domain/code)."""
    stderr_path = getattr(case.browser, "stderr_log", None)
    stderr_lines: list[str] = []
    if isinstance(stderr_path, Path) and stderr_path.exists():
        stderr_lines = stderr_path.read_text(encoding="utf-8", errors="replace").splitlines()
    debug_lines: list[str] = []
    debug_path: Path | None = None
    data_dirs = case.browser.data_directories() if hasattr(case.browser, "data_directories") else []
    if isinstance(data_dirs, list):
        for directory in data_dirs:
            candidate = directory / "chrome_debug.log" if isinstance(directory, Path) else None
            if candidate and candidate.exists():
                debug_path = candidate
                debug_lines = candidate.read_text(encoding="utf-8", errors="replace").splitlines()
                break
    all_lines = stderr_lines + debug_lines
    notification_lines = [line for line in all_lines if any(marker in line for marker in LOG_MARKERS)]
    case.save(f"{name}-chromium-log.json", {
        "stderr_path": str(stderr_path) if isinstance(stderr_path, Path) else None,
        "debug_log_path": str(debug_path) if debug_path else None,
        "notification_lines": notification_lines[-200:],
        "stderr_tail": stderr_lines[-400:],
        "debug_log_tail": debug_lines[-400:],
    })


def start_notification_center(case: PromptCase) -> None:
    """Runner images can have the process that draws banners switched off."""
    domain = f"gui/{os.getuid()}"
    agent = "com.apple.notificationcenterui.agent"
    plist = "/System/Library/LaunchAgents/com.apple.notificationcenterui.plist"
    commands = [
        ["pgrep", "-l", "NotificationCenter"], ["launchctl", "print-disabled", domain],
        ["launchctl", "enable", f"{domain}/{agent}"],
        ["launchctl", "bootstrap", domain, plist],
        ["launchctl", "kickstart", f"{domain}/{agent}"], ["pgrep", "-l", "NotificationCenter"],
        ["launchctl", "print", f"{domain}/{agent}"],
    ]
    if os.environ.get("GITHUB_ACTIONS") == "true":
        commands.extend([
            ["launchctl", "disable", f"{domain}/com.apple.tipsd"],
            ["launchctl", "bootout", f"{domain}/com.apple.tipsd"],
        ])
    said = {}
    for command in commands:
        done = subprocess.run(command, capture_output=True, text=True, timeout=30)
        said[f"{len(said)} {' '.join(command[:3])}"] = [done.returncode, (done.stdout + done.stderr).splitlines()[:60]]
    case.save("notification-center.json", said)
    time.sleep(3)
    dismiss_tips_banners(case)


def control(case: PromptCase) -> None:
    """Proves that this runner can show a banner, so that a missing one says something about the app.

    The app is closed meanwhile: Notification Center keeps the keyboard after the clicks in here.
    """
    require_hosted_runner()
    if not case.browser.quit():
        raise BrowserError("The app did not quit")
    start_notification_center(case)
    app = Path("/Applications/Control.app")
    build = Path(tempfile.mkdtemp())
    try:
        (app / "Contents/MacOS").mkdir(parents=True, exist_ok=True)
        (app / "Contents/Info.plist").write_text(CONTROL_PLIST)
        source = build / "control.swift"
        source.write_text(CONTROL_SOURCE)
        subprocess.run(["swiftc", "-o", app / "Contents/MacOS/control", source], check=True)
        subprocess.run(["codesign", "--force", "--sign", "-", app], check=True)
        log = build / "control.log"
        subprocess.run(["open", "-g", "--stdout", log, "--stderr", log, app], check=True)
        wait_until(lambda: any(question_title(item) == "Control" for item in alerts(case)), 10, 0.5)
        case.shoot("macos-questions")
        asked = allow_questions(case, "Control")
        shown, sent = wait_until(lambda: banner(case, CONTROL_TITLE), 10, 0.3), 1
        # macOS can move a banner into its list in the moment in which it draws it. Only the control may send again.
        while not shown and sent < CONTROL_TRIES:
            subprocess.run(["open", "-g", "-n", "--stdout", log, "--stderr", log, app], check=True)
            shown, sent = wait_until(lambda: banner(case, CONTROL_TITLE), 10, 0.3), sent + 1
        print(f"MEASURED the control app sent {sent} notifications, {'one' if shown else 'none'} was shown", flush=True)
        case.shoot("control-banner")
        case.save("control.json", {
            "asked": asked, "sent": sent, "shown": bool(shown), "said": log.read_text().splitlines(),
            "alerts": [texts(item) for item in alerts(case)]})
        system_log(case, "control")
        if not shown:
            case.not_tested("another app's banner appears on this runner",
                            {"macOS asked": asked, "sent": sent, "the app said": log.read_text()})
    finally:
        remove(app)
        shutil.rmtree(build, ignore_errors=True)
    case.browser.stderr_log = case.path("shaar-stderr.log")
    case.browser.launch()


def allow_site(case: PromptCase, origin: str, page: str, seconds: float = 10) -> list[str]:
    """Allows this site in the sheet, and the app in macOS if it asks. Returns the names that macOS showed."""
    case.open(f"{origin}/notifications.html?name={page}", page)
    started = case.click_page(page, "ask")
    sheet = case.expect_sheet("asked", "Allow notifications?")
    case.check("the sheet names the site", case.names(sheet, origin), texts(sheet))
    case.press("Allow")
    case.check("the sheet closes", case.gone())
    asked = answer_macos(case, seconds)
    given = case.site.wait(page, "permission", since=started, timeout=10)
    case.shoot("allowed")
    case.check("the site may show notifications", given and given["data"]["permission"] == "granted",
               given and given["data"])
    return asked


def allow(case: PromptCase) -> None:
    early = [name for name in map(question_title, alerts(case)) if name]
    case.check("no macOS question at startup", not early, early)
    asked = allow_site(case, case.site.origin, PAGE)
    case.check("macOS asks about the app by its own name", asked == ["Shaar"], asked)
    system_log(case, "allowed")


def restart(case: PromptCase) -> None:
    if not case.browser.quit():
        raise BrowserError("The app did not quit")
    case.browser.stderr_log = case.path("shaar-stderr.log")
    case.browser.launch()


def after_settings(case: PromptCase) -> None:
    """The list of permissions in Settings asks macOS before the engine does. macOS can refuse the second one."""
    restart(case)
    open_settings(case.browser, "privacy")
    time.sleep(2)
    case.shoot("settings")
    close_settings(case.browser)
    from_page(case, "after-settings")


def after_another_site(case: PromptCase) -> None:
    """The app asks macOS when the user allows a site, which can be before the first notification."""
    restart(case)
    asked = allow_site(case, case.site.other_origin, "other-site", 3)
    case.check("macOS asks only once", not asked, asked)
    from_page(case, "after-another-site")


def wait_for_first_alert(case: PromptCase, title: str) -> tuple[str, object] | None:
    """Polls once for either the alert-helper permission prompt or the fallback notification banner."""
    def prompt_or_banner() -> tuple[str, object] | None:
        dismiss_tips_banners(case)
        if helper := helper_question(case):
            return ("helper", helper)
        if shown_banner := banner(case, title):
            return ("banner", shown_banner)
        return None

    return wait_until(prompt_or_banner, 20, 0.3)


def check_shown_once(case: PromptCase, page: str, shown_event: str, started: float) -> int:
    case.site.wait(page, shown_event, since=started, timeout=2)
    shown_events = case.site.events(page, shown_event, since=started)
    case.check("the site is told that the notification is shown", len(shown_events) == 1,
               {"shown": len(shown_events), "errors": case.site.events(page, "note-error", since=started)})
    return len(shown_events)


def notify(case: PromptCase, page: str, button: str, title: str, shown_event: str,
           clicks: tuple[str, str], alert_outcome: list[str] | None = None, *,
           permission_retained: bool = False) -> None:
    """Sends a notification from a tab that has been left, and clicks the banner."""
    case.browser.open(f"/notifications.html?name={page}", page)
    started = case.click_page(page, button)
    case.browser.open("/plain.html?name=other", "other")
    behind = case.site.state(page, timeout=2)
    case.check("the sending tab is behind another one", behind is not None and behind["hidden"], behind)
    immediate_fallback = False
    if button == "alert":
        arrived = wait_for_first_alert(case, title)
        if not arrived:
            case.check("first persistent alert outcome", False, "neither helper prompt nor fallback banner appeared")
            system_log(case, "banner")
            chromium_log(case, "first-alert")
            raise BrowserError("Neither the alert helper prompt nor the fallback banner appeared")
        kind, found = arrived
        if permission_retained:
            case.check("no new helper permission question after upgrade", kind != "helper")
        if kind == "helper":
            if alert_outcome is not None:
                alert_outcome.append(OUTCOME_HELPER_ALLOWED)
            case.check("first persistent alert outcome", True, OUTCOME_HELPER_ALLOWED)
            answer_question(case, str(found))
            shown = wait_until(lambda: banner(case, title), 15, 0.3)
        else:
            if alert_outcome is not None:
                alert_outcome.append(OUTCOME_HELPER_FALLBACK)
            outcome = "banner without new permission question" if permission_retained else OUTCOME_HELPER_FALLBACK
            case.check("first persistent alert outcome", True, outcome)
            if not permission_retained:
                case.check("fresh install requested helper permission", False, outcome)
            shown = found
            immediate_fallback = True
    else:
        shown = wait_until(lambda: banner(case, title), 15, 0.3)
    case.shoot("banner")
    if (immediate_fallback or button == "alert") and shown:
        # Click the first persistent alert immediately so click/tab-focus/shown are proven end-to-end;
        # persistence over 8 seconds is checked in second_persistent_alert (#4627).
        case.desktop.click(*center(shown["frame"]))
        case.check("the banner is on screen", shown, texts(shown))
    else:
        case.check("the banner is on screen", shown, texts(shown) if shown else "no banner")
        if not shown:
            system_log(case, "banner")
            if button == "alert":
                chromium_log(case, "first-alert")
            raise BrowserError("There is no banner to click")
        case.desktop.click(*center(shown["frame"]))
    clicked = case.site.wait(*clicks, since=started, timeout=8)
    time.sleep(1.5)
    case.shoot("clicked")
    case.check("the site learns of the click", clicked)
    if not clicked:
        system_log(case, "click")
    state = case.site.state(page, timeout=3)
    case.check("the click brings the sending tab to the front", state and not state["hidden"])
    check_shown_once(case, page, shown_event, started)
    keyboard = keyboard_after_click(case, page, title)
    case.check("the tab has the keyboard once the banner is gone", keyboard["banner gone"], keyboard)
    if button == "alert":
        system_log(case, "first-alert")
        chromium_log(case, "first-alert")


def keyboard_after_click(case: PromptCase, page: str, title: str) -> dict[str, bool]:
    """Whether a typed key reaches the page. A banner that stays keeps the keyboard."""
    found = {"banner still there": bool(banner(case, title))}
    close_alerts(case)
    time.sleep(1)
    found["banner gone"] = keyboard_reaches(case, page)
    if not found["banner gone"]:
        found["Command-L opens the address field"] = case.browser.address_field_opens()
        found["after Command-L and Escape"] = keyboard_reaches(case, page)
        case.browser.give_keyboard_back()
        found["after a click on the page"] = keyboard_reaches(case, page)
    return found


def from_page(case: PromptCase, page: str = "page-sender") -> None:
    notify(case, page, "from-page", "Real window page note", "note-show", (page, "note-click"))


def second_persistent_alert(case: PromptCase) -> None:
    """Sends a second persistent alert after Allow to verify whether macOS presents it as an alert or banner."""
    page = "second-alert"
    case.browser.open(f"/notifications.html?name={page}", page)
    sent = datetime.now()
    started = case.click_page(page, "alert")
    case.browser.open("/plain.html?name=other", "other")
    behind = case.site.state(page, timeout=2)
    case.check("the sending tab is behind another one", behind is not None and behind["hidden"], behind)

    def wait_banner() -> dict | None:
        dismiss_tips_banners(case)
        return banner(case, ALERT_TITLE)

    shown = wait_until(wait_banner, 20, 0.3)
    observed = datetime.now()
    case.shoot("banner")
    subrole = shown.get("subrole") if shown else None
    # A prior request cannot establish how this alert was delivered.
    case.check("the banner is on screen", shown,
               {"subrole": subrole, "texts": texts(shown)} if shown else "no banner")
    if not shown:
        system_log(case, "second-alert")
        chromium_log(case, "second-alert")
        raise BrowserError("There is no banner to click")
    rejection = alert_evidence(case, sent, observed)
    duration = "the second alert stays on screen until clicked"
    if rejection:
        case.desktop.click(*center(shown["frame"]))
    else:
        time.sleep(8)
        still_shown = banner(case, ALERT_TITLE)
        case.check(duration, still_shown,
                   {"subrole": still_shown.get("subrole") if still_shown else subrole})
        if not still_shown:
            check_shown_once(case, page, "note-show", started)
            system_log(case, "second-alert")
            chromium_log(case, "second-alert")
            return
        case.desktop.click(*center(still_shown["frame"]))
    clicked = case.site.wait(page, "note-click", since=started, timeout=8)
    time.sleep(1.5)
    case.shoot("clicked")
    case.check("the site learns of the click", clicked)
    if not clicked:
        system_log(case, "click")
    state = case.site.state(page, timeout=3)
    case.check("the click brings the sending tab to the front", state and not state["hidden"])
    count = check_shown_once(case, page, "note-show", started)
    if rejection and count == 1:
        case.not_tested(duration, {**rejection, "shown": count})
    elif rejection:
        case.check(duration, False, "The site did not receive exactly one delivery event")
    keyboard = keyboard_after_click(case, page, ALERT_TITLE)
    case.check("the tab has the keyboard once the banner is gone", keyboard["banner gone"], keyboard)
    system_log(case, "second-alert")
    chromium_log(case, "second-alert")


def run(browser: Browser, evidence: Evidence) -> None:
    def first_alert(case: PromptCase) -> None:
        notify(case, "first-alert", "alert", ALERT_TITLE, "note-show",
               ("first-alert", "note-click"))

    def from_worker(case: PromptCase) -> None:
        notify(case, "worker-sender", "from-worker", "Real window worker note", "worker-note-show",
               ("worker", "worker-note-click"))

    run_prompt_cases(browser, evidence, {
        "notification control": control,
        "notification permission": allow,
        "notification from a page": from_page,
        "first persistent alert": first_alert,
        "second persistent alert": second_persistent_alert,
        "notification from a worker": from_worker,
        "notification after Settings": after_settings,
        "notification after another site": after_another_site,
    })
