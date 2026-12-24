# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The published releases that the update tests use. Nothing here has to be changed after a release.

- The version that people have before the update is `baseline` in builds.json, or the one in UPDATE_FROM.
- The last release is what the public feed of the app offers: version, archive and signature from one place.
"""

from __future__ import annotations

from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import sys
from urllib.request import urlopen

sys.path.append(str(Path(__file__).resolve().parents[1]))
from install_build import BUILDS, install, require_recorded_requirement
from release_feed import AppcastItem, parse_appcast


RELEASES = "https://github.com/arcusis/shaar/releases"
UPDATE_FROM = "UPDATE_FROM"  # The variable with the tag of an earlier release, for example v1.2.3.
TAG = re.compile(r"v(\d+\.\d+\.\d+)")


@dataclass(frozen=True)
class SignedArchive:
    file: Path
    signature: str
    version: str


def download(url: str, directory: Path) -> Path:
    file = directory / url.rpartition("/")[2]
    with urlopen(url, timeout=60) as response, file.open("wb") as output:
        while block := response.read(1 << 20):
            output.write(block)
    return file


def version_before_the_update() -> str:
    tag = os.environ.get(UPDATE_FROM) or json.loads(BUILDS.read_text(encoding="utf-8"))["baseline"]["release"]
    if not (match := TAG.fullmatch(tag)):
        raise ValueError(f"{tag!r} is not the tag of a release")
    return match[1]


def archive_before_the_update(directory: Path) -> Path:
    version = version_before_the_update()
    print(f"The update starts from {version}", flush=True)
    return download(f"{RELEASES}/download/v{version}/Shaar-{version}-macos.zip", directory)


def install_release(archive: Path, applications: Path) -> None:
    """The signature has to be the one that macOS knows from the published releases."""
    require_recorded_requirement(install(archive, applications))


def published(info: dict) -> AppcastItem:
    """What the public feed offers to the app with this Info.plist."""
    with urlopen(info["SUFeedURL"], timeout=60) as response:
        return parse_appcast(response.read().decode())


def published_archive(info: dict, directory: Path) -> SignedArchive:
    item = published(info)
    file = download(item.url, directory)
    if not item.signature or file.stat().st_size != item.length:
        raise ValueError(f"The feed has no signature for {file.name}, or another length than the file")
    return SignedArchive(file, item.signature, item.bundle_version)
