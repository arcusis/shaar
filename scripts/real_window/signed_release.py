#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Test the signed files of a draft release, so that the files that are tested are the files that ship.

`read` downloads them. It needs a token that may write, because GitHub shows a draft to nobody else. It
stops when a file is not the expected one. `install` puts the app into Applications and needs no token.
"""

from __future__ import annotations

import argparse
from dataclasses import replace
import json
import os
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from install_build import (DEFAULT_META, gh, install, require_digest, require_recorded_requirement, sha256,
                           write_install_meta)
from release_feed import ReleaseConfig, load_config


DIGEST = re.compile(r"[0-9a-f]{64}")
APPLICATIONS = Path("/Applications")


def signed_config() -> ReleaseConfig:
    """The check branch can precede the release version bump."""
    config = load_config()
    tag = os.environ.get("SIGNED_TAG", config.tag)
    if tag == "published-v0.3.7":
        return replace(config, bundle_version="0.3.7", build_version=14)
    if tag == "v0.3.8" and config.tag == "v0.3.7":
        return replace(config, bundle_version="0.3.8")
    return config


def published_baseline(repository: str, tag: str) -> dict:
    if tag != "v0.3.7":
        raise SystemExit("Only v0.3.7 is available for rehearsal")
    release = json.loads(gh("api", f"repos/{repository}/releases/tags/{tag}"))
    if release["tag_name"] != tag or release["draft"] or release.get("prerelease"):
        raise SystemExit("Expected the published v0.3.7 release")
    return release


def find_draft(repository: str, tag: str) -> dict:
    pages = json.loads(gh("api", "--paginate", "--slurp", f"repos/{repository}/releases?per_page=100"))
    drafts = [release for page in pages for release in page if release["draft"] and release["tag_name"] == tag]
    if len(drafts) != 1:
        raise SystemExit(f"{tag} has {len(drafts)} drafts that this job can see, expected one")
    return drafts[0]


def download_asset(repository: str, asset: int, file: Path) -> None:
    with file.open("wb") as output:
        subprocess.run(["gh", "api", "-H", "Accept: application/octet-stream",
                        f"repos/{repository}/releases/assets/{asset}"], check=True, stdout=output)


def read(repository: str, tag: str, digests: dict[str, str], directory: Path,
         *, rehearsal: bool = False) -> None:
    """Every file has to be there with its digest, and no other one."""
    if wrong := [name for name, digest in digests.items() if not DIGEST.fullmatch(digest)]:
        raise SystemExit(f"No SHA-256 for {', '.join(wrong)}")
    lookup = published_baseline if rehearsal else find_draft
    assets = {asset["name"]: asset["id"] for asset in lookup(repository, tag)["assets"]}
    if set(assets) != set(digests):
        raise SystemExit(f"The draft has {sorted(assets)}, expected {sorted(digests)}")
    directory.mkdir(parents=True)
    for name, digest in digests.items():
        download_asset(repository, assets[name], directory / name)
        require_digest(directory / name, digest)
        print(f"{name} is the expected file")


def install_from(directory: Path, config: ReleaseConfig, meta: Path) -> None:
    image = directory / config.dmg_name
    installed = install(image, APPLICATIONS)
    require_recorded_requirement(installed)
    source = f"signed release {config.tag}"
    write_install_meta(meta, {"build": "candidate", "source": source, "release": config.tag, "sha256": sha256(image)})
    print(f"Installed {installed} from {source}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("read", "install"))
    parser.add_argument("--directory", type=Path, required=True)
    parser.add_argument("--tag", default="")
    for name in ("dmg", "zip", "appcast"):
        parser.add_argument(f"--{name}", default="", help="its expected SHA-256")
    options = parser.parse_args()
    if os.environ.get("GITHUB_ACTIONS") != "true":
        parser.error("this installs into Applications; it runs on GitHub Actions only")
    config = signed_config()
    if options.action == "install":
        install_from(options.directory, config, DEFAULT_META)
        return
    rehearsal = options.tag == "published-v0.3.7"
    if not rehearsal and options.tag != config.tag:
        parser.error(f"this source is {config.tag}")
    read(os.environ["GITHUB_REPOSITORY"], config.tag,
         {config.dmg_name: options.dmg, config.zip_name: options.zip, config.appcast_name: options.appcast},
         options.directory, rehearsal=rehearsal)


if __name__ == "__main__":
    main()
