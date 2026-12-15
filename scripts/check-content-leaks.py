#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Reject personal data and AI attribution in new commits, which are public once pushed."""

import argparse
import sys

from ci_support import ROOT
from git_content import ci_range, run_main
from leak_check import range_errors, staged_errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--staged", action="store_true", help="Check the lines the index adds to HEAD")
    parser.add_argument("--tree-only", action="store_true")
    options = parser.parse_args()
    if options.tree_only:
        print("Staged-tree scan selected; the pre-commit hook checks the index before the snapshot.")
        return 0
    errors = staged_errors(ROOT) if options.staged else range_errors(ROOT, *ci_range(ROOT))
    for error in errors:
        print(error, file=sys.stderr)
    return int(bool(errors))


if __name__ == "__main__":
    raise SystemExit(run_main(main))
