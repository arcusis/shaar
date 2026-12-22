#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The one Xcode that CI builds with: select it for a job and refuse any other build.

`.github/xcode.json` names the runner, the version and the build. An update changes that line only.
The macOS jobs run this before any setup, so it uses nothing but the system's Python.
"""

import json
import os
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

PIN = Path(__file__).resolve().parents[1] / ".github/xcode.json"
FORMATS = {
    "runner": re.compile(r"[a-z0-9][a-z0-9.-]*"),
    "version": re.compile(r"[0-9]+\.[0-9]+(?:\.[0-9]+)?"),
    "build": re.compile(r"[0-9]+[A-Z][0-9]+[a-z]?"),
}


@dataclass(frozen=True)
class Xcode:
    runner: str
    version: str
    build: str

    @property
    def developer_dir(self) -> str:
        return f"/Applications/Xcode_{self.version}.app/Contents/Developer"


def load_pin(path: Path = PIN) -> Xcode:
    try:
        pin = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise ValueError(f"cannot read the Xcode pin {path}: {error}") from error
    if not isinstance(pin, dict) or set(pin) != set(FORMATS):
        raise ValueError(f"the Xcode pin must have exactly these fields: {', '.join(FORMATS)}")
    for name, pattern in FORMATS.items():
        if not isinstance(pin[name], str) or not pattern.fullmatch(pin[name]):
            raise ValueError(f"the Xcode pin has an invalid {name}: {pin[name]!r}")
    return Xcode(**pin)


def installed_build(developer_dir: str) -> str:
    output = subprocess.run(
        ["xcodebuild", "-version"], env=dict(os.environ, DEVELOPER_DIR=developer_dir),
        capture_output=True, text=True, check=False)
    found = re.search(r"^Build version (\S+)$", output.stdout, re.MULTILINE)
    return found.group(1) if found else "unknown"


def select(pin: Xcode, environment_file: Path) -> None:
    build = installed_build(pin.developer_dir)
    if build != pin.build:
        raise ValueError(f"expected Xcode {pin.version} build {pin.build} on {pin.runner}, got {build}")
    with environment_file.open("a") as output:
        output.write(f"DEVELOPER_DIR={pin.developer_dir}\n")


def main() -> int:
    try:
        select(load_pin(), Path(os.environ["GITHUB_ENV"]))
    except (KeyError, OSError, ValueError) as error:
        print(f"::error::Xcode selection failed: {error}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
