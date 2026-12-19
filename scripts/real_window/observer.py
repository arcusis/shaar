# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Runs the app with app_observer.m loaded, for a diagnosis. Checks of a release run without it."""

from __future__ import annotations

import json
from pathlib import Path
import subprocess


SOURCE = Path(__file__).with_name("app_observer.m")


def build(directory: Path) -> Path:
    library = directory / "app_observer.dylib"
    subprocess.run(["clang", "-fobjc-arc", "-dynamiclib", "-arch", "arm64", "-framework", "AppKit", "-framework",
                    "CoreBluetooth", "-o", library, SOURCE], check=True)
    return library


def environment(library: Path, log: Path, **switches: str) -> dict[str, str]:
    log.parent.mkdir(parents=True, exist_ok=True)
    return {"DYLD_INSERT_LIBRARIES": str(library), "SHAAR_OBSERVER_LOG": str(log.resolve()), **switches}


def events(log: Path, name: str | None = None) -> list[dict]:
    if not log.is_file():
        return []
    lines = [json.loads(line) for line in log.read_text().splitlines() if line]
    return [line for line in lines if name in (None, line.get("event"))]
