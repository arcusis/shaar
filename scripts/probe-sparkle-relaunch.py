#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Prove that Sparkle's Install and Relaunch quits a running Shaar and launches the update.

The runner installs a disposable copy of the test app (scripts/build-relaunch-test-app.sh) as
the old version, serves a signed newer copy from a loopback appcast, and launches the old app
with a probe-only Sparkle user driver (scripts/sparkle_relaunch_driver.m) that chooses Install
Update and then Install and Relaunch. Each case then requires, without any external kill:

- the old process exits within the bound after Install and Relaunch;
- its quit persisted the session and removed the clean-shutdown marker;
- the new version starts only after the old process ended, from the same path, keeps running
  and keeps the session;
- a cookie and a history visit made seconds before the update are still in the profile after
  the new version quits, so Chromium's own shutdown saved them.

Cases: `plain` restores two loopback tabs. `before-unload` also clicks the selected tab, whose
beforeunload handler then asks to stay, which kept the old app running in #3917; Shaar must ask
in its own update sheet, and the driver chooses Install and Relaunch. `not-now` chooses Not Now
instead: the old app must stay running and responsive with no Sparkle window left, and the update
must install when the app quits later (a quit event, whose ordinary page prompt the driver
answers Leave). "Warn before quitting" is on in all of them, so a relaunch that stops at that
confirmation fails too.

The fixtures use the engine-preview bundle identifier because only that identity honours
ShaarDataFolderName, so the run never touches a real profile. A unique data folder, fixture
Ed25519 key, low build numbers and the mock keychain keep each run isolated. Only an app with the
bridge's verification setting has the mock keychain, so the runner refuses any other. The preference
domain and the folders a run creates are journalled first and restored afterwards; a run that
was killed is cleaned up by the next one. Each case has one deadline and the whole run a budget, enforced
by an alarm. Windows stay hidden. Stdlib only.
"""

from __future__ import annotations

import argparse
import base64
from contextlib import contextmanager
import ctypes
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import sqlite3
import struct
import subprocess
import tempfile
import threading
import time
import uuid
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
DRIVER_SOURCE = ROOT / "scripts/sparkle_relaunch_driver.m"
SESSION_FIXTURE = ROOT / "Tests/Fixtures/Upgrade/session-v4.json"
TEST_APP = ROOT / "build/Shaar Relaunch Test.app"
# The bridge contains these names only when it was built with its verification setting.
TEST_BUILD_NAMES = (b"ShaarUseMockKeychain", b"SHAAR_ENGINE_TESTING")
FIXTURE_IDENTIFIER = "com.arcusis.browser.engine-preview"
SPARKLE_NAMESPACE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
OLD_BUILD, NEW_BUILD = 1, 2
TAB_PATHS = ("/tab-a", "/tab-b")
VISITED_PREFIX = "/visited"
PROBE_COOKIE = "shaar_relaunch_probe"
RECOVERY_JOURNAL = Path.home() / "Library/Application Support/Shaar Relaunch Probe Recovery.json"
INSTALL_WAIT_SECONDS = 60
MINIMUM_CASE_SECONDS = 60

# Ed25519 (RFC 8032) in pure Python, so the runner needs no third-party packages.
_P = 2**255 - 19
_Q = 2**252 + 27742317777372353535851937790883648493
_D = -121665 * pow(121666, _P - 2, _P) % _P
_SQRT_M1 = pow(2, (_P - 1) // 4, _P)


def _recover_x(y: int, sign: int) -> int:
    x2 = (y * y - 1) * pow(_D * y * y + 1, _P - 2, _P)
    x = pow(x2, (_P + 3) // 8, _P)
    if (x * x - x2) % _P:
        x = x * _SQRT_M1 % _P
    return _P - x if (x & 1) != sign else x


_GY = 4 * pow(5, _P - 2, _P) % _P
_GX = _recover_x(_GY, 0)
_BASE = (_GX, _GY, 1, _GX * _GY % _P)


def _add(a: tuple, b: tuple) -> tuple:
    first = (a[1] - a[0]) * (b[1] - b[0]) % _P
    second = (a[1] + a[0]) * (b[1] + b[0]) % _P
    third = 2 * a[3] * b[3] * _D % _P
    fourth = 2 * a[2] * b[2] % _P
    e, f, g, h = second - first, fourth - third, fourth + third, second + first
    return e * f % _P, g * h % _P, f * g % _P, e * h % _P


def _multiply(scalar: int, point: tuple) -> tuple:
    result = (0, 1, 1, 0)
    while scalar:
        if scalar & 1:
            result = _add(result, point)
        point = _add(point, point)
        scalar >>= 1
    return result


def _compress(point: tuple) -> bytes:
    inverse = pow(point[2], _P - 2, _P)
    x, y = point[0] * inverse % _P, point[1] * inverse % _P
    return (y | ((x & 1) << 255)).to_bytes(32, "little")


def _expand(seed: bytes) -> tuple[int, bytes]:
    digest = hashlib.sha512(seed).digest()
    scalar = int.from_bytes(digest[:32], "little")
    scalar &= (1 << 254) - 8
    scalar |= 1 << 254
    return scalar, digest[32:]


def ed25519_public_key(seed: bytes) -> bytes:
    return _compress(_multiply(_expand(seed)[0], _BASE))


def _hash_modq(prefix: bytes, path: Path | None, message: bytes) -> int:
    digest = hashlib.sha512(prefix)
    if path is None:
        digest.update(message)
    else:
        with path.open("rb") as source:
            for block in iter(lambda: source.read(1 << 20), b""):
                digest.update(block)
    return int.from_bytes(digest.digest(), "little") % _Q


def ed25519_sign(seed: bytes, message: bytes = b"", path: Path | None = None) -> bytes:
    """Sign `message`, or the file at `path` streamed, as Sparkle's sign_update does."""
    scalar, prefix = _expand(seed)
    public = _compress(_multiply(scalar, _BASE))
    nonce = _hash_modq(prefix, path, message)
    commitment = _compress(_multiply(nonce, _BASE))
    challenge = _hash_modq(commitment + public, path, message)
    return commitment + ((nonce + challenge * scalar) % _Q).to_bytes(32, "little")


def run(arguments: list[str], **options) -> str:
    return subprocess.run(arguments, check=True, capture_output=True, text=True, **options).stdout


def executable_path(app: Path) -> Path:
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    return app / "Contents/MacOS" / info["CFBundleExecutable"]


def uses_mock_keychain(app: Path) -> bool:
    """Whether the app was built with the setting that lets it use the mock keychain."""
    program = executable_path(app).read_bytes()
    return all(name in program for name in TEST_BUILD_NAMES)


def fixture_info(info: dict, *, build: int, public_key: str, data_folder: str) -> dict:
    """The Info.plist of one fixture bundle; only these keys differ from the source bundle."""
    return {
        **info,
        "CFBundleIdentifier": FIXTURE_IDENTIFIER,
        "CFBundleVersion": str(build),
        "CFBundleShortVersionString": f"0.0.{build}",
        "ShaarDataFolderName": data_folder,
        "ShaarCacheFolderName": data_folder,
        # UpdateFeed only starts Sparkle for an HTTPS feed. The loopback feed that the run
        # really uses is set in the preference domain, which Sparkle reads first.
        "SUFeedURL": "https://127.0.0.1/appcast.xml",
        "SUPublicEDKey": public_key,
        "SUEnableAutomaticChecks": False,
        "SUEnableInstallerLauncherService": True,
        "SUVerifyUpdateBeforeExtraction": True,
        "SUShowReleaseNotes": False,
        "NSAppTransportSecurity": {"NSAllowsArbitraryLoads": True},
        # Both copies ask for the mock keychain themselves: Launch Services starts the new one.
        "ShaarUseMockKeychain": True,
    }


def configure_bundle(app: Path, *, build: int, public_key: str, data_folder: str) -> None:
    path = app / "Contents/Info.plist"
    info = plistlib.loads(path.read_bytes())
    path.write_bytes(plistlib.dumps(fixture_info(
        info, build=build, public_key=public_key, data_folder=data_folder)))
    run(["codesign", "--force", "--timestamp=none", "--sign", "-", str(app)])
    run(["codesign", "--verify", "--deep", "--strict", str(app)])


def appcast(url: str, length: int, signature: str) -> bytes:
    ET.register_namespace("sparkle", SPARKLE_NAMESPACE)
    rss = ET.Element("rss", version="2.0")
    item = ET.SubElement(ET.SubElement(rss, "channel"), "item")
    ET.SubElement(item, "title").text = "Relaunch fixture update"
    ET.SubElement(item, f"{{{SPARKLE_NAMESPACE}}}version").text = str(NEW_BUILD)
    ET.SubElement(item, f"{{{SPARKLE_NAMESPACE}}}shortVersionString").text = f"0.0.{NEW_BUILD}"
    ET.SubElement(item, "enclosure", url=url, length=str(length), type="application/octet-stream",
                  attrib={f"{{{SPARKLE_NAMESPACE}}}edSignature": signature})
    return ET.tostring(rss, encoding="utf-8", xml_declaration=True)


def seeded_session(port: int) -> dict:
    session = json.loads(SESSION_FIXTURE.read_text())
    tabs = session["spaces"][0]["tabs"]
    for tab, path in zip(tabs, TAB_PATHS, strict=True):
        tab["url"] = f"http://127.0.0.1:{port}{path}"
    return session


def seeded_tab_ids(session: dict) -> set[str]:
    return {tab["id"] for space in session["spaces"] for tab in space["tabs"]}


def session_marker_pid(data: Path) -> int | None:
    """The PID in the app's clean-shutdown marker, or None when there is no readable marker."""
    try:
        return int((data / ".session-active").read_text().strip())
    except (OSError, ValueError):
        return None


def saved_tab_ids(data: Path) -> set[str]:
    """Tab IDs in the app's saved workspace, wherever the schema nests them."""
    try:
        document = json.loads((data / "workspace.json").read_text())
    except (OSError, ValueError):
        return set()
    found: set[str] = set()

    def walk(node: object, in_tabs: bool) -> None:
        if isinstance(node, dict):
            if in_tabs and isinstance(node.get("id"), str):
                found.add(node["id"].lower())
            for key, value in node.items():
                walk(value, key == "tabs")
        elif isinstance(node, list):
            for value in node:
                walk(value, in_tabs)

    walk(document, False)
    return found


def tab_page(path: str, guarded: bool) -> bytes:
    """A fixture tab. A seeded tab sets the probe cookie, then navigates to its visited page,
    which adds a history visit. A guarded visited page asks to stay on unload once a click
    activated it."""
    if path in TAB_PATHS:
        script = (f"<script>fetch('/cookie').finally(() => "
                  f"location.assign('{VISITED_PREFIX}{path}'));</script>")
    elif guarded:
        script = ("<script>addEventListener('beforeunload', event => {"
                  "event.preventDefault(); event.returnValue = ''; });</script>")
    else:
        script = ""
    return (f"<!doctype html><title>Relaunch fixture {path}</title>{script}"
            f"<body style='margin:0;height:100vh'><p>{path}</p></body>").encode()


def is_tab_path(path: str) -> bool:
    return path in TAB_PATHS or path in {VISITED_PREFIX + tab for tab in TAB_PATHS}


@contextmanager
def feed_server(archive: Path, signature: str, guarded: bool = False):
    requests: list[str] = []
    cookie_times: list[float] = []

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            requests.append(self.path)
            if self.path == "/cookie":
                cookie_times.append(time.time())
                self.send_response(204)
                # Persistent, so Chromium keeps it on disk; it commits cookies about every
                # 30 seconds, so one set just before the update survives only a clean shutdown.
                self.send_header("Set-Cookie", f"{PROBE_COOKIE}=1; Max-Age=86400; Path=/")
                self.end_headers()
                return
            if self.path == "/appcast.xml":
                port = self.server.server_port
                body = appcast(f"http://127.0.0.1:{port}/update.zip", archive.stat().st_size,
                               signature)
            elif is_tab_path(self.path):
                body = tab_page(self.path, guarded)
            elif self.path != "/update.zip":
                self.send_error(404)
                return
            else:
                body = None
            self.send_response(200)
            if body is None:
                self.send_header("Content-Length", str(archive.stat().st_size))
                self.end_headers()
                with archive.open("rb") as source:
                    shutil.copyfileobj(source, self.wfile)
                return
            kind = "application/xml" if self.path == "/appcast.xml" else "text/html"
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield server.server_port, requests, cookie_times
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)


def export_preferences() -> bytes | None:
    exported = subprocess.run(["defaults", "export", FIXTURE_IDENTIFIER, "-"], capture_output=True)
    return exported.stdout if exported.returncode == 0 and exported.stdout else None


def write_preference(key: str, kind: str, value: str) -> None:
    run(["defaults", "write", FIXTURE_IDENTIFIER, key, kind, value])


def restore_preferences(snapshot: bytes | None) -> None:
    """Put the whole domain back as it was, dropping keys the fixture app wrote too."""
    subprocess.run(["defaults", "delete", FIXTURE_IDENTIFIER], capture_output=True)
    if snapshot is not None:
        subprocess.run(["defaults", "import", FIXTURE_IDENTIFIER, "-"], input=snapshot,
                       capture_output=True, check=True)


def removable_paths(paths: list[str]) -> list[Path]:
    """Journalled paths that a run may remove: its own data folders and temporary directory."""
    library = Path.home() / "Library"
    allowed = []
    for raw in paths:
        path = Path(raw)
        owned_data = path.parent in {library / "Application Support", library / "Caches"} and \
            path.name.startswith("Shaar Relaunch Probe ")
        identity = path.parent in {library / "Caches", library / "HTTPStorages"} and \
            path.name == FIXTURE_IDENTIFIER
        temporary = path.name.startswith("shaar-relaunch-") and \
            path.parent == Path(tempfile.gettempdir()).resolve()
        if owned_data or identity or temporary:
            allowed.append(path)
    return allowed


class RunJournal:
    """Records what a case changes before it changes it, so even a killed run is undone."""

    def __init__(self, path: Path = RECOVERY_JOURNAL):
        self.path = path

    def begin(self, paths: list[Path]) -> None:
        snapshot = export_preferences()
        document = {"preferences": base64.b64encode(snapshot).decode() if snapshot else None,
                    "paths": [str(path) for path in paths]}
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.path.write_text(json.dumps(document, indent=2) + "\n")

    def undo(self) -> bool:
        try:
            document = json.loads(self.path.read_text())
        except FileNotFoundError:
            return False
        except ValueError:
            document = {}
        snapshot = document.get("preferences")
        restore_preferences(base64.b64decode(snapshot) if snapshot else None)
        for path in removable_paths(document.get("paths", [])):
            shutil.rmtree(path, ignore_errors=True)
        self.path.unlink(missing_ok=True)
        return True


def process_paths() -> dict[int, str]:
    listing = subprocess.check_output(["ps", "-axo", "pid=,comm="], text=True)
    processes = {}
    for line in listing.splitlines():
        fields = line.strip().split(maxsplit=1)
        if len(fields) == 2 and fields[0].isdigit():
            processes[int(fields[0])] = fields[1]
    return processes


def owned_pids(root: Path) -> list[int]:
    prefix = str(root.resolve()) + "/"
    return [pid for pid, path in process_paths().items() if path.startswith(prefix)]


def stop_exact(pid: int, reason: str) -> None:
    print(f"Stopping owned PID {pid}: {reason}", flush=True)
    try:
        os.kill(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


class Deadline:
    def __init__(self, seconds: float):
        self.end = time.monotonic() + seconds

    def remaining(self, cap: float | None = None) -> float:
        left = max(0.0, self.end - time.monotonic())
        return left if cap is None else min(cap, left)


def process_start(pid: int) -> tuple[int, float] | None:
    """(pid, start time) from the kernel's BSD process info; None once the process is gone."""
    info = ctypes.create_string_buffer(136)  # struct proc_bsdinfo
    pidinfo = ctypes.CDLL("/usr/lib/libproc.dylib").proc_pidinfo
    pidinfo.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_uint64, ctypes.c_void_p, ctypes.c_int]
    if pidinfo(pid, 3, 0, info, len(info)) != len(info):  # 3 is PROC_PIDTBSDINFO
        return None
    seconds, microseconds = struct.unpack_from("<QQ", info, 120)
    return struct.unpack_from("<I", info, 12)[0], seconds + microseconds / 1e6


def copy_database(database: Path, destination: Path) -> Path:
    for suffix in ("", "-journal", "-wal", "-shm"):
        source = database.with_name(database.name + suffix)
        if source.exists():
            shutil.copyfile(source, destination / source.name)
    return destination / database.name


def profile_rows(chromium: Path, name: str, query: str) -> int:
    """Matching rows across every profile's `name` database, read from copies; Chromium
    replays its journal when a copy is opened, as it would at launch."""
    count = 0
    for database in sorted(chromium.rglob(name)) if chromium.is_dir() else []:
        if not database.is_file():
            continue
        with tempfile.TemporaryDirectory() as temporary:
            copy = copy_database(database, Path(temporary))
            try:
                with sqlite3.connect(copy) as connection:
                    count += connection.execute(query).fetchone()[0]
            except sqlite3.Error:
                continue
    return count


def profile_keeps_probe_data(chromium: Path) -> dict:
    cookie = f"SELECT count(*) FROM cookies WHERE name = '{PROBE_COOKIE}'"
    visit = f"SELECT count(*) FROM urls WHERE url LIKE '%{VISITED_PREFIX}/tab-%'"
    return {"cookie": profile_rows(chromium, "Cookies", cookie) > 0,
            "history": profile_rows(chromium, "History", visit) > 0}


def wait_for(predicate, timeout: float, interval: float = 0.1):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(interval)
    return predicate()


def driver_events(log: Path) -> list[str]:
    try:
        return log.read_text().splitlines()
    except OSError:
        return []


def event_time(log: Path, event: str, after: float | None = None) -> float | None:
    """The first time the driver logged `event`, at or after `after` when given."""
    for line in driver_events(log):
        stamp, _, rest = line.partition(" ")
        if rest.split(" ", 1)[-1].startswith(event) and (after is None or float(stamp) >= after):
            return float(stamp)
    return None


def event_line(log: Path, event: str) -> str | None:
    for line in driver_events(log):
        rest = line.partition(" ")[2].split(" ", 1)[-1]
        if rest.startswith(event):
            return rest
    return None


def compile_driver(work: Path) -> Path:
    library = work / "relaunch-driver.dylib"
    run(["xcrun", "clang", "-fobjc-arc", "-dynamiclib", "-framework", "AppKit",
         str(DRIVER_SOURCE), "-o", str(library)])
    run(["codesign", "--force", "--timestamp=none", "--sign", "-", str(library)])
    return library


def quit_politely(pid: int) -> None:
    """Send the Apple quit event Sparkle and the Dock send, through NSRunningApplication."""
    script = ("ObjC.import('AppKit');"
              f"$.NSRunningApplication.runningApplicationWithProcessIdentifier({pid}).terminate")
    try:
        subprocess.run(["osascript", "-l", "JavaScript", "-e", script], capture_output=True,
                       timeout=20)
    except subprocess.TimeoutExpired:
        print(f"The quit event to PID {pid} timed out", flush=True)


def evaluate_update_sheet(result: dict) -> list[str]:
    """Failures of Shaar's own update sheet, and after Not Now, of the app that stays."""
    answer = result.get("updateSheetAnswer")
    if not answer or not result.get("installAndRelaunchAt"):
        return []
    if not result.get("updateSheetPressedAt"):
        prompt = " (the page's own prompt was shown instead)" if result.get("pagePromptInstead") \
            else ""
        return [f"Shaar's update sheet never asked about the beforeunload page{prompt}"]
    if answer != "not-now":
        if "app runtime-quit-without-beforeunload started=1" not in \
                " ".join(result.get("driverEvents", [])):
            return ["Install and Relaunch in the update sheet did not quit without the page "
                    "prompts"]
        return []
    failures = []
    if not result.get("oldAliveAfterNotNow"):
        failures.append(f"the old app did not keep running for {result['exitBoundSeconds']:g} s "
                        "after Not Now")
    if not result.get("quitCancelledAfterNotNow"):
        failures.append("Not Now did not cancel the quit")
    after = result.get("afterNotNow") or ""
    if "alive" not in after:
        failures.append("the old app's main thread did not answer after Not Now")
    elif result.get("interface") == "standard" and "sparkle-windows=0" not in after:
        # The headless driver replaces Sparkle's windows, so only the standard interface can
        # leave one on screen.
        failures.append(f"a Sparkle window was still shown after Not Now ({after})")
    if not result.get("laterQuitAt"):
        failures.append("the later quit was never sent")
    return failures


def evaluate(result: dict) -> list[str]:
    """Failures for one case; an empty list means the update relaunched the app correctly."""
    failures = []
    events = " ".join(result.get("driverEvents", []))
    if result.get("beforeUnloadPage") and "driver activate-page view=" not in events:
        failures.append("the beforeunload page never received its click")
    failures += evaluate_update_sheet(result)
    quit_by = "the later quit" if result.get("updateSheetAnswer") == "not-now" \
        else "Install and Relaunch"
    if not result.get("installAndRelaunchAt"):
        failures.append("Sparkle never offered Install and Relaunch")
    elif not result.get("oldExitedWithoutKill"):
        failures.append(f"the old app did not quit within {result['exitBoundSeconds']:g} s of "
                        f"{quit_by}")
    if result.get("markerAfterOldExit"):
        failures.append("the old app's quit left the clean-shutdown marker")
    if not result.get("oldQuitKeptSession"):
        failures.append("the old app's quit did not persist the seeded session")
    if result.get("installedBuild") != str(NEW_BUILD):
        failures.append("the installed bundle is not the new build")
    if not result.get("newPid"):
        failures.append("the new version did not launch")
        return failures
    if not result.get("newStartedAfterOldExit"):
        failures.append("the new version started before the old process ended")
    if not result.get("newAliveAfterLaunch"):
        failures.append("the new version did not stay running")
    elif not result.get("newKeptSession"):
        failures.append("the new version did not keep the seeded session")
    if not result.get("cookieSetAt"):
        failures.append("the fixture page never set its cookie")
    kept = result.get("profileAfterNewQuit", {})
    if not kept.get("cookie"):
        failures.append("the cookie set before the update did not survive into the new version")
    if not kept.get("history"):
        failures.append("the history visit before the update did not survive into the new "
                        "version")
    return failures


def old_exit_time(log: Path, waited: float | None) -> float | None:
    """When the old process ended: its own last log line, else when the runner saw it end."""
    logged = event_time(log, "process exit")
    return min(value for value in (logged, waited) if value) if logged or waited else None


def hold_after_not_now(old: subprocess.Popen, log: Path, result: dict, exit_bound: float,
                       deadline: Deadline) -> float | None:
    """After Not Now the old app must stay; then quit it as the user would later. Returns when
    that later quit was sent, or None."""
    not_now = result.get("updateSheetPressedAt")
    if not not_now:
        return None
    time.sleep(deadline.remaining(max(0.0, not_now + exit_bound - time.time())))
    result["oldAliveAfterNotNow"] = old.poll() is None
    result["quitCancelledAfterNotNow"] = bool(
        event_time(log, "engine engine.quitCancelled", after=not_now))
    result["afterNotNow"] = event_line(log, "driver after-not-now")
    if old.poll() is not None:
        return None
    later = time.time()
    quit_politely(old.pid)
    result["laterQuitAt"] = later
    return later


def wait_for_update_sheet(log: Path, answer: str, result: dict, deadline: Deadline) -> None:
    title = "Install and Relaunch" if answer == "install" else "Not Now"
    result["updateSheetPressedAt"] = wait_for(
        lambda: event_time(log, f'driver update-sheet pressed "{title}"')
        or event_time(log, "driver update-sheet missing"), deadline.remaining(40), 0.2)
    if not event_time(log, f'driver update-sheet pressed "{title}"'):
        result["updateSheetPressedAt"] = None
        result["pagePromptInstead"] = bool(event_time(log, "driver update-sheet missing "
                                                           "page-prompt=1"))


def run_probe(old_app: Path, new_app: Path, evidence: Path, exit_bound: float,
              interface: str, answer: str | None, deadline: Deadline) -> dict:
    guarded = answer is not None
    result: dict = {"exitBoundSeconds": exit_bound, "interface": interface,
                    "beforeUnloadPage": guarded, "updateSheetAnswer": answer}
    data_folder = f"Shaar Relaunch Probe {uuid.uuid4().hex[:12]}"
    data = Path.home() / "Library/Application Support" / data_folder
    cache = Path.home() / "Library/Caches" / data_folder
    # Sparkle and URL loading cache under the bundle identifier; remove what this run creates.
    identity_folders = [Path.home() / "Library" / area / FIXTURE_IDENTIFIER
                        for area in ("Caches", "HTTPStorages")]
    created_folders = [folder for folder in identity_folders if not folder.exists()]
    work = Path(tempfile.mkdtemp(prefix="shaar-relaunch-")).resolve()
    journal = RunJournal()
    journal.begin([data, cache, *created_folders, work])
    print(f"Work directory: {work}; data folder: {data}", flush=True)
    installed = work / "install/Shaar.app"
    candidate = work / "candidate/Shaar.app"
    log = evidence / "driver.log"
    chromium = data / "Chromium"
    old = None
    try:
        run(["ditto", str(old_app), str(installed)])
        run(["ditto", str(new_app), str(candidate)])
        seed = os.urandom(32)
        public_key = base64.b64encode(ed25519_public_key(seed)).decode()
        configure_bundle(installed, build=OLD_BUILD, public_key=public_key, data_folder=data_folder)
        configure_bundle(candidate, build=NEW_BUILD, public_key=public_key, data_folder=data_folder)
        archive = work / "update.zip"
        run(["ditto", "-c", "-k", "--keepParent", str(candidate), str(archive)])
        signature = base64.b64encode(ed25519_sign(seed, path=archive)).decode()
        library = compile_driver(work)
        with feed_server(archive, signature, guarded) as (port, requests, cookie_times):
            session = seeded_session(port)
            expected_tabs = {value.lower() for value in seeded_tab_ids(session)}
            data.mkdir(parents=True)
            (data / "session.json").write_text(json.dumps(session, indent=2))
            write_preference("SUFeedURL", "-string", f"http://127.0.0.1:{port}/appcast.xml")
            write_preference("SUEnableAutomaticChecks", "-bool", "NO")
            write_preference("SUHasLaunchedBefore", "-bool", "YES")
            # An update relaunch must never stop at the Cmd-Q confirmation.
            write_preference("settingsWarnBeforeQuit", "-bool", "YES")
            executable = executable_path(installed)
            environment = dict(os.environ, DYLD_INSERT_LIBRARIES=str(library),
                               SHAAR_RELAUNCH_PROBE_LOG=str(log),
                               SHAAR_RELAUNCH_PROBE_INTERFACE=interface)
            if guarded:
                environment["SHAAR_RELAUNCH_PROBE_ACTIVATE"] = "1"
                environment["SHAAR_RELAUNCH_PROBE_UPDATE_SHEET"] = answer
            with (evidence / "old-app.log").open("wb") as output:
                old = subprocess.Popen([str(executable)], env=environment, stdout=output,
                                       stderr=subprocess.STDOUT, start_new_session=True)
            print(f"Old app PID: {old.pid}", flush=True)
            result["oldPid"] = old.pid
            requested = wait_for(lambda: event_time(log, "driver install-and-relaunch"),
                                 deadline.remaining(INSTALL_WAIT_SECONDS), 0.2)
            result["installAndRelaunchAt"] = requested
            quit_at = requested
            if requested and guarded:
                wait_for_update_sheet(log, answer, result, deadline)
            if requested and answer == "not-now":
                quit_at = hold_after_not_now(old, log, result, exit_bound, deadline)
            waited = None
            if quit_at:
                try:
                    old.wait(timeout=deadline.remaining(
                        max(0.0, quit_at + exit_bound - time.time())))
                    waited = time.time()
                    result["oldExitedWithoutKill"] = True
                    result["oldExitSeconds"] = round(waited - quit_at, 2)
                    result["oldExitStatus"] = old.returncode
                except subprocess.TimeoutExpired:
                    result["oldExitedWithoutKill"] = False
            if old.poll() is None:
                sample = evidence / "old-app-sample.txt"
                subprocess.run(["sample", str(old.pid), "3", "-file", str(sample)],
                               capture_output=True)
                stop_exact(old.pid, "old app still running after the exit bound")
                old.wait(timeout=30)
                waited = time.time()
            result["oldExitedAt"] = old_exit_time(log, waited)
            result["cookieSetAt"] = cookie_times[-1] if cookie_times else None
            # Sparkle can start build 2 before this runner reaps the old process, and build 2
            # writes its own marker at launch. Only the old process's marker counts.
            result["markerAfterOldExit"] = session_marker_pid(data) == old.pid
            result["oldQuitKeptSession"] = expected_tabs <= saved_tab_ids(data)
            result["profileAfterOldExit"] = profile_keeps_probe_data(chromium)
            installed_path = str(executable.resolve())
            new_pid = wait_for(lambda: next(
                (pid for pid, path in process_paths().items()
                 if path == installed_path and pid != old.pid), None),
                deadline.remaining(90), 0.25)
            result["newPid"] = new_pid
            result["installedBuild"] = plistlib.loads(
                (installed / "Contents/Info.plist").read_bytes()).get("CFBundleVersion")
            if new_pid:
                print(f"New app PID: {new_pid}", flush=True)
                started = process_start(new_pid)
                result["newStartedAt"] = started[1] if started else None
                result["newStartedAfterOldExit"] = bool(
                    started and result["oldExitedAt"] and started[1] > result["oldExitedAt"])
                time.sleep(deadline.remaining(10))
                result["newAliveAfterLaunch"] = new_pid in process_paths()
                result["newKeptSession"] = expected_tabs <= saved_tab_ids(data)
                quit_politely(new_pid)
                result["newQuitBySystemEvent"] = bool(wait_for(
                    lambda: new_pid not in process_paths(), deadline.remaining(20), 0.25))
                result["newQuitKeptSession"] = expected_tabs <= saved_tab_ids(data)
                if result["newQuitBySystemEvent"]:
                    result["profileAfterNewQuit"] = profile_keeps_probe_data(chromium)
            result["feedRequests"] = sorted(set(requests))
    finally:
        for pid in owned_pids(work):
            stop_exact(pid, "owned fixture process left after the run")
        if old and old.poll() is None:
            stop_exact(old.pid, "old app left after the run")
        for path in (installed, candidate):
            subprocess.run(["/System/Library/Frameworks/CoreServices.framework/Frameworks/"
                            "LaunchServices.framework/Support/lsregister", "-u", str(path)],
                           capture_output=True)
        if (data / "workspace.json").exists():
            shutil.copyfile(data / "workspace.json", evidence / "workspace-after.json")
        journal.undo()
    result["driverEvents"] = driver_events(log)
    return result


# The answer the driver gives Shaar's update sheet; plain has no page that asks.
CASES = {"plain": None, "before-unload": "install", "not-now": "not-now"}


class BudgetExceeded(Exception):
    pass


def on_alarm(*_):
    raise BudgetExceeded("the run exceeded its budget")


def run_case(case: str, options, old_app: Path, new_app: Path, evidence: Path,
             budget: Deadline) -> dict:
    directory = evidence / case
    directory.mkdir(parents=True, exist_ok=True)
    seconds = budget.remaining(options.case_timeout)
    if seconds < MINIMUM_CASE_SECONDS:
        result = {"failures": ["skipped: the run budget is spent"]}
    else:
        try:
            result = run_probe(old_app, new_app, directory, options.exit_bound,
                               options.interface, CASES[case], Deadline(seconds))
            result["failures"] = evaluate(result)
        except Exception as error:  # the report must still name the case
            result = {"failures": [f"probe error: {error}"]}
    result.update(case=case, passed=not result["failures"])
    (directory / "report.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--app", type=Path, default=TEST_APP,
                        help="test app installed as the old version")
    parser.add_argument("--new-app", type=Path,
                        help="bundle served as the update (default: the --app bundle)")
    parser.add_argument("--evidence", type=Path)
    parser.add_argument("--case", action="append", choices=tuple(CASES),
                        help="plain: an ordinary session; before-unload: the selected tab asks "
                             "to stay on unload after a click, and Shaar's update sheet is "
                             "answered Install and Relaunch; not-now: the same sheet is "
                             "answered Not Now, and the update installs at a later quit. "
                             "Repeat to select several; default: all")
    parser.add_argument("--exit-bound", type=float, default=10.0,
                        help="seconds the old app may take to quit after Install and Relaunch")
    parser.add_argument("--case-timeout", type=float, default=180.0,
                        help="deadline for one case, from copying the bundles to the last check")
    parser.add_argument("--budget", type=float, default=600.0,
                        help="seconds for the whole run; an alarm stops it soon after")
    parser.add_argument("--report-only", action="store_true",
                        help="report failures as CI warnings and exit 0")
    parser.add_argument("--blocking", action="append", choices=tuple(CASES), default=[],
                        help="a case whose failure still fails the run under --report-only; "
                             "repeat for several")
    parser.add_argument("--interface", choices=("headless", "standard"), default="headless",
                        help="headless replaces Sparkle's alerts with an off-screen driver; "
                             "standard keeps them visible and presses their buttons in process")
    options = parser.parse_args()
    old_app = options.app.resolve()
    new_app = (options.new_app or options.app).resolve()
    for app in (old_app, new_app):
        if not (app / "Contents/Frameworks/Chromium Framework.framework").is_dir():
            parser.error(f"not an engine-bundled Shaar.app: {app}")
        if not uses_mock_keychain(app):
            parser.error(f"this app would use the login keychain: {app}; "
                         "build the test app with scripts/build-relaunch-test-app.sh")
    running = subprocess.run(["lsappinfo", "find", f"bundleid={FIXTURE_IDENTIFIER}"],
                             capture_output=True, text=True).stdout.strip()
    if running:
        parser.error("a Shaar Engine Preview is running; the fixture shares its identity")
    if RunJournal().undo():
        print("Restored the preferences and folders of an earlier run that did not finish",
              flush=True)
    evidence = options.evidence or Path(tempfile.mkdtemp(prefix="shaar-relaunch-evidence-"))
    budget = Deadline(options.budget)
    signal.signal(signal.SIGALRM, on_alarm)
    signal.alarm(int(options.budget) + 60)
    results = []
    try:
        for case in options.case or tuple(CASES):
            result = run_case(case, options, old_app, new_app, evidence, budget)
            results.append(result)
            for line in result.get("driverEvents", []):
                print(f"  {line}")
            quit_time = result.get("oldExitSeconds")
            quit_by = "the later quit" if case == "not-now" else "Install and Relaunch"
            detail = f"old app quit {quit_time} s after {quit_by}" if quit_time else ""
            status = "PASS" if result["passed"] else "FAIL: " + "; ".join(result["failures"])
            print(f"Sparkle relaunch {case}: {status} {detail}".rstrip(), flush=True)
            if options.report_only and not result["passed"]:
                level = "error" if case in options.blocking else "warning"
                print(f"::{level} title=Sparkle relaunch {case}::"
                      + "; ".join(result["failures"]), flush=True)
    finally:
        signal.alarm(0)
    print(f"Evidence: {evidence}")
    return exit_status(results, options.report_only, options.blocking)


def exit_status(results: list[dict], report_only: bool, blocking: list[str]) -> int:
    """1 when a case failed that counts: any case, or under report-only the blocking ones."""
    counted = [result for result in results
               if not report_only or result["case"] in blocking]
    return 0 if all(result["passed"] for result in counted) else 1


if __name__ == "__main__":
    raise SystemExit(main())
