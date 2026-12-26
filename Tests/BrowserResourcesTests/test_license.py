# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import importlib.util
import json
import shutil
import struct
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("acknowledgements", ROOT / "scripts/acknowledgements.py")
notices = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(notices)


class LicenseTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.contents = Path(temporary.name)
        self.resources = self.contents / "Resources"
        tools = self.resources / "FrameworkDevTools"
        shutil.copytree(ROOT / "ThirdParty/FrameworkDevTools/licenses", tools / "licenses")
        for tool in notices.TOOLS:
            (tools / tool).mkdir()
        for path in ("ChromiumEngine", "PublicSuffix", "Fonts", notices.SYMBOLS):
            (self.resources / path).mkdir(parents=True)
        for file in ("NOTICE", "LICENSE", "THIRD_PARTY_NOTICES.md"):
            shutil.copyfile(ROOT / file, self.resources / "ChromiumEngine" / file)
        shutil.copytree(ROOT / "Resources/Privacy", self.resources / "Privacy")
        shutil.copyfile(ROOT / "Resources/Fonts/OFL.txt", self.resources / "Fonts/OFL.txt")
        shutil.copyfile(ROOT / "ThirdParty/PublicSuffix/LICENSE", self.resources / "PublicSuffix/LICENSE")
        (self.resources / "Fonts/ArcusisSans.ttf").touch()
        symbols = self.resources / notices.SYMBOLS
        (symbols / "material-symbols-outlined.woff2").touch()
        (symbols / "LICENSE").write_text("font license")

    def test_missing_empty_or_symlinked_license_fails_staging(self):
        license_path = self.resources / "FrameworkDevTools/licenses/angular-LICENSE"
        license_path.unlink()
        with self.assertRaisesRegex(ValueError, "angular-LICENSE"):
            notices.stage(self.contents, "appstore")
        license_path.write_text("   ")
        with self.assertRaisesRegex(ValueError, "empty notice"):
            notices.stage(self.contents, "appstore")
        license_path.unlink()
        license_path.symlink_to(ROOT / "LICENSE")
        with self.assertRaisesRegex(ValueError, "angular-LICENSE"):
            notices.stage(self.contents, "appstore")

    def test_an_unlisted_font_tool_or_framework_needs_a_notice(self):
        for item in ("Resources/Fonts/Other.ttf", "Resources/FrameworkDevTools/new",
                     "Frameworks/Other.framework"):
            with self.subTest(item=item):
                path = self.contents / item
                path.mkdir(parents=True)
                with self.assertRaises(ValueError):
                    notices.stage(self.contents, "appstore")
                path.rmdir()

    def test_check_rejects_removed_component_and_wrong_distribution(self):
        notices.stage(self.contents, "appstore")
        notices.stage(self.contents, "appstore", check=True)
        index = self.resources / "Acknowledgements.json"
        catalog = json.loads(index.read_text())
        catalog["components"].pop()
        index.write_text(json.dumps(catalog, ensure_ascii=False))
        with self.assertRaisesRegex(ValueError, "do not match"):
            notices.stage(self.contents, "appstore", check=True)
        with self.assertRaisesRegex(ValueError, "framework"):
            notices.stage(self.contents, "developerid")

    def test_chromium_pack_preserves_duplicate_entries_and_plain_text(self):
        product = ('<div class="product"><span class="title">A &amp; B</span>'
                   '<span class="homepage"><a href="https://example.org/">homepage</a></span>'
                   '<div class="license"><pre>one\n&lt;two&gt;</pre></div></div>')
        page = notices.MARKER + (product * 2).encode()
        pack = struct.pack("<IIHHHIHI", 5, 1, 1, 0, 7, 24, 0, 24 + len(page)) + page
        entries = notices.chromium_components(notices.credits_page(pack))
        self.assertEqual([entry["name"] for entry in entries], ["A & B", "A & B"])
        self.assertTrue(entries[1]["text"].endswith("one\n<two>"))
        with self.assertRaises(ValueError):
            notices.credits_page(pack[:-1])
        with self.assertRaises(ValueError):
            notices.chromium_components(product + product.replace("one\n&lt;two&gt;", ""))
