#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Remove raw memory dumps from evidence directories before CI uploads them.

CI artifacts of a public repository are public. A minidump or core file holds raw memory, and a raw
macOS crash report holds registers, memory and machine details. None of them can be published, so
they are deleted here and only their name, size and time are kept. Dumps are recognised by content
as well as by name. Symbolic links are removed too, because the upload would follow them out of the
directory. An upload must run only when this step succeeded; see Notebook/Verification/Engine_Test_Strategy.md.

Runs on the runner's own Python, so it also works when the job's setup failed. That Python can be
as old as 3.9.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path


RECORD_NAME = "withheld-files.json"
DUMP_SUFFIXES = {".dmp", ".mdmp", ".core", ".ips", ".crash"}
CRASHPAD_DATABASE = "Crashpad"
MINIDUMP_MAGIC = b"MDMP"
MACH_O_MAGIC = b"\xcf\xfa\xed\xfe"
ELF_MAGIC = b"\x7fELF"
CORE_FILE_TYPE = 4


def is_memory_dump(header: bytes) -> bool:
    if header.startswith(MINIDUMP_MAGIC):
        return True
    if header.startswith(MACH_O_MAGIC):
        return int.from_bytes(header[12:16], "little") == CORE_FILE_TYPE
    return header.startswith(ELF_MAGIC) and int.from_bytes(header[16:18], "little") == CORE_FILE_TYPE


def withhold_reason(path: Path, relative: Path) -> str | None:
    if path.is_symlink():
        return "symbolic link"
    if CRASHPAD_DATABASE in relative.parts[:-1]:
        return "Crashpad database"
    if path.suffix.lower() in DUMP_SUFFIXES:
        return "raw crash file"
    with path.open("rb") as file:
        return "memory dump" if is_memory_dump(file.read(20)) else None


def entries(root: Path) -> list[Path]:
    """Every file and link below the directory, without following links."""
    found = []
    for directory, folders, files in os.walk(root, onerror=raise_error):
        parent = Path(directory)
        found += [parent / name for name in files]
        found += [parent / name for name in folders if (parent / name).is_symlink()]
    return sorted(found)


def raise_error(error: OSError) -> None:
    raise error


def withhold(root: Path) -> list[dict]:
    """Delete what must not be published and record that it existed."""
    withheld = []
    for path in entries(root):
        relative = path.relative_to(root)
        reason = withhold_reason(path, relative)
        if reason is None:
            continue
        details = path.lstat()
        path.unlink()
        withheld.append({
            "file": str(relative), "reason": reason, "bytes": details.st_size,
            "modifiedAt": datetime.fromtimestamp(details.st_mtime, timezone.utc).isoformat(
                timespec="seconds"),
        })
    if withheld:
        (root / RECORD_NAME).write_text(json.dumps(withheld, indent=2) + "\n", encoding="utf-8")
    return withheld


def evidence_directory(value: str) -> Path | None:
    """A directory below the working directory, or None when there is nothing to upload."""
    if not value:
        return None
    path, workspace = Path(value), Path.cwd().resolve()
    resolved = path.resolve()
    if resolved == workspace or not resolved.is_relative_to(workspace):
        raise argparse.ArgumentTypeError(f"evidence must be inside the working directory: {value}")
    if path.is_symlink() or (path.exists() and not path.is_dir()):
        raise argparse.ArgumentTypeError(f"evidence is not a regular directory: {value}")
    return path if path.is_dir() else None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("directories", nargs="+", type=evidence_directory)
    for root in parser.parse_args().directories:
        for item in withhold(root) if root else ():
            print(f"::warning::Not published ({item['reason']}): {item['file']}, "
                  f"{item['bytes']} bytes, {item['modifiedAt']}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
