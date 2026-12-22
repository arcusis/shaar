# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import importlib.util
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
SPEC = importlib.util.spec_from_file_location("ci_stage", ROOT / "scripts/ci-stage.py")
STAGES = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(STAGES)

# Builds into the release products, as SwiftPM does. Only the verification setting makes test code.
SWIFT = """
echo "$SHAAR_PACKAGE_VERIFICATION_BUILD $*" >> "$TEST_LOG"
products=build/swiftpm/default/out
case "$*" in
  *--show-bin-path*) echo "$PWD/$products" ;;
  *) echo test > "$products/ArcusisBrowser"
     [[ -z "${TEST_BUILD_FAILS:-}" ]] ;;
esac
"""


class RelaunchTestAppTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.log = self.root / "log"
        self.products = self.root / "build/swiftpm/default"
        self.release = self.root / "build/Shaar.app/Contents"
        self.test_app = self.root / "build/Shaar Relaunch Test.app/Contents"
        (self.root / "scripts").mkdir()
        shutil.copy(ROOT / "scripts/build-relaunch-test-app.sh", self.root / "scripts")
        (self.products / "out").mkdir(parents=True)
        (self.products / "out/ArcusisBrowser").write_text("release\n")
        (self.release / "MacOS").mkdir(parents=True)
        (self.release / "MacOS/ArcusisBrowser").write_text("release\n")
        self.release_info = {"CFBundleIdentifier": "com.example.browser",
                             "CFBundleExecutable": "ArcusisBrowser", "CFBundleVersion": "7"}
        (self.release / "Info.plist").write_bytes(plistlib.dumps(self.release_info))
        self.tool("swift", SWIFT)
        self.tool("codesign", 'echo "codesign $*" >> "$TEST_LOG"\n')
        self.tool("otool", 'echo "  path $PWD/build/swiftpm/default/out/PackageFrameworks (offset 12)"\n')
        self.tool("install_name_tool", 'echo "install_name_tool $*" >> "$TEST_LOG"\n')

    def tool(self, name: str, body: str) -> None:
        path = self.root / "tools" / name
        path.parent.mkdir(exist_ok=True)
        path.write_text("#!/bin/bash\nset -euo pipefail\n" + body)
        path.chmod(0o755)

    def build(self, **environment) -> subprocess.CompletedProcess:
        return subprocess.run(
            ["bash", str(self.root / "scripts/build-relaunch-test-app.sh")], capture_output=True, text=True,
            env=dict(os.environ, PATH=f"{self.root / 'tools'}:{os.environ['PATH']}",
                     TEST_LOG=str(self.log), **environment))

    def assert_release_is_untouched(self):
        self.assertEqual((self.products / "out/ArcusisBrowser").read_text(), "release\n")
        self.assertEqual([path.name for path in self.products.parent.iterdir()], ["default"])
        self.assertEqual((self.release / "MacOS/ArcusisBrowser").read_text(), "release\n")
        self.assertEqual(plistlib.loads((self.release / "Info.plist").read_bytes()), self.release_info)

    def test_the_test_app_is_the_release_app_with_the_test_executable(self):
        result = self.build()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.test_app / "MacOS/ArcusisBrowser").read_text(), "test\n")
        self.assertEqual(plistlib.loads((self.test_app / "Info.plist").read_bytes()), {
            **self.release_info,
            "CFBundleIdentifier": "com.arcusis.browser.engine-preview",
            "ShaarDataFolderName": "Shaar Engine Preview",
            "ShaarCacheFolderName": "Shaar Engine Preview",
            "ShaarUseMockKeychain": True,
        })
        app = "build/Shaar Relaunch Test.app"
        frameworks = self.products / "out/PackageFrameworks"
        swift = "1 build --manifest-cache none --scratch-path build/swiftpm/default -c release"
        self.assertEqual(self.log.read_text().splitlines(), [
            f"{swift} --product ArcusisBrowser", f"{swift} --show-bin-path",
            f"install_name_tool -delete_rpath {frameworks} {app}/Contents/MacOS/ArcusisBrowser",
            f"codesign --force --timestamp=none --sign - {app}",
            f"codesign --verify --deep --strict {app}"])
        self.assert_release_is_untouched()

    def test_a_failed_build_gives_the_release_products_back(self):
        self.assertNotEqual(self.build(TEST_BUILD_FAILS="1").returncode, 0)
        self.assertFalse(self.test_app.exists())
        self.assert_release_is_untouched()

    def test_it_needs_the_release_app(self):
        shutil.rmtree(self.release.parent)
        result = self.build()
        self.assertEqual(result.returncode, 1)
        self.assertIn("run bash scripts/bundle-app.sh --with-engine first", result.stderr)
        self.assertFalse(self.log.exists())

    def shipping_steps(self, failing: str = "") -> list[str]:
        checks = mock.Mock(directory=Path("evidence"), results=[])
        checks.run.side_effect = lambda name, arguments: int(name == failing)
        with mock.patch.object(STAGES, "Commands", return_value=checks), \
                mock.patch.object(STAGES.signal, "signal"), \
                mock.patch("sys.argv", ["ci-stage.py", "shipping"]):
            STAGES.main()
        return [call.args[0] for call in checks.run.call_args_list]

    def test_the_shipping_stage_builds_it_after_the_candidate_is_archived(self):
        steps = self.shipping_steps()
        self.assertEqual(steps[-3:], ["sparkle-update", "relaunch-test-build", "sparkle-relaunch"])
        self.assertLess(steps.index("sbom"), steps.index("relaunch-test-build"))
        self.assertNotIn("sparkle-relaunch", self.shipping_steps("relaunch-test-build"))


if __name__ == "__main__":
    unittest.main()
