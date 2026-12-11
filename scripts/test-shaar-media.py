#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Run the strict hidden media fixture against the locally staged Shaar engine."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
from http.server import ThreadingHTTPServer

if str(Path(__file__).resolve().parent) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from engine_fixture import Fixture
from probe_runner import receipt_output_path, verification_app_path


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=verification_app_path)
    parser.add_argument("--receipt", required=True, type=receipt_output_path)
    options = parser.parse_args()
    app = options.app.resolve()
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        temporary = tempfile.mkdtemp(prefix="arcusis-engine-probe-")
        try:
            root = Path(temporary)
            marker = root / ".arcusis-probe"
            marker.write_text("arcusis-engine-probe-v1\n")
            marker.chmod(0o600)
            (root / "home").mkdir()
            report = root / "initial.json"
            fixture = f"http://127.0.0.1:{server.server_port}/account"
            executable = app / "Contents/MacOS/ShaarVerification"
            command = [str(executable), "--probe-data-dir", str(root),
                       "--probe-url", fixture, "--probe-phase", "initial",
                       "--probe-output", str(report), "--probe-media-session-only"]
            environment = dict(os.environ, HOME=str(root / "home"),
                               CFFIXED_USER_HOME=str(root / "home"),
                               SHAAR_ENGINE_TESTING="1", RUNNER_TEMP=str(root))
            try:
                process = subprocess.run(command, env=environment, capture_output=True,
                                         text=True, timeout=180, check=False)
            except subprocess.TimeoutExpired as error:
                options.receipt.write_text(json.dumps({"timeout": True,
                                                       "stderr": str(error)}) + "\n")
                raise
            evidence = json.loads(report.read_text()) if report.exists() else None
            receipt = {"exitCode": process.returncode, "report": evidence,
                       "stderrTail": process.stderr[-4000:]}
            options.receipt.parent.mkdir(parents=True, exist_ok=True)
            options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
            print(json.dumps({"exitCode": process.returncode,
                              "passed": evidence.get("passed") if evidence else False,
                              "error": evidence.get("error") if evidence else "missing report"},
                             indent=2))
            if process.returncode or not evidence or not evidence.get("passed"):
                raise SystemExit(1)
        finally:
            shutil.rmtree(temporary, ignore_errors=True)
        server.shutdown()


if __name__ == "__main__":
    main()
