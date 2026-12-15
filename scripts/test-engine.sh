#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ! -x .venv/bin/python ]]; then
  echo "error: .venv/bin/python not found; run: python3.13 -m venv .venv && .venv/bin/python -m pip install --require-hashes --only-binary=:all: -r scripts/release-requirements.txt" >&2
  exit 1
fi
bash scripts/bundle-app.sh --with-engine --verification
exec .venv/bin/python scripts/engine_fixture.py "$@"
