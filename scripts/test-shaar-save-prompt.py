#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Exercise save offers in a hidden verification bundle.

Browser windows decline password offers (passwords are left to password managers), and show card
and address offers. The address-strike scenario checks that offers ended without a user choice do
not block later address offers on the site, while three "Not now" answers still do (#3907).
"""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
from typing import NamedTuple, Optional
from urllib.parse import urlsplit

if str(Path(__file__).resolve().parent) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from probe_runner import crash_names, remove_probe_directory


ROOT = Path(__file__).resolve().parents[1]
BUTTON = (
    '<button id="plain" type="submit">'
)
EXPECTED_SUBMISSIONS = {"/password", "/card", "/address"}
DIAGNOSTIC_PREFIX = "SHAAR_SAVE_PROMPT_DIAGNOSTIC "
# The engine builds Chromium's command line itself, so logging switches on the app's command line
# never reach it. In testing mode it appends the switches in SHAAR_ENGINE_TEST_SWITCHES (patch
# 0079), which lets the engine's LOG(INFO) save-prompt stages reach stderr.
ENGINE_LOGGING_SWITCHES = "--enable-logging=stderr --log-level=0"
TRUSTED_INPUT_FAILURE_PREFIX = "trusted input failed at "
TRUSTED_INPUT_FAILURE_STAGES = {
    "invalid fixture text request", "render surface unavailable",
    "engine request rejected", "engine reply not submitted",
    "tab ownership unavailable", "capture lease wait timed out",
    "target unavailable while waiting for capture lease", "target unavailable at start",
    "target unavailable before snapshot", "forced snapshot was empty",
    "tab disappeared after snapshot", "target unavailable after snapshot",
    "main frame unavailable after snapshot",
    "element point unavailable or outside view", "target unavailable at element point",
    "target unavailable before dispatch", "target unavailable before text commit",
    "capture timed out",
}
DIAGNOSTIC_STAGES = {
    "hook:password", "hook:card", "hook:address", "offer:entered",
    "offer:invalid-input", "offer:context-denied", "offer:no-profile-services",
    "offer:no-selected-regular-tab", "offer:invalid-page-url",
    "offer:serialize-failed", "offer:pending-limit", "offer:expiry-schedule-failed",
    "offer:event-emitted", "offer:event-rejected",
}
PROMPT_NAMES = ("card-save", "card-dismiss", "address-save", "address-dismiss")
# Three ignored address offers, three declined with "Not now", and one Chromium then blocks.
ADDRESS_STRIKE_SUBMISSIONS = 7
ADDRESS_STRIKE_OFFERS = 6
PASSWORD_ONLY_SUBMISSION_COUNTS = {"/password": 1}
PROBE_TIMEOUT_SECONDS = 300
OUTPUT_TAIL_LINES = 400
FIXTURE_SECRETS = {
    "parity-secret": "<fixture-secret>", "never-secret": "<fixture-secret>",
    "dismiss-secret": "<fixture-secret>", "4111111111111111": "<fixture-card>",
}


class ProbeRun(NamedTuple):
    """The app's exit code and output, including the output captured before a timeout."""

    returncode: Optional[int]
    output: str
    timed_out: bool


def decoded(value):
    """TimeoutExpired carries bytes even for text runs, and None when nothing was read."""
    if value is None:
        return ""
    if isinstance(value, bytes):
        return value.decode("utf-8", errors="replace")
    return value


def probe_environment(home):
    """The app's environment: a disposable home, verification mode, and engine stderr logging."""
    environment = os.environ.copy()
    environment.update(HOME=str(home), CFFIXED_USER_HOME=str(home),
                       SHAAR_ENGINE_TESTING="1", SHAAR_MOCK_KEYCHAIN="1",
                       SHAAR_ENGINE_TEST_SWITCHES=ENGINE_LOGGING_SWITCHES)
    return environment


def run_probe(command, environment, timeout=PROBE_TIMEOUT_SECONDS):
    try:
        result = subprocess.run(
            command, env=environment, capture_output=True, text=True, timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired as error:
        output = decoded(error.stdout) + "\n" + decoded(error.stderr)
        return ProbeRun(returncode=None, output=output, timed_out=True)
    return ProbeRun(
        returncode=result.returncode, output=result.stdout + "\n" + result.stderr,
        timed_out=False)


def output_tail(output, lines=OUTPUT_TAIL_LINES):
    """The app's last log lines with fixture secrets masked, for runs that stall or fail."""
    tail = []
    for line in output.splitlines()[-lines:]:
        for secret, mask in FIXTURE_SECRETS.items():
            line = line.replace(secret, mask)
        tail.append(line[:500])
    return "\n".join(tail) + "\n"


def write_output_tail(output, receipt):
    destination = receipt.with_name(f"{receipt.stem}.output.txt")
    if destination.is_symlink():
        return None
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_text(output_tail(output))
    return str(destination)


def diagnostic_stages(output):
    stages = []
    for line in output.splitlines():
        if DIAGNOSTIC_PREFIX not in line:
            continue
        stage = line.split(DIAGNOSTIC_PREFIX, 1)[1].strip()
        if stage in DIAGNOSTIC_STAGES:
            stages.append(stage)
    return stages


def read_report(report_path):
    """The probe rewrites its report after each step, so a killed run leaves a partial one."""
    if not report_path.is_file():
        return {}
    try:
        report = json.loads(report_path.read_text())
    except (OSError, json.JSONDecodeError):
        return {}
    return report if isinstance(report, dict) else {}


def report_copy_path(receipt):
    return receipt.with_name(f"{receipt.stem}.report.json")


def copy_probe_report(report_path, receipt):
    if not report_path.is_file() or report_path.is_symlink():
        return None
    destination = report_copy_path(receipt)
    if destination.is_symlink():
        return None
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(report_path, destination)
    return str(destination)


class FixtureServer(ThreadingHTTPServer):
    def __init__(self, address, handler):
        super().__init__(address, handler)
        self.submissions = {}
        self.submission_lock = threading.Lock()

    def record_submission(self, referer):
        path = urlsplit(referer or "").path
        if path in EXPECTED_SUBMISSIONS:
            with self.submission_lock:
                self.submissions[path] = self.submissions.get(path, 0) + 1

    def submitted_forms(self):
        with self.submission_lock:
            return sorted(self.submissions)

    def submission_counts(self):
        with self.submission_lock:
            return dict(self.submissions)


class Fixture(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0") or "0")
        if length:
            self.rfile.read(min(length, 65536))
        self.server.record_submission(self.headers.get("Referer"))
        self.path = "/saved"
        self.do_GET()

    def do_GET(self):
        page = self.path.split("?", 1)[0]
        if page == "/password":
            body = f"""<!doctype html><meta charset="utf-8"><title>Password</title>
<form action="/password" method="post" autocomplete="on">
<label for="username">Email or username</label>
<input id="username" name="username" autocomplete="username">
<label for="password">Password</label>
<input id="password" name="password" type="password" autocomplete="current-password">
{BUTTON}Sign in</button></form>"""
        elif page == "/card":
            body = f"""<!doctype html><meta charset="utf-8"><title>Card</title>
<form action="/card" method="post" autocomplete="on">
<label for="card-name">Name on card</label>
<input id="card-name" name="cc-name" autocomplete="cc-name">
<label for="card-number">Card number</label>
<input id="card-number" name="cc-number" inputmode="numeric" autocomplete="cc-number">
<label for="card-exp-month">Expiration month</label>
<input id="card-exp-month" name="cc-exp-month" autocomplete="cc-exp-month">
<label for="card-exp-year">Expiration year</label>
<input id="card-exp-year" name="cc-exp-year" autocomplete="cc-exp-year">
{BUTTON}Pay</button></form>"""
        elif page == "/address":
            body = f"""<!doctype html><meta charset="utf-8"><title>Address</title>
<form action="/address" method="post" autocomplete="on">
<label for="address-name">Full name</label>
<input id="address-name" name="name" autocomplete="name">
<label for="address-street">Street address</label>
<input id="address-street" name="street-address" autocomplete="street-address">
<label for="address-city">City</label>
<input id="address-city" name="address-level2" autocomplete="address-level2">
<label for="address-region">State</label>
<input id="address-region" name="address-level1" autocomplete="address-level1">
<label for="address-postal">Postal code</label>
<input id="address-postal" name="postal-code" autocomplete="postal-code">
<label for="address-country">Country</label>
<input id="address-country" name="country-name" autocomplete="country-name">
<label for="address-email">Email</label>
<input id="address-email" name="email" type="email" autocomplete="email">
{BUTTON}Save address</button></form>"""
        elif page == "/saved":
            body = "<!doctype html><title>Saved</title><main>submitted</main>"
        else:
            self.send_error(404)
            return
        data = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, format, *args):
        return


def copy_prompt_screenshots(source_dir, destination_dir):
    copied = {}
    for name in PROMPT_NAMES:
        source = source_dir / f"save-prompt-{name}.png"
        if not source.is_file() or source.is_symlink():
            continue
        destination = destination_dir / source.name
        destination_dir.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, destination)
        copied[name] = str(destination)
    return copied


def screenshot_directory(receipt, locale):
    if locale not in {"en", "he"}:
        raise ValueError(f"Unsupported screenshot locale: {locale}")
    return receipt.parent / "screenshots" / locale


def trusted_input_failure_stages(output):
    stages = []
    for line in output.splitlines():
        if TRUSTED_INPUT_FAILURE_PREFIX not in line:
            continue
        stage = line.split(TRUSTED_INPUT_FAILURE_PREFIX, 1)[1].strip()
        if stage in TRUSTED_INPUT_FAILURE_STAGES:
            stages.append(stage)
    return stages


def safe_trusted_text_diagnostics(report):
    """Keep field outcomes while excluding DOM values and arbitrary report data."""
    diagnostics = report.get("trustedTextDiagnostics", [])
    if not isinstance(diagnostics, list):
        return []
    safe = []
    for diagnostic in diagnostics:
        if not isinstance(diagnostic, dict):
            continue
        fields = diagnostic.get("fields", [])
        safe_fields = []
        if isinstance(fields, list):
            for field in fields:
                if not isinstance(field, dict):
                    continue
                safe_fields.append({
                    key: field[key]
                    for key in ("id", "present", "valueMatches", "valueLength", "focused")
                    if key in field
                })
        safe.append({
            "valuesEntered": diagnostic.get("valuesEntered") is True,
            "fields": safe_fields,
            "activeElementIsInput": diagnostic.get("activeElementIsInput") is True,
            "activeInputType": diagnostic.get("activeInputType"),
        })
    return safe


def profile_autofill_preferences(data_root):
    """Read only the three booleans that gate password and Autofill offers."""
    evidence = []
    for path in sorted(data_root.rglob("Preferences")):
        if path.is_symlink() or not path.is_file():
            continue
        try:
            root = json.loads(path.read_text())
        except (OSError, json.JSONDecodeError):
            continue
        if not isinstance(root, dict):
            continue
        autofill = root.get("autofill")
        if not isinstance(autofill, dict):
            autofill = {}
        values = {
            "credentialsEnableService": root.get("credentials_enable_service"),
            "autofillProfileEnabled": autofill.get("profile_enabled"),
            "autofillCreditCardEnabled": autofill.get("credit_card_enabled"),
        }
        if any(isinstance(value, bool) for value in values.values()):
            evidence.append({
                "profile": str(path.parent.relative_to(data_root)),
                **{key: value for key, value in values.items()
                   if isinstance(value, bool)},
            })
    return evidence


def profile_password_evidence(data_root, username, origin):
    """Report whether Chromium persisted the fixture login without exposing secrets."""
    evidence = []
    for path in sorted(data_root.rglob("Login Data")):
        if path.is_symlink() or not path.is_file():
            continue
        row = {
            "profile": str(path.parent.relative_to(data_root)),
            "databasePresent": True,
            "fixtureCredentialStored": False,
        }
        try:
            connection = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=1)
            try:
                entries = connection.execute(
                    "SELECT origin_url, username_value, blacklisted_by_user, password_value "
                    "FROM logins WHERE origin_url LIKE ?",
                    (origin.rstrip("/") + "%",),
                ).fetchall()
                row["fixtureCredentialStored"] = any(
                    stored_username == username
                    and urlsplit(stored_origin).scheme == urlsplit(origin).scheme
                    and urlsplit(stored_origin).netloc == urlsplit(origin).netloc
                    and not blacklisted and bool(password)
                    for stored_origin, stored_username, blacklisted, password in entries
                )
                row["fixtureOriginLoginCount"] = len(entries)
                row["fixtureUsernameMatchCount"] = sum(
                    stored_username == username for _, stored_username, _, _ in entries
                )
                row["fixtureSecretPresent"] = any(
                    stored_username == username and bool(password)
                    for _, stored_username, _, password in entries
                )
                row["loginTableAvailable"] = True
            finally:
                connection.close()
        except (OSError, sqlite3.Error):
            row["loginTableAvailable"] = False
        evidence.append(row)
    return evidence


def password_declined_without_saving(evidence):
    """Every readable profile login store is free of the declined fixture password."""
    return bool(evidence) and all(
        entry.get("loginTableAvailable") and not entry.get("fixtureSecretPresent")
        and not entry.get("fixtureCredentialStored")
        for entry in evidence
    )


def storage_diagnostics(output):
    evidence = []
    pattern = re.compile(r"oscrypt|safe storage|keychain|password.?store|addlogin|login data", re.I)
    for line in output.splitlines():
        if pattern.search(line):
            line = line.replace("parity-secret", "<fixture-secret>")
            line = line.replace("parity-user", "<fixture-user>")
            evidence.append(line[:500])
    return evidence


def address_hook_count(stages):
    """How many address offers reached the engine hook, from the redacted diagnostic stages."""
    return stages.count("hook:address")


def expected_submission_counts(password_only, address_strikes_ran):
    """The address-strike scenario runs only with an engine at ABI minor 22 or later."""
    if password_only:
        return PASSWORD_ONLY_SUBMISSION_COUNTS
    strike_submissions = ADDRESS_STRIKE_SUBMISSIONS if address_strikes_ran else 0
    return {"/password": 1, "/card": 2, "/address": 2 + strike_submissions}


def expected_address_hooks(password_only, address_strikes_ran):
    """Two address offers from the save and dismiss scenarios and six from the strike rounds;
    the seventh strike-round submission is blocked before the hook."""
    if password_only:
        return 0
    return 2 + (ADDRESS_STRIKE_OFFERS if address_strikes_ran else 0)


def public_progress(receipt):
    """Keep untrusted verification rows and diagnostics out of CI logs."""
    status = "PASS" if receipt.get("passed") is True else "FAIL"
    timed_out = "; timed out" if receipt.get("timedOut") else ""
    return f"Save-prompt proof: {status}; rows={len(receipt.get('rows', []))}{timed_out}"


def verification_keychain_evidence(app):
    try:
        with (app / "Contents/Info.plist").open("rb") as stream:
            mock_requested = plistlib.load(stream).get("ShaarUseMockKeychain") is True
    except (OSError, plistlib.InvalidFileException):
        mock_requested = False
    try:
        keychain_item = subprocess.run(
            ["/usr/bin/security", "find-generic-password", "-s", "Shaar Safe Storage",
             "-a", "Shaar"], capture_output=True, timeout=3, check=False,
        ).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        keychain_item = False
    return {
        "verificationBundleRequestsMockKeychain": mock_requested,
        "hostShaarSafeStorageItemAvailable": keychain_item,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=ROOT / "build/Shaar Verification.app")
    parser.add_argument("--receipt", type=Path, default=ROOT / "build/save-prompt/receipt.json")
    parser.add_argument(
        "--locale", choices=("en", "he"),
        default=os.environ.get("SHAAR_V02_PROOF_LOCALE", "en"),
    )
    parser.add_argument(
        "--password-only", action="store_true",
        help="Run only the declined password offer scenario.",
    )
    options = parser.parse_args()
    executable = options.app / "Contents/MacOS/ShaarVerification"
    if not executable.is_file():
        parser.error(f"Missing verification app: {executable}")
    before = crash_names()
    screenshots = {}
    autofill_preferences = []
    password_evidence = []
    report = {}
    report_copy = None
    run = ProbeRun(returncode=None, output="", timed_out=False)
    keychain_evidence = verification_keychain_evidence(options.app)
    with FixtureServer(("127.0.0.1", 0), Fixture) as server, FixtureServer(
        ("127.0.0.1", 0), Fixture
    ) as never_server:
        threads = [
            threading.Thread(target=instance.serve_forever, daemon=True)
            for instance in (server, never_server)
        ]
        for thread in threads:
            thread.start()
        root = Path(tempfile.mkdtemp(prefix="arcusis-engine-probe-"))
        try:
            marker = root / ".arcusis-probe"
            marker.write_text("arcusis-engine-probe-v1\n")
            marker.chmod(0o600)
            home = root / "home"
            home.mkdir()
            report_path = root / "report.json"
            page = f"http://127.0.0.1:{server.server_address[1]}"
            never_page = f"http://127.0.0.1:{never_server.server_address[1]}"
            environment = probe_environment(home)
            command = [
                str(executable), "--probe-data-dir", str(root),
                "--save-prompt-probe", str(report_path), page, never_page,
            ]
            if options.password_only:
                command.append("--password-only")
            if options.locale == "he":
                command.extend(["-AppleLanguages", "(he)"])
            else:
                command.extend(["-AppleLanguages", "(en)"])
            run = run_probe(command, environment)
            report = read_report(report_path)
        finally:
            report_copy = copy_probe_report(root / "report.json", options.receipt)
            screenshots = copy_prompt_screenshots(
                root, screenshot_directory(options.receipt, options.locale)
            )
            autofill_preferences = profile_autofill_preferences(root / "Chromium")
            password_evidence = profile_password_evidence(
                root / "Chromium", "parity-user",
                f"http://127.0.0.1:{server.server_address[1]}/",
            )
            remove_probe_directory(root, app=options.app)
        server.shutdown()
        never_server.shutdown()
        deadline = time.monotonic() + 3
        while set(server.submitted_forms()) != EXPECTED_SUBMISSIONS and time.monotonic() < deadline:
            time.sleep(0.05)
        submitted_forms = sorted(
            set(server.submitted_forms()) | set(never_server.submitted_forms()))
        submission_counts = {}
        for instance in (server, never_server):
            for path, count in instance.submission_counts().items():
                submission_counts[path] = submission_counts.get(path, 0) + count
    crashes = sorted(crash_names() - before)
    expected_submissions = {"/password"} if options.password_only else EXPECTED_SUBMISSIONS
    stages = diagnostic_stages(run.output)
    address_strikes_ran = report.get("addressStrikesRan") is True
    receipt = {
        "verificationExecutable": str(executable), "exitCode": run.returncode,
        "timedOut": run.timed_out,
        "timeoutSeconds": PROBE_TIMEOUT_SECONDS,
        "partialReport": report.get("partial") is True,
        "probeProgress": report.get("progress"),
        "probeReport": report_copy,
        "outputLines": len(run.output.splitlines()),
        "outputTail": write_output_tail(run.output, options.receipt),
        "locale": options.locale,
        "passwordOnly": options.password_only,
        "allWindowsHidden": report.get("allWindowsHidden"),
        "windowsOnScreen": report.get("windowsOnScreen"),
        "renderSurface": report.get("renderSurface"),
        "rows": report.get("rows", []), "submittedForms": submitted_forms,
        "trustedTextDiagnostics": safe_trusted_text_diagnostics(report),
        "storageDiagnostics": storage_diagnostics(run.output),
        "autofillPreferences": autofill_preferences,
        "passwordStoreEvidence": password_evidence,
        "passwordDeclinedWithoutSaving": password_declined_without_saving(password_evidence),
        "keychainEvidence": keychain_evidence,
        "submissionCounts": submission_counts,
        "diagnosticStages": stages,
        "ignoredSaveOffersSupported": report.get("ignoredSaveOffersSupported") is True,
        "addressStrikesRan": address_strikes_ran,
        "addressHookCount": address_hook_count(stages),
        "expectedAddressHookCount": expected_address_hooks(
            options.password_only, address_strikes_ran),
        "trustedInputFailures": trusted_input_failure_stages(run.output),
        "screenshots": screenshots,
        "crashReports": crashes,
        "passed": not run.timed_out and run.returncode == 0 and report.get("passed") is True
        and set(submitted_forms) == expected_submissions
        and submission_counts == expected_submission_counts(
            options.password_only, address_strikes_ran)
        and set(screenshots) == (set() if options.password_only else set(PROMPT_NAMES))
        and password_declined_without_saving(password_evidence)
        and not crashes,
    }
    options.receipt.parent.mkdir(parents=True, exist_ok=True)
    options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
    print(public_progress(receipt))
    if not receipt["passed"]:
        print(f"Save-prompt proof failed; inspect {options.receipt} for diagnostics.")
        raise SystemExit(1)


if __name__ == "__main__":
    main()
