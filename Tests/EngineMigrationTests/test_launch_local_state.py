# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Exercise the private pre-launch bridge without loading Chromium."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


BRIDGE = Path(__file__).resolve().parents[2] / "Sources/ChromiumBridge"


class LaunchLocalStateTests(unittest.TestCase):
    def test_launch_uses_one_read_and_one_atomic_write_site(self):
        backend = (BRIDGE / "ChromiumShaarBackend.mm").read_text()
        self.assertEqual(backend.count("ARCPrepareLaunchLocalState(directory)"), 1)
        self.assertNotIn("ARCDisableBackgroundMode(directory)", backend)
        self.assertNotIn("ARCDisableHttpsFirstDialog(directory)", backend)
        source = (BRIDGE / "ChromiumLocalState.mm").read_text()
        update = source.split("static BOOL ARCUpdateLocalState(")[1].split("\n}")[0]
        self.assertEqual(update.count("ARCReadLocalState("), 1)
        self.assertEqual(update.count("writeToURL:url options:NSDataWritingAtomic"), 1)

    @unittest.skipUnless(sys.platform == "darwin", "Requires Foundation")
    def test_launch_merge_is_idempotent_and_preserves_malformed_data(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            main = root / "main.mm"
            main.write_text("""
#import <Foundation/Foundation.h>
BOOL ARCPrepareLaunchLocalState(NSURL *);
int main() {
  @autoreleasepool {
    return ARCPrepareLaunchLocalState([NSURL fileURLWithPath:@"." isDirectory:YES]) ? 0 : 1;
  }
}
""")
            tool = root / "prepare"
            subprocess.run([
                "xcrun", "clang++", "-fobjc-arc", "-framework", "Foundation",
                BRIDGE / "ChromiumLocalState.mm", BRIDGE / "ChromiumHttpsOnly.mm",
                main, "-o", tool,
            ], check=True)
            state = root / "Local State"
            flags = ["test@1", "https-first-dialog-ui@1"]
            data = {"browser": {"enabled_labs_experiments": flags, "keep": 7},
                    "async_dns": {"keep": 9},
                    "background_mode": {"enabled": True, "keep": 8}}
            state.write_text(json.dumps(data))
            subprocess.run([tool], cwd=root, check=True)
            data["async_dns"]["enabled"] = False
            flags[1] = "https-first-dialog-ui@2"
            data["background_mode"]["enabled"] = False
            self.assertEqual(json.loads(state.read_text()), data)
            before = state.stat()
            self.assertEqual(before.st_mode & 0o777, 0o600)
            subprocess.run([tool], cwd=root, check=True)
            self.assertEqual(state.stat().st_ino, before.st_ino)
            for settings in ({"async_dns": {"enabled": True}},
                             {"async_dns": {"enabled": False}},
                             {"async_dns": "custom"},
                             {"dns_over_https": {"mode": "secure", "templates": "https://dns.example/dns-query"}},
                             {"dns_over_https": {"mode": "automatic"}}):
                expected = {**data, **settings}
                if "async_dns" not in settings:
                    expected.pop("async_dns")
                state.write_text(json.dumps(expected))
                subprocess.run([tool], cwd=root, check=True)
                self.assertEqual(json.loads(state.read_text()), expected)
            for key in ("BuiltInDnsClientEnabled", "DnsOverHttpsMode", "DnsOverHttpsTemplates"):
                state.write_text("{}")
                subprocess.run([tool, "-" + key, "1"], cwd=root, check=True)
                self.assertNotIn("async_dns", json.loads(state.read_text()))
            state.write_text('{"browser":"custom"}')
            self.assertEqual(subprocess.run([tool], cwd=root).returncode, 1)
            self.assertEqual(json.loads(state.read_text()), {
                "browser": "custom", "async_dns": {"enabled": False}, "background_mode": {"enabled": False}})
            state.write_text("{broken")
            self.assertEqual(subprocess.run([tool], cwd=root).returncode, 1)
            self.assertEqual(state.read_text(), "{broken")


if __name__ == "__main__":
    unittest.main()
