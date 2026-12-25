#!/bin/sh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Run the Shaar checks for a Git hook, or the earlier hook when this checkout has no checks.
set -eu
root=$(git rev-parse --show-toplevel)
stage=$(basename "$0")
cd "$root"
case "$stage" in pre-commit | commit-msg | pre-push) managed=1 ;; *) managed=0 ;; esac
if [ "$managed" = 1 ] && [ -f scripts/hook-checks.py ]; then
  if [ ! -x .venv/bin/python ]; then
    echo 'Shaar hooks require the configured .venv Python; see CONTRIBUTING.md.' >&2
    exit 1
  fi
  exec .venv/bin/python scripts/hook-checks.py "$stage" "$@"
fi
# Keep prior guards active when checking out a version predating these hooks.
previous=$(git config --worktree --path --get shaar.previousHooksPath || true)
if [ "$managed" = 1 ]; then
  echo 'Shaar hook runner absent in this checkout; delegating to previous hooks.' >&2
fi
if [ -n "$previous" ] && [ -x "$previous/$stage" ]; then
  exec "$previous/$stage" "$@"
fi
