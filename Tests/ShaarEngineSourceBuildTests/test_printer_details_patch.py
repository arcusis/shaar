# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Printer details for crash reports come from the printers on this Mac (#3997)."""

from pathlib import Path
import hashlib
import json
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = "ThirdParty/ChromiumEngine/patches/0203-shaar-printer-details-from-this-mac.patch"
UNIT_TEST = "printing/shaar_printer_details_unittest.cc"


class PrinterDetailsPatchTests(unittest.TestCase):
    def test_patch_is_listed_with_its_digest(self):
        patches = json.loads((ENGINE / "source-build.json").read_text())["patches"]
        digests = {entry["file"]: entry["sha256"] for entry in patches}
        self.assertEqual(digests[PATCH], hashlib.sha256((ROOT / PATCH).read_bytes()).hexdigest())

    def test_no_printer_is_looked_up_by_name(self):
        lines = (ROOT / PATCH).read_text().splitlines()
        code = [line[1:] for line in lines if line.startswith("+") and "//" not in line]
        self.assertIn("  if (!cups_connection_->GetDests(printers)) {", code)
        self.assertFalse([line for line in code if "GetPrinter(" in line])
        self.assertIn("-      cups_connection_->GetPrinter(printer_name));", lines)

    def test_the_engine_test_is_built(self):
        build = (ENGINE / "layer/chrome/browser/shaar/BUILD.gn").read_text()
        layer_tests = build.split('test("shaar_layer_unittests") {', 1)[1]
        self.assertIn(f'"{UNIT_TEST}"', layer_tests)


if __name__ == "__main__":
    unittest.main()
