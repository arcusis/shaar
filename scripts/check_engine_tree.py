#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Prove that an engine source tree holds only what the pinned inputs give.

Usage: python3 scripts/check_engine_tree.py <build-root>

Every checkout has to stand at its pinned commit. The files that differ from
those commits are made a second time, from the commits, the upstream series, the
layer, the DevTools overlay and our patches, and compared byte by byte. The
result goes to tree-check.json in the build root. A difference ends with 1.
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from types import ModuleType
from typing import Any


REPO = Path(__file__).resolve().parents[1]
OVERLAY = "third_party/devtools-frontend/src/front_end/panels/shaar"
RECORD = "tree-check.json"


def load_builder() -> ModuleType:
    spec = importlib.util.spec_from_file_location(
        "engine_builder", REPO / "scripts/build-chromium-157-source.py")
    if spec is None or spec.loader is None:
        raise RuntimeError("cannot load the engine builder")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def git(checkout: Path, *arguments: str, stdin: bytes | None = None) -> bytes:
    environment = {**os.environ, "GIT_OPTIONAL_LOCKS": "0"}
    return subprocess.run(["git", "-C", str(checkout), *arguments], input=stdin,
                          stdout=subprocess.PIPE, check=True, env=environment).stdout


def checkouts(source: Path, pinned: dict[str, str]) -> list[str]:
    """Return the checkouts below the source, longest path first; "" is Chromium itself."""
    present = [path for path in pinned if (source / path / ".git").exists()]
    return sorted(present, key=len, reverse=True)


def owner(path: str, directories: list[str]) -> tuple[str, str]:
    for directory in directories:
        if not directory:
            return "", path
        if path.startswith(directory + "/"):
            return directory, path[len(directory) + 1:]
    raise RuntimeError(f"no checkout holds {path}")


def changed_files(source: Path, directory: str) -> set[str]:
    """Files that differ from the commit, and new ones that Git does not ignore."""
    checkout = source / directory
    listing = git(checkout, "status", "--porcelain=v1", "-z", "--untracked-files=all",
                  "--ignore-submodules=all", "--no-renames")
    names = {os.fsdecode(record[3:]) for record in listing.split(b"\0") if record}
    files = {name for name in names if not (checkout / name / ".git").exists()}
    return {f"{directory}/{name}" if directory else name for name in files}


def extract(source: Path, directories: list[str], paths: set[str], scratch: Path) -> None:
    """Write the committed content of the paths to the scratch tree."""
    groups: dict[str, list[str]] = {}
    for path in sorted(paths):
        directory, name = owner(path, directories)
        groups.setdefault(directory, []).append(name)
    for directory, names in groups.items():
        request = "".join(f"HEAD:{name}\n" for name in names).encode()
        output = git(source / directory, "cat-file", "--batch", stdin=request)
        position = 0
        for name in names:
            end = output.index(b"\n", position)
            header = output[position:end].split()
            position = end + 1
            if header[-1] == b"missing":
                continue
            size = int(header[2])
            target = scratch / directory / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(output[position:position + size])
            position += size + 1


def pinned_commits(root: Path) -> dict[str, str]:
    environment = {**os.environ, "DEPOT_TOOLS_UPDATE": "0",
                   "PATH": f"{root / 'depot_tools'}:{os.environ.get('PATH', '')}"}
    listing = subprocess.run(["gclient", "revinfo", "--output-json", "-"],
                             cwd=root / "chromium_git/chromium", env=environment,
                             stdout=subprocess.PIPE, check=True, text=True).stdout
    commits: dict[str, str] = {}
    for name, entry in json.loads(listing[listing.index("{"):]).items():
        revision = entry.get("rev")
        if revision and len(revision) == 40 and (name == "src" or name.startswith("src/")):
            commits[name[4:]] = revision
    return commits


def replay_paths(builder: ModuleType, root: Path) -> set[str]:
    ungoogled = root / "ungoogled-chromium"
    patches = [*builder.ungoogled_series(ungoogled),
               *builder.macos_series(root / "ungoogled-chromium-macos/patches"),
               *(REPO / entry["file"] for entry in builder.ordered_shaar_patches())]
    paths = {path for patch in patches for path in builder.patch_touched_paths(patch)}
    paths.update(line for line in
                 (ungoogled / "domain_substitution.list").read_text().splitlines() if line)
    return paths


def replay(builder: ModuleType, root: Path, scratch_root: Path, scratch: Path) -> None:
    """Make the changed files again with the steps of the builder."""
    for name in ("ungoogled-chromium", "ungoogled-chromium-macos"):
        shutil.copytree(root / name, scratch_root / name, ignore=shutil.ignore_patterns(".git"))
    receipt: dict[str, Any] = {}
    builder.apply_upstream_stack(scratch, scratch_root, receipt, None)
    builder.copy_layer(scratch)
    subprocess.run([sys.executable, str(REPO / "scripts/stage-shaar-devtools-frontend.py"),
                    "--destination", str(scratch / OVERLAY)], check=True,
                   stdout=subprocess.DEVNULL)
    builder.apply_shaar_patches(scratch, scratch_root, receipt)


def content(path: Path) -> bytes | None:
    if path.is_symlink():
        return os.fsencode(os.readlink(path))
    return path.read_bytes() if path.is_file() else None


def files_of(directory: Path) -> set[str]:
    return {path.relative_to(directory).as_posix() for path in directory.rglob("*")
            if path.is_file() or path.is_symlink()}


def differences(source: Path, scratch: Path, changed: set[str],
                deleted: frozenset[str] = frozenset()) -> list[str]:
    """Compare what the replay made with the tree, in both directions.

    The replay deletes the files in deleted, so they have to be missing in the tree too.
    """
    made = files_of(scratch)
    unknown = sorted(path for path in changed - made if content(source / path) is not None)
    removed = sorted(path for path in changed - made - deleted if content(source / path) is None)
    wrong = sorted(path for path in made if content(source / path) != content(scratch / path))
    return [*(f"not from the pinned inputs: {path}" for path in unknown),
            *(f"missing in the tree: {path}" for path in removed),
            *(f"other content: {path}" for path in wrong)]


def check(root: Path) -> dict[str, Any]:
    builder = load_builder()
    builder.verify_manifest_hashes()
    source = root / "chromium_git/chromium/src"
    pinned = {**pinned_commits(root), "": builder.SPEC["chromium"]["commit"]}
    directories = checkouts(source, pinned)
    with ThreadPoolExecutor(4) as pool:
        heads = pool.map(lambda name: git(source / name, "rev-parse", "HEAD").decode().strip(),
                         directories)
        problems = [f"wrong commit: {name or 'src'}" for name, head
                    in zip(directories, heads) if head != pinned[name]]
        changed = set().union(*pool.map(lambda name: changed_files(source, name), directories))
    with tempfile.TemporaryDirectory(prefix="tree-check-", dir=root) as temporary:
        scratch_root = Path(temporary)
        scratch = scratch_root / "src"
        extract(source, directories, replay_paths(builder, root), scratch)
        committed = files_of(scratch)
        replay(builder, root, scratch_root, scratch)
        problems += differences(source, scratch, changed,
                                frozenset(committed - files_of(scratch)))
    digest = hashlib.sha256()
    for path in sorted(changed):
        digest.update(path.encode() + b"\0" + (content(source / path) or b"") + b"\0")
    return {"schemaVersion": 1, "status": "failed" if problems else "passed",
            "chromiumCommit": pinned[""], "checkouts": len(directories),
            "changedFiles": len(changed), "changedFilesSha256": digest.hexdigest(),
            "sourceBuildManifestSha256": builder.sha256(builder.SPEC_PATH),
            "problems": problems}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build_root", type=Path)
    root = parser.parse_args().build_root.expanduser().resolve()
    record = check(root)
    (root / RECORD).write_text(json.dumps(record, indent=2, sort_keys=True) + "\n")
    print(json.dumps({**record, "problems": record["problems"][:40]}, indent=2))
    return 1 if record["problems"] else 0


if __name__ == "__main__":
    sys.exit(main())
