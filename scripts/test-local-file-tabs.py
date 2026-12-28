#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Verify local HTML and PDF file tabs open cleanly through shaar_tab_open_file (#3993).

Launches the hidden verification host against temporary local HTML, PDF, and Unicode-named
HTML fixtures. Confirms HTML and PDF loads and reloads, duplicate, close/reopen, sleeping-tab
wake, private-window file rejection, and a cold restore of changed HTML in a second process.
Both processes must keep their windows hidden. For --sandbox, set TMPDIR to a writable
directory in the verification app's container. Only the first process gets an implicit
bookmark to the external fixture, equivalent to a file selected by the user.
"""

import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

if str(Path(__file__).resolve().parent) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from probe_runner import crash_names, probe_directory, read_report, receipt_output_path, wait_for_helpers


ROOT = Path(__file__).resolve().parents[1]
HTML_PAGE = """<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><title>Local HTML Proof</title></head>
<body><h1>Local HTML Proof</h1></body>
</html>
"""
UNICODE_HTML_PAGE = """<!doctype html>
<html lang="he">
<head><meta charset="utf-8"><title>Hebrew Space Proof</title></head>
<body><h1>שלום</h1></body>
</html>
"""


def build_minimal_pdf(title: str) -> bytes:
    """Build a valid single-page PDF 1.4 document with an /Info /Title entry."""
    objects = [
        b"1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n",
        b"2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n",
        (
            b"3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] "
            b"/Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>\nendobj\n"
        ),
        (
            b"4 0 obj\n<< /Length 44 >>\nstream\n"
            b"BT /F1 14 Tf 24 120 Td (Local PDF Proof) Tj ET\n"
            b"endstream\nendobj\n"
        ),
        b"5 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n",
        f"6 0 obj\n<< /Title ({title}) >>\nendobj\n".encode("ascii"),
    ]
    parts = [b"%PDF-1.4\n"]
    offsets = [0]
    offset = len(parts[0])
    for obj in objects:
        offsets.append(offset)
        parts.append(obj)
        offset += len(obj)
    xref_start = offset
    xref = [f"xref\n0 {len(objects) + 1}\n".encode("ascii"), b"0000000000 65535 f \n"]
    for entry in offsets[1:]:
        xref.append(f"{entry:010d} 00000 n \n".encode("ascii"))
    trailer = (
        f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R /Info 6 0 R >>\n"
        f"startxref\n{xref_start}\n%%EOF\n"
    ).encode("ascii")
    return b"".join(parts + xref + [trailer])


def run_phase(command: list[str], environment: dict, report: Path, phase: str) -> dict:
    started = time.monotonic()
    try:
        process = subprocess.run(
            [*command, "--probe-output", str(report)], env=environment,
            capture_output=True, text=True, timeout=150, check=False,
        )
        exit_code, stderr = process.returncode, process.stderr
    except subprocess.TimeoutExpired as error:
        exit_code = None
        stderr = (error.stderr or b"").decode(errors="replace")
    evidence = read_report(report)
    return {
        "exitCode": exit_code,
        "seconds": round(time.monotonic() - started, 1),
        "report": evidence,
        "stderrTail": stderr[-2000:],
        "passed": exit_code == 0 and evidence.get("phase") == phase and evidence.get("passed") is True,
    }


def run_probe(executable: Path, framework: Path, sandbox: bool = False) -> dict:
    app = executable.parents[2]
    with ExitStack() as stack:
        root = stack.enter_context(probe_directory(prefix="arcusis-local-file-probe-", app=app)).resolve()
        marker = root / ".arcusis-probe"
        marker.write_text("arcusis-engine-probe-v1\n")
        marker.chmod(0o600)
        home = root / "home"
        home.mkdir()
        fixtures = root / "fixtures"
        fixtures.mkdir()
        html_root = fixtures
        if sandbox:
            # The verification host derives this same external folder from --probe-data-dir.
            html_root = Path("/tmp") / root.name
            html_root.mkdir(mode=0o700)

            @stack.callback
            def remove_external_fixture():
                shutil.rmtree(html_root)
        html_path = html_root / "local-proof.html"
        pdf_path = fixtures / "local-proof.pdf"
        unicode_path = fixtures / "שלום page.html"
        html_path.write_text(HTML_PAGE, encoding="utf-8")
        pdf_path.write_bytes(build_minimal_pdf("Local PDF Proof"))
        unicode_path.write_text(UNICODE_HTML_PAGE, encoding="utf-8")
        environment = dict(
            os.environ,
            HOME=str(home),
            CFFIXED_USER_HOME=str(home),
            SHAAR_ENGINE_TESTING="1",
            SHAAR_MOCK_KEYCHAIN="1",
        )
        command = [
            str(executable),
            "--probe-local-file-tabs",
            "--probe-framework", str(framework),
            "--probe-data-dir", str(root),
            "--probe-html", str(html_path),
            "--probe-pdf", str(pdf_path),
            "--probe-unicode-html", str(unicode_path),
        ]
        initial_flags = []
        if sandbox:
            # An implicit bookmark conveys access only to the process that resolves it.
            grant = root / "initial-grant"
            subprocess.run([
                "swift", "-e", "import Foundation; "
                "try URL(filePath: CommandLine.arguments[1]).bookmarkData()"
                ".write(to: URL(filePath: CommandLine.arguments[2]))",
                str(html_path), str(grant),
            ], check=True, timeout=30)
            initial_flags = ["--probe-html-grant", str(grant)]
        initial = run_phase(command + initial_flags, environment, root / "initial.json", "initial")
        tab_id = initial["report"].get("details", {}).get("savedTabID")
        if not initial["passed"] or not tab_id:
            return {**initial, "passed": False}
        wait_for_helpers(app)
        if sandbox:
            grant.unlink()
        html_path.write_text(HTML_PAGE.replace("Local HTML Proof", "Local HTML Restored"), encoding="utf-8")
        restore_flags = ["--probe-restore-tab", tab_id]
        if sandbox:
            restore_flags.append("--probe-require-scope")
        restored = run_phase(command + restore_flags, environment, root / "restore.json", "restore")
        return {
            **restored,
            "initial": initial,
            "seconds": round(initial["seconds"] + restored["seconds"], 1),
        }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sandbox", action="store_true", help="Require a file outside the sandbox.")
    parser.add_argument("--app", type=Path, default=ROOT / "build/Shaar Verification.app")
    parser.add_argument(
        "--receipt",
        type=receipt_output_path,
        default=ROOT / "build/local-file-tabs/receipt.json",
    )
    options = parser.parse_args()
    executable = options.app / "Contents/MacOS/ShaarVerification"
    framework = options.app / "Contents/Frameworks/Chromium Framework.framework"
    if not executable.is_file():
        parser.error(f"Missing verification app: {executable}")
    before = crash_names()
    result = run_probe(executable, framework, options.sandbox)
    report = result["report"] or {}
    checks = report.get("checks", {})
    failed = report.get("failedChecks")
    if failed is None:
        failed = sorted(name for name, value in checks.items() if value is False)
    not_run = report.get("notRunChecks")
    if not_run is None:
        not_run = []
    print(
        f"local-file-tabs: {'pass' if result['passed'] else 'FAIL'} exit={result['exitCode']}"
        f" {result['seconds']}s"
        + (
            f" failed={failed} notRun={not_run} error={report.get('error')}"
            if result["report"] and not result["passed"]
            else ""
        ),
        flush=True,
    )
    crashes = sorted(crash_names() - before)
    receipt = {
        "verificationExecutable": str(executable),
        "requiresExternalScope": options.sandbox,
        "result": result,
        "crashReports": crashes,
        "passed": result["passed"] and not crashes,
    }
    options.receipt.parent.mkdir(parents=True, exist_ok=True)
    options.receipt.write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")
    print(
        json.dumps(
            {
                "passed": receipt["passed"],
                "failedChecks": failed,
                "notRunChecks": not_run,
                "crashReports": crashes,
            },
            indent=2,
        )
    )
    if not receipt["passed"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
