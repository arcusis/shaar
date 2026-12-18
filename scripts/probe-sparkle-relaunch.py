#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Prove that Sparkle's Install and Relaunch quits a running Shaar and launches the update.

The runner installs a disposable copy of an engine-bundled Shaar.app as the old version,
serves a signed newer copy from a loopback appcast, and launches the old app with a
probe-only Sparkle user driver (scripts/sparkle_relaunch_driver.m) that chooses Install
Update and then Install and Relaunch. Each case then requires, without any external kill:

- the old process exits within the bound after Install and Relaunch;
- its quit persisted the session and removed the clean-shutdown marker;
- the new version launches from the same path, keeps running and keeps the session.

Cases: `plain` restores two loopback tabs; `before-unload` also clicks the selected tab, whose
beforeunload handler then asks to stay, which kept the old app running in #3917. "Warn before
quitting" is on in both, so a relaunch that stops at that confirmation fails too.

The fixtures use the engine-preview bundle identifier because only that identity honours
ShaarDataFolderName, so the run never touches a real profile. A unique data folder, fixture
Ed25519 key, low build numbers and the mock keychain keep each run isolated. The preference
domain is exported first and restored afterwards. Windows stay hidden. Stdlib only.
"""

from __future__ import annotations

import argparse
import base64
from contextlib import contextmanager
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import tempfile
import threading
import time
import uuid
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
DRIVER_SOURCE = ROOT / "scripts/sparkle_relaunch_driver.m"
SESSION_FIXTURE = ROOT / "Tests/Fixtures/Upgrade/session-v4.json"
FIXTURE_IDENTIFIER = "com.arcusis.browser.engine-preview"
SPARKLE_NAMESPACE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
OLD_BUILD, NEW_BUILD = 1, 2
TAB_PATHS = ("/tab-a", "/tab-b")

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
        # The relaunched app starts through Launch Services, so the mock keychain request
        # travels in the bundle rather than the runner's environment.
        "LSEnvironment": {"SHAAR_ENGINE_TESTING": "1"},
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
    """A fixture tab. A guarded page asks to stay on unload once a click activated it."""
    guard = ("<script>addEventListener('beforeunload', event => {"
             "event.preventDefault(); event.returnValue = ''; });</script>") if guarded else ""
    return (f"<!doctype html><title>Relaunch fixture {path}</title>{guard}"
            f"<body style='margin:0;height:100vh'><p>{path}</p></body>").encode()


@contextmanager
def feed_server(archive: Path, signature: str, guarded: bool = False):
    requests: list[str] = []

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            requests.append(self.path)
            if self.path == "/appcast.xml":
                port = self.server.server_port
                body = appcast(f"http://127.0.0.1:{port}/update.zip", archive.stat().st_size,
                               signature)
            elif self.path in TAB_PATHS:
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
        yield server.server_port, requests
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)


class PreferenceDomain:
    """Exports the fixture identity's preferences and restores them exactly afterwards."""

    def __init__(self, backup: Path):
        self.backup = backup
        self.existed = subprocess.run(["defaults", "export", FIXTURE_IDENTIFIER, str(backup)],
                                      capture_output=True).returncode == 0

    def write(self, key: str, kind: str, value: str) -> None:
        run(["defaults", "write", FIXTURE_IDENTIFIER, key, kind, value])

    def restore(self) -> None:
        subprocess.run(["defaults", "delete", FIXTURE_IDENTIFIER], capture_output=True)
        if self.existed:
            run(["defaults", "import", FIXTURE_IDENTIFIER, str(self.backup)])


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


def event_time(log: Path, event: str) -> float | None:
    for line in driver_events(log):
        stamp, _, rest = line.partition(" ")
        if rest.split(" ", 1)[-1].startswith(event):
            return float(stamp)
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


def evaluate(result: dict) -> list[str]:
    """Failures for one case; an empty list means the update relaunched the app correctly."""
    failures = []
    events = " ".join(result.get("driverEvents", []))
    if result.get("beforeUnloadPage") and "driver activate-page view=" not in events:
        failures.append("the beforeunload page never received its click")
    if not result.get("installAndRelaunchAt"):
        failures.append("Sparkle never offered Install and Relaunch")
    elif not result.get("oldExitedWithoutKill"):
        failures.append(f"the old app did not quit within {result['exitBoundSeconds']:g} s of "
                        "Install and Relaunch")
    if result.get("markerAfterOldExit"):
        failures.append("the old app's quit left the clean-shutdown marker")
    if not result.get("oldQuitKeptSession"):
        failures.append("the old app's quit did not persist the seeded session")
    if result.get("installedBuild") != str(NEW_BUILD):
        failures.append("the installed bundle is not the new build")
    if not result.get("newPid"):
        failures.append("the new version did not launch")
    elif not result.get("newAliveAfterLaunch"):
        failures.append("the new version did not stay running")
    elif not result.get("newKeptSession"):
        failures.append("the new version did not keep the seeded session")
    return failures


def run_probe(old_app: Path, new_app: Path, evidence: Path, exit_bound: float,
              interface: str, guarded: bool) -> dict:
    result: dict = {"exitBoundSeconds": exit_bound, "interface": interface,
                    "beforeUnloadPage": guarded}
    data_folder = f"Shaar Relaunch Probe {uuid.uuid4().hex[:12]}"
    data = Path.home() / "Library/Application Support" / data_folder
    cache = Path.home() / "Library/Caches" / data_folder
    # Sparkle and URL loading cache under the bundle identifier; remove what this run creates.
    identity_folders = [Path.home() / "Library" / area / FIXTURE_IDENTIFIER
                        for area in ("Caches", "HTTPStorages")]
    created_folders = [folder for folder in identity_folders if not folder.exists()]
    work = Path(tempfile.mkdtemp(prefix="shaar-relaunch-")).resolve()
    print(f"Work directory: {work}; data folder: {data}", flush=True)
    preferences = PreferenceDomain(work / "preferences-backup.plist")
    installed = work / "install/Shaar.app"
    candidate = work / "candidate/Shaar.app"
    log = evidence / "driver.log"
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
        with feed_server(archive, signature, guarded) as (port, requests):
            session = seeded_session(port)
            expected_tabs = {value.lower() for value in seeded_tab_ids(session)}
            data.mkdir(parents=True)
            (data / "session.json").write_text(json.dumps(session, indent=2))
            preferences.write("SUFeedURL", "-string", f"http://127.0.0.1:{port}/appcast.xml")
            preferences.write("SUEnableAutomaticChecks", "-bool", "NO")
            preferences.write("SUHasLaunchedBefore", "-bool", "YES")
            # An update relaunch must never stop at the Cmd-Q confirmation.
            preferences.write("settingsWarnBeforeQuit", "-bool", "YES")
            executable = installed / "Contents/MacOS" / plistlib.loads(
                (installed / "Contents/Info.plist").read_bytes())["CFBundleExecutable"]
            environment = dict(os.environ, DYLD_INSERT_LIBRARIES=str(library),
                               SHAAR_RELAUNCH_PROBE_LOG=str(log), SHAAR_ENGINE_TESTING="1",
                               SHAAR_RELAUNCH_PROBE_INTERFACE=interface)
            if guarded:
                environment["SHAAR_RELAUNCH_PROBE_ACTIVATE"] = "1"
            with (evidence / "old-app.log").open("wb") as output:
                old = subprocess.Popen([str(executable)], env=environment, stdout=output,
                                       stderr=subprocess.STDOUT, start_new_session=True)
            print(f"Old app PID: {old.pid}", flush=True)
            result["oldPid"] = old.pid
            requested = wait_for(lambda: event_time(log, "driver install-and-relaunch"), 240, 0.2)
            result["installAndRelaunchAt"] = requested
            if requested:
                try:
                    old.wait(timeout=max(0.0, requested + exit_bound - time.time()))
                    result["oldExitedWithoutKill"] = True
                    result["oldExitSeconds"] = round(time.time() - requested, 2)
                    result["oldExitStatus"] = old.returncode
                except subprocess.TimeoutExpired:
                    result["oldExitedWithoutKill"] = False
            if old.poll() is None:
                sample = evidence / "old-app-sample.txt"
                subprocess.run(["sample", str(old.pid), "3", "-file", str(sample)],
                               capture_output=True)
                stop_exact(old.pid, "old app still running after the exit bound")
                old.wait(timeout=30)
            result["markerAfterOldExit"] = (data / ".session-active").exists()
            result["oldQuitKeptSession"] = expected_tabs <= saved_tab_ids(data)
            installed_path = str(executable.resolve())
            new_pid = wait_for(lambda: next(
                (pid for pid, path in process_paths().items()
                 if path == installed_path and pid != old.pid), None), 90, 0.25)
            result["newPid"] = new_pid
            result["installedBuild"] = plistlib.loads(
                (installed / "Contents/Info.plist").read_bytes()).get("CFBundleVersion")
            if new_pid:
                print(f"New app PID: {new_pid}", flush=True)
                time.sleep(10)
                result["newAliveAfterLaunch"] = new_pid in process_paths()
                result["newKeptSession"] = expected_tabs <= saved_tab_ids(data)
                quit_politely(new_pid)
                result["newQuitBySystemEvent"] = bool(wait_for(
                    lambda: new_pid not in process_paths(), 20, 0.25))
                result["newQuitKeptSession"] = expected_tabs <= saved_tab_ids(data)
            result["feedRequests"] = sorted(set(requests))
    finally:
        for pid in owned_pids(work):
            stop_exact(pid, "owned fixture process left after the run")
        if old and old.poll() is None:
            stop_exact(old.pid, "old app left after the run")
        preferences.restore()
        for path in (installed, candidate):
            subprocess.run(["/System/Library/Frameworks/CoreServices.framework/Frameworks/"
                            "LaunchServices.framework/Support/lsregister", "-u", str(path)],
                           capture_output=True)
        if (data / "workspace.json").exists():
            shutil.copyfile(data / "workspace.json", evidence / "workspace-after.json")
        for folder in (data, cache, *created_folders):
            shutil.rmtree(folder, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)
    result["driverEvents"] = driver_events(log)
    return result


CASES = {"plain": False, "before-unload": True}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--app", type=Path, default=ROOT / "build/Shaar.app",
                        help="engine-bundled Shaar.app installed as the old version")
    parser.add_argument("--new-app", type=Path,
                        help="bundle served as the update (default: the --app bundle)")
    parser.add_argument("--evidence", type=Path)
    parser.add_argument("--case", action="append", choices=tuple(CASES),
                        help="plain: an ordinary session; before-unload: the selected tab asks "
                             "to stay on unload after a click. Repeat to select several; "
                             "default: all")
    parser.add_argument("--exit-bound", type=float, default=10.0,
                        help="seconds the old app may take to quit after Install and Relaunch")
    parser.add_argument("--interface", choices=("headless", "standard"), default="headless",
                        help="headless replaces Sparkle's alerts with an off-screen driver; "
                             "standard keeps them visible and presses their buttons in process")
    options = parser.parse_args()
    old_app = options.app.resolve()
    new_app = (options.new_app or options.app).resolve()
    for app in (old_app, new_app):
        if not (app / "Contents/Frameworks/Chromium Framework.framework").is_dir():
            parser.error(f"not an engine-bundled Shaar.app: {app}")
    running = subprocess.run(["lsappinfo", "find", f"bundleid={FIXTURE_IDENTIFIER}"],
                             capture_output=True, text=True).stdout.strip()
    if running:
        parser.error("a Shaar Engine Preview is running; the fixture shares its identity")
    evidence = options.evidence or Path(tempfile.mkdtemp(prefix="shaar-relaunch-evidence-"))
    passed = True
    for case in options.case or tuple(CASES):
        directory = evidence / case
        directory.mkdir(parents=True, exist_ok=True)
        result = run_probe(old_app, new_app, directory, options.exit_bound, options.interface,
                           CASES[case])
        failures = evaluate(result)
        result.update(case=case, passed=not failures, failures=failures)
        (directory / "report.json").write_text(json.dumps(result, indent=2) + "\n")
        for line in result["driverEvents"]:
            print(f"  {line}")
        quit_time = result.get("oldExitSeconds")
        detail = f"old app quit {quit_time} s after Install and Relaunch" if quit_time else ""
        status = "PASS" if not failures else "FAIL: " + "; ".join(failures)
        print(f"Sparkle relaunch {case}: {status} {detail}".rstrip(), flush=True)
        passed = passed and not failures
    print(f"Evidence: {evidence}")
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
