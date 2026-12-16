# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The engine patch series still applies to the Shaar layer it is built on.

Some engine patches also edit or add files under chrome/browser/shaar. The source build copies
the layer first and then applies the series, so a layer change that moves a patch's context
breaks every engine build. This replays only those layer hunks, in manifest order, on a copy
of the layer, which needs no Chromium checkout.
"""

import json
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
ENGINE = REPO / "ThirdParty/ChromiumEngine"
LAYER_PREFIX = "chrome/browser/shaar/"


def touches_layer(patch: Path) -> bool:
    return any(line.startswith(("--- a/" + LAYER_PREFIX, "+++ b/" + LAYER_PREFIX))
               for line in patch.read_text().splitlines())


def series_patches() -> list[Path]:
    manifest = json.loads((ENGINE / "source-build.json").read_text())
    return [REPO / entry["file"] for entry in manifest["patches"]]


class LayerPatchHunkTests(unittest.TestCase):
    def test_series_layer_hunks_apply_in_order_to_the_layer(self):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            shutil.copytree(ENGINE / "layer/chrome/browser/shaar", root / LAYER_PREFIX)
            for patch in filter(touches_layer, series_patches()):
                result = subprocess.run(
                    ["git", "apply", "--whitespace=nowarn", f"--include={LAYER_PREFIX}*", str(patch)],
                    cwd=root, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, f"{patch.name}: {result.stderr.strip()}")


if __name__ == "__main__":
    unittest.main()
