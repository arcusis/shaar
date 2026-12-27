#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Validate Notebook wiki links, unique note names and direct index membership."""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import sys


DEFAULT_NOTEBOOK = Path(__file__).resolve().parents[1] / "Notebook"
WIKI_LINK = re.compile(r"(?<!\\)\[\[([^\]\n]+)\]\]")


def navigation_text(path: Path) -> str:
    """Exclude comments and fenced examples, which are not navigation links."""
    lines = []
    fence = None
    in_comment = False
    for line in path.read_text(encoding="utf-8").splitlines():
        if fence is not None:
            marker = re.match(r"^\s{0,3}(`{3,}|~{3,})(.*)$", line)
            if marker and marker[1][0] == fence[0] and len(marker[1]) >= len(fence) and not marker[2].strip():
                fence = None
            continue

        visible = []
        position = 0
        while position < len(line):
            if in_comment:
                end = line.find("-->", position)
                if end < 0:
                    break
                in_comment = False
                position = end + 3
            else:
                start = line.find("<!--", position)
                if start < 0:
                    visible.append(line[position:])
                    break
                visible.append(line[position:start])
                end = line.find("-->", start + 4)
                if end < 0:
                    in_comment = True
                    break
                position = end + 3

        uncommented = "".join(visible)
        marker = re.match(r"^\s{0,3}(`{3,}|~{3,})(.*)$", uncommented)
        if marker:
            fence = marker[1]
        else:
            lines.append(re.sub(r"(`+).*?\1", "", uncommented))
    return "\n".join(lines)


def link_target(source: Path, target: str, names: dict[str, Path]) -> Path:
    """Resolve a vault-relative path without consulting the host's case rules."""
    if not target.lower().endswith(".md"):
        target += ".md"
    if "/" not in target:
        return names.get(target, source.parent / target)
    if target.startswith("Notebook/"):
        return Path(os.path.normpath(target.removeprefix("Notebook/")))
    relative = Path(os.path.normpath(source.parent / target))
    if target.startswith(("./", "../")):
        return relative
    # Obsidian also writes paths from the vault root without the Notebook prefix.
    rooted = Path(target)
    return rooted if names.get(rooted.name) == rooted else relative


def check_notebook(notebook: Path) -> int:
    names: dict[str, Path] = {}
    folded: dict[str, Path] = {}
    failed = False
    for path in sorted(notebook.rglob("*")):
        relative = path.relative_to(notebook)
        if path.is_symlink():
            print(f"Notebook contains symlink: {relative}", file=sys.stderr)
            failed = True
        elif path.suffix.lower() == ".md" and path.is_file():
            previous = folded.setdefault(path.name.casefold(), relative)
            if previous != relative:
                print(f"Notebook name collision: {previous} and {relative}", file=sys.stderr)
                failed = True
            names[path.name] = relative
    if failed:
        return 1

    notes = set(names.values())
    indexes = {path for path in notes if path.name.startswith("_INDEX_")}
    if not indexes:
        print(f"No _INDEX_*.md files found in {notebook}", file=sys.stderr)
        return 1

    links: dict[Path, set[Path]] = {}
    for source in sorted(notes):
        links[source] = set()
        for match in WIKI_LINK.finditer(navigation_text(notebook / source)):
            target = match[1].split("|", 1)[0].split("#", 1)[0].strip()
            if not target:  # Same-document heading
                continue
            path = link_target(source, target, names)
            if path not in notes:
                kind = "index" if source in indexes else "note"
                print(f"Broken Notebook {kind} link: {path} (from {source})", file=sys.stderr)
                failed = True
            else:
                links[source].add(path)

    main = Path("_INDEX_Main.md")
    if main in indexes:
        reachable = {main}
        pending = [main]
        while pending:
            for child in (links[pending.pop()] & indexes) - reachable:
                reachable.add(child)
                pending.append(child)
        for path in sorted(indexes - reachable):
            print(f"Index unreachable from {main}: {path}", file=sys.stderr)
            failed = True

    indexed = set().union(*(links[index] for index in indexes))
    for path in sorted(notes - indexes - indexed):
        print(f"Note not linked from any index: {path}", file=sys.stderr)
        failed = True
    if failed:
        return 1
    print(f"Notebook links OK: {len(notes) - len(indexes)} notes, {len(indexes)} indexes")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--notebook", type=Path, default=DEFAULT_NOTEBOOK)
    args = parser.parse_args()
    if args.notebook.is_symlink() or args.notebook.parent.is_symlink():
        print(f"Notebook root and its parent must not be symlinks: {args.notebook}", file=sys.stderr)
        return 1
    if not args.notebook.is_dir():
        print(f"Notebook path is not a directory: {args.notebook}", file=sys.stderr)
        return 1
    try:
        return check_notebook(args.notebook.resolve())
    except (OSError, UnicodeError) as error:
        print(f"Cannot check Notebook links: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
