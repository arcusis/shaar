#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Unified CLI entrypoint for Office Mac test lab commands: verify, bench, and real-window."""

from __future__ import annotations

from pathlib import Path
import sys
from typing import Sequence

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    from lab import bench, real_window, verify  # type: ignore[no-redef]
else:
    from . import bench, real_window, verify


COMMANDS = {
    "verify": verify.main,
    "bench": bench.main,
    "real-window": real_window.main,
}


def main(argv: Sequence[str] | None = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if not args or args[0] in ("-h", "--help"):
        print(
            "Usage: scripts/lab/cli.py <verify|bench|real-window> [args...]\n\n"
            "Subcommands:\n"
            "  verify       Sync worktree to Office Mac, build incrementally, run changed tests + coverage\n"
            "  bench        Compare two builds with alternating order (>= 10 rounds, median & worst)\n"
            "  real-window  Run safe real-window scenarios on Office Mac with host/audio/screen guards"
        )
        return 0
    command, rest = args[0], args[1:]
    handler = COMMANDS.get(command)
    if handler is None:
        print(f"Unknown lab subcommand: {command!r}. Choose from: {', '.join(COMMANDS)}", file=sys.stderr)
        return 2
    return handler(rest)


if __name__ == "__main__":
    raise SystemExit(main())
