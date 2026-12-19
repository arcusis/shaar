#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p output/v5/{frames,proof}
python -B v5/edit.py
python -B plates.py --brand-only
python -B v5/pages.py
if ! python -B capture.py --v5 --check-cache; then
    python -B capture.py --v5
fi
python -B v5/pages.py --details
blender -b --factory-startup --python-exit-code 1 -P v5/stage.py -- 1 2 3 4 5 6 7 8
python -B v5/book.py
