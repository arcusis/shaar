#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Install the shipping app that a real-window run tests.

A release comes from its published disk image. A candidate comes from the shipping stage of a
"Source checks" run, which is the unsigned form of what a release ships. select_runs.py chooses that run
once for all jobs. Both are checked against their published SHA-256.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]
BUILDS = ROOT / "Tests/RealWindowTests/builds.json"
DEFAULT_META = ROOT / "build/real-window/install-meta.json"
CANDIDATE = "Shaar-unsigned-candidate.zip"
REQUIREMENT = ROOT / "Resources/Signing/Published.requirement"


def gh(*arguments: str) -> str:
    return subprocess.run(["gh", *arguments], check=True, capture_output=True, text=True).stdout


def sha256(file: Path) -> str:
    with file.open("rb") as data:
        return hashlib.file_digest(data, "sha256").hexdigest()


def require_digest(file: Path, expected: str) -> None:
    actual = sha256(file)
    if actual != expected:
        raise SystemExit(f"{file.name} has SHA-256 {actual}, expected {expected}")


def download_release(repository: str, tag: str, directory: Path) -> Path:
    assets = json.loads(gh("release", "view", tag, "-R", repository, "--json", "assets"))["assets"]
    images = [asset for asset in assets if asset["name"].endswith(".dmg")]
    if len(images) != 1:
        raise SystemExit(f"{tag} has {len(images)} disk images, expected one")
    gh("release", "download", tag, "-R", repository, "--pattern", images[0]["name"], "--dir", str(directory))
    image = directory / images[0]["name"]
    require_digest(image, images[0]["digest"].removeprefix("sha256:"))
    return image


def has_shipping_artifact(repository: str, run: int) -> bool:
    payload = json.loads(gh("api", f"repos/{repository}/actions/runs/{run}/artifacts"))
    prefix = f"ci-shipping-{run}-"
    return any(not item.get("expired") and item.get("name", "").startswith(prefix)
               for item in payload.get("artifacts", []))


def newest_production_run(repository: str) -> int:
    runs = json.loads(gh("run", "list", "-R", repository, "--workflow", "source-checks.yml", "--branch",
                         "production", "--event", "push", "--status", "success", "--limit", "10",
                         "--json", "databaseId"))
    for entry in runs:
        run_id = int(entry["databaseId"])
        if has_shipping_artifact(repository, run_id):
            return run_id
    raise SystemExit("No recent successful production run uploaded a ci-shipping candidate artifact")


def candidate_run(repository: str, record: dict, requested: str) -> int:
    """The run that somebody asked for, else the recorded one, else the newest on production."""
    return int(requested or record["run"] or newest_production_run(repository))


def attempt_number(path: Path) -> int:
    """Extracts the numeric run-attempt suffix so attempt 10 sorts after attempt 9."""
    suffix = path.parent.name.rsplit("-", 1)[-1]
    return int(suffix) if suffix.isdigit() else -1


def candidate_metadata(repository: str, run: int) -> dict[str, str]:
    raw = gh("run", "view", str(run), "-R", repository, "--json", "headSha,headBranch")
    return json.loads(raw) if raw.strip() else {}


def download_candidate(repository: str, run: int, directory: Path) -> Path:
    gh("run", "download", str(run), "-R", repository, "--pattern", f"ci-shipping-{run}-*", "--dir", str(directory))
    archives = sorted(directory.glob(f"*/{CANDIDATE}"), key=attempt_number)
    if not archives:
        raise SystemExit(f"Run {run} has no {CANDIDATE}; its artifact may have expired")
    archive = archives[-1]
    digests = dict(reversed(line.split(maxsplit=1)) for line in
                   archive.with_name("candidate.sha256").read_text().splitlines())
    require_digest(archive, digests[CANDIDATE])
    return archive


COMPARE_APP_NAME = "Shaar compare.app"


def install(package: Path, applications: Path, name: str = "Shaar.app") -> Path:
    target = applications / name
    if target.exists():
        raise SystemExit(f"{target} already exists")
    if package.suffix == ".zip":
        if name == "Shaar.app":
            subprocess.run(["ditto", "-x", "-k", package, applications], check=True)
        else:
            with tempfile.TemporaryDirectory(dir=applications) as stage:
                subprocess.run(["ditto", "-x", "-k", package, stage], check=True)
                (Path(stage) / "Shaar.app").rename(target)
    else:
        with tempfile.TemporaryDirectory() as mount:
            subprocess.run(["hdiutil", "attach", "-nobrowse", "-readonly", "-quiet", "-mountpoint", mount, package],
                           check=True)
            try:
                subprocess.run(["ditto", Path(mount) / "Shaar.app", target], check=True)
            finally:
                subprocess.run(["hdiutil", "detach", "-quiet", mount], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", target], check=True)
    return target


def designated_requirement(app: Path) -> str:
    """How macOS recognizes this app after an update."""
    said = subprocess.run(["codesign", "-d", "-r-", app], check=True, capture_output=True, text=True).stdout
    return next(line.split("designated => ", 1)[1] for line in said.splitlines() if "designated => " in line)


def require_recorded_requirement(release: Path) -> None:
    """release.sh compares a new app with the recorded requirement, so it must be that of the release."""
    actual, recorded = designated_requirement(release), REQUIREMENT.read_text().strip()
    if actual != recorded:
        raise SystemExit(f"{REQUIREMENT.name} says {recorded}, the release has {actual}")


def read_artifact_metadata(archive: Path) -> dict[str, str]:
    """Read optional metadata.json from the downloaded candidate artifact directory."""
    meta_path = archive.with_name("metadata.json")
    if not meta_path.is_file():
        return {}
    try:
        raw = json.loads(meta_path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    if not isinstance(raw, dict):
        return {}
    return {str(key): str(value) for key, value in raw.items()
            if isinstance(value, (str, int, float)) and str(value).strip()}


def write_install_meta(path: Path, meta: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", required=True, help="a name in Tests/RealWindowTests/builds.json")
    parser.add_argument("--run", default="", help="the Source checks run that has the candidate")
    parser.add_argument("--compare-run", default="",
                        help="optional second Source checks run (or 'production') to install as Shaar compare.app")
    parser.add_argument("--applications", type=Path, default=Path("/Applications"))
    parser.add_argument("--meta", type=Path,
                        default=Path(os.environ.get("REAL_WINDOW_META", str(DEFAULT_META))),
                        help="write install metadata JSON to this path")
    options = parser.parse_args()
    if os.environ.get("GITHUB_ACTIONS") != "true":
        parser.error("this installs into Applications; it runs on GitHub Actions only")
    repository = os.environ["GITHUB_REPOSITORY"]
    build = json.loads(BUILDS.read_text())[options.build]
    if "release" not in build and not options.run:
        parser.error("a candidate needs --run")
    with tempfile.TemporaryDirectory() as directory:
        if "release" in build:
            source = f"release {build['release']}"
            package = download_release(repository, build["release"], Path(directory))
            meta: dict = {"build": options.build, "source": source, "release": build["release"]}
        else:
            run = int(options.run)
            metadata = candidate_metadata(repository, run)
            sha = metadata.get("headSha", "")
            branch = metadata.get("headBranch", "")
            extra = f" (commit {sha}, branch {branch})" if sha else ""
            source = f"Source checks run {run}{extra}"
            package = download_candidate(repository, run, Path(directory))
            meta = {"build": options.build, "source": source, "run": run, "headSha": sha, "headBranch": branch}
            if artifact_meta := read_artifact_metadata(package):
                meta["metadata"] = artifact_meta
        meta["sha256"] = sha256(package)
        installed = install(package, options.applications)
        if "release" in build:
            require_recorded_requirement(installed)
        if compare_requested := options.compare_run.strip():
            compare_id = (newest_production_run(repository) if compare_requested == "production"
                          else int(compare_requested))
            compare_dir = Path(directory) / "compare"
            compare_dir.mkdir()
            compare_pkg = download_candidate(repository, compare_id, compare_dir)
            compare_installed = install(compare_pkg, options.applications, name=COMPARE_APP_NAME)
            compare_md = candidate_metadata(repository, compare_id)
            compare_info: dict = {
                "run": compare_id,
                "headSha": compare_md.get("headSha", ""),
                "headBranch": compare_md.get("headBranch", ""),
                "sha256": sha256(compare_pkg),
                "path": str(compare_installed),
            }
            if artifact_meta := read_artifact_metadata(compare_pkg):
                compare_info["metadata"] = artifact_meta
            meta["compare"] = compare_info
            print(f"Installed {compare_installed} from Source checks run {compare_id}")
        write_install_meta(options.meta, meta)
        print(f"Installed {installed} from {source}")


if __name__ == "__main__":
    main()
