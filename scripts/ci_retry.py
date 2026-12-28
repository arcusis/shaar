# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Record only authored labels for retries, never raw errors or profile contents."""

import json
import os
from pathlib import Path


def record_retry(directory: Path, name: str, reason: str, recovered: bool) -> None:
    outcome = "flaky" if recovered else "failed twice"
    if directory.is_symlink():
        raise ValueError("Unsafe retry evidence directory")
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / "retries.json"
    if path.is_symlink():
        raise ValueError("Unsafe retry evidence path")
    records = json.loads(path.read_text()) if path.exists() else []
    records.append(dict(test=name, reason=reason, attempts=2, outcome=outcome))
    path.write_text(json.dumps(records, indent=2) + "\n")
    message = f"{name} ({reason}) — {outcome} after one retry"
    print(f"::warning::{message}", flush=True)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        if Path(summary).is_symlink():
            raise ValueError("Unsafe retry summary path")
        with open(summary, "a", encoding="utf-8") as output:
            print(f"- {message}", file=output)
