#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Reject .scrollIndicators(.hidden) in Swift sources; use .scrollIndicators(.never) instead."""

import re
import sys
from pathlib import Path

from ci_support import ROOT

FORBIDDEN = re.compile(r"\.scrollIndicators\(\s*\.hidden\b")


def scroll_indicator_errors(root: Path) -> list[str]:
    errors: list[str] = []
    sources = root / "Sources"
    if not sources.is_dir():
        return errors
    for path in sorted(sources.rglob("*.swift")):
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if FORBIDDEN.search(line):
                errors.append(
                    f"{path.relative_to(root)}:{number}: use .scrollIndicators(.never) instead of "
                    ".scrollIndicators(.hidden); macOS ignores .hidden when AppleShowScrollBars = Always"
                )
    return errors


def main() -> int:
    errors = scroll_indicator_errors(ROOT)
    for error in errors:
        print(error, file=sys.stderr)
    return int(bool(errors))


if __name__ == "__main__":
    raise SystemExit(main())
