# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Compare the numeric engine IDs the app sends with the patched engine headers.

The engine IDs live in `shaar_engine.h` and the command name table in
`shaar_devtools.cc`. Both are changed by the patch series, so the test applies
the series from `source-build.json` to those two files and reads the result.
"""

import json
import re
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
LAYER = ENGINE / "layer"
HEADER = "chrome/browser/shaar/public/shaar_engine.h"
COMMAND_TABLE = "chrome/browser/shaar/devtools/shaar_devtools.cc"
BRIDGE_DEVTOOLS = ROOT / "Sources/ChromiumBridge/ChromiumDevTools.mm"
BRIDGE_BACKEND = ROOT / "Sources/ChromiumBridge/ChromiumShaarBackend.mm"


def apply_patch_series(directory):
    for relative in (HEADER, COMMAND_TABLE):
        target = directory / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text((LAYER / relative).read_text())
    manifest = json.loads((ENGINE / "source-build.json").read_text())
    for entry in manifest["patches"]:
        subprocess.run(
            ["git", "apply", f"--include={HEADER}", f"--include={COMMAND_TABLE}",
             "--directory=.", str(ROOT / entry["file"])],
            cwd=directory, check=True, capture_output=True, text=True)


def enum_values(header, enum_name):
    match = re.search(r"typedef enum \{(.*?)\} " + enum_name + ";", header, re.S)
    if not match:
        raise AssertionError(f"{enum_name} is missing from the patched header")
    return {name: int(value)
            for name, value in re.findall(r"(\w+)\s*=\s*(\d+)", match.group(1))}


def engine_command_ids(header, table):
    """Map each protocol method the engine accepts to its command ID."""
    constants = enum_values(header, "shaar_devtools_command")
    names = re.findall(r'\{\s*(SHAAR_DEVTOOLS_\w+),\s*"([\w.]+)"', table)
    return {method: constants[constant] for constant, method in names}


def bridge_command_ids(source):
    start = source.index("ShaarDevToolsCommandIDs()")
    block = source[start:source.index("NSUInteger ShaarDevToolsCommandID(", start)]
    return re.findall(r'@"([A-Za-z]+\.[A-Za-z]+)":\s*@(\d+)', block)


def constant_value(source, name):
    match = re.search(name + r"\s*=\s*(?:static_cast<shaar_operation>\()?(\d+)", source)
    if not match:
        raise AssertionError(f"{name} is missing from the bridge")
    return int(match.group(1))


class EngineIDContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temporary = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temporary.cleanup)
        directory = Path(temporary.name)
        apply_patch_series(directory)
        header = (directory / HEADER).read_text()
        cls.engine_commands = engine_command_ids(header, (directory / COMMAND_TABLE).read_text())
        cls.engine_operations = enum_values(header, "shaar_operation")

    def test_patched_enum_numbers_the_dom_commands_after_the_dialog_command(self):
        self.assertEqual(self.engine_commands["Page.handleJavaScriptDialog"], 45)
        self.assertEqual(self.engine_commands["DOM.requestChildNodes"], 46)
        self.assertEqual(self.engine_commands["DOM.resolveNode"], 60)
        self.assertEqual(self.engine_commands["Runtime.callFunctionOn"], 61)
        self.assertEqual(self.engine_commands["DOM.getOuterHTML"], 62)
        self.assertEqual(self.engine_commands["Page.disable"], 63)
        self.assertEqual(self.engine_commands["CSS.forcePseudoState"], 64)

    def test_bridge_sends_the_engine_id_for_every_method(self):
        sent = bridge_command_ids(BRIDGE_DEVTOOLS.read_text())
        self.assertGreater(len(sent), 60)
        self.assertEqual(len(sent), len({method for method, _ in sent}), "duplicate bridge method")
        for method, identifier in sent:
            with self.subTest(method=method):
                self.assertIn(method, self.engine_commands, "the engine has no such command")
                self.assertEqual(int(identifier), self.engine_commands[method])

    def test_bridge_does_not_derive_ids_from_list_position(self):
        source = BRIDGE_DEVTOOLS.read_text()
        self.assertNotIn("index + 1", source)
        self.assertNotIn("indexOfObject:method", source)

    def test_operation_ids_copied_into_the_bridge_match_the_engine(self):
        backend = BRIDGE_BACKEND.read_text()
        copies = {
            "SHAAR_OP_DEVICE_CHOOSER_DECISION": constant_value(backend, "kShaarDeviceChooserDecision"),
        }
        for name, copied in copies.items():
            with self.subTest(operation=name):
                self.assertEqual(copied, self.engine_operations[name])


if __name__ == "__main__":
    unittest.main()
