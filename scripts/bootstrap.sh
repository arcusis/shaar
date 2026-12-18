#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# First-run setup for a checkout: the .venv that scripts, hooks and tests use, its hash-pinned
# requirements, and the pinned check tools (Gitleaks, actionlint, shellcheck) in build/ci-tools.
# Safe to rerun. It never installs Git hooks or changes Git configuration.
set -euo pipefail
cd "$(dirname "$0")/.."
required=$(cut -d. -f1-2 .python-version)
python="${BOOTSTRAP_PYTHON:-python$required}"

# Print 1 when the interpreter is at least the major.minor version in .python-version.
supported() {
  "$1" -c 'import sys; required = tuple(map(int, sys.argv[1].split("."))); print(int(sys.version_info[:2] >= required))' \
    "$required" 2>/dev/null || echo 0
}

if [[ ! -x .venv/bin/python ]]; then
  if [[ "$(supported "$python")" != 1 ]]; then
    echo "error: $python is missing or older than Python $required. Install Python $required" >&2
    echo "(for example: uv python install $required) or set BOOTSTRAP_PYTHON to a newer interpreter." >&2
    exit 1
  fi
  "$python" -m venv .venv
elif [[ "$(supported .venv/bin/python)" != 1 ]]; then
  echo "error: .venv is older than Python $required (stock macOS Python 3.9 cannot import the hook code)." >&2
  echo "Remove .venv and rerun bash scripts/bootstrap.sh." >&2
  exit 1
fi
.venv/bin/python -m pip install --quiet --require-hashes --only-binary=:all: -r scripts/release-requirements.txt
.venv/bin/python scripts/install-ci-tools.py
echo "Ready: .venv ($(.venv/bin/python -V 2>&1)) and pinned tools in build/ci-tools."
echo "Optional: .venv/bin/python scripts/install-hooks.py installs the pre-commit and pre-push gates."
