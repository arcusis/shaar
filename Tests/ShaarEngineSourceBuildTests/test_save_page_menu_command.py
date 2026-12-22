# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""File > Save Page As stays bound to the selected live native tab and an optional engine symbol."""

from pathlib import Path
import hashlib
import json
import unittest


ROOT = Path(__file__).resolve().parents[2]
LAYER = ROOT / "ThirdParty/ChromiumEngine/layer"


class SavePageMenuCommandTests(unittest.TestCase):
    def test_engine_symbol_is_optional_exported_and_pinned_in_the_layer_manifest(self):
        header = (LAYER / "chrome/browser/shaar/public/shaar_engine.h").read_text()
        exports = (LAYER / "chrome/browser/shaar/shaar_engine.exports").read_text()
        optional = json.loads((ROOT / "ThirdParty/ChromiumEngine/abi-optional-symbols.json").read_text())
        manifest = json.loads((ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text())

        self.assertIn("shaar_tab_save_page(", header)
        self.assertIn("SHAAR_SAVE_PAGE_HTML_ONLY = 1", header)
        self.assertIn("SHAAR_SAVE_PAGE_SINGLE_FILE = 2", header)
        self.assertIn("_shaar_tab_save_page\n", exports)
        self.assertIn("shaar_tab_save_page", optional["symbols"])
        self.assertNotIn("_shaar_tab_save_page", manifest["requiredExports"])
        layer = manifest["layer"]
        for name in (
            "chrome/browser/shaar/public/shaar_engine.h",
            "chrome/browser/shaar/shaar_engine.exports",
            "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h",
            "chrome/browser/shaar/windows_tabs/shaar_windows_tabs_handlers_unittest.cc",
            "chrome/browser/shaar/windows_tabs/shaar_windows_tabs_lifecycle.cc",
        ):
            self.assertEqual(layer["files"][name], hashlib.sha256((LAYER / name).read_bytes()).hexdigest())

    def test_engine_saves_only_the_selected_tab_to_a_checked_path(self):
        source = (LAYER / "chrome/browser/shaar/windows_tabs/shaar_windows_tabs_lifecycle.cc").read_text()
        body = source.split("shaar_error_code shaar_tab_save_page(", 1)[1].split("\n}\n", 1)[0]

        self.assertIn("browser->GetTabStripModel()->GetActiveWebContents() != contents", body)
        self.assertIn("contents->IsSavable()", body)
        self.assertIn("contents->SavePage(*file, resources, *type)", body)
        self.assertIn("ValidSavePagePath(path)", body)
        self.assertNotIn("SAVE_PAGE_TYPE_AS_COMPLETE_HTML", source)

    def test_layer_unit_tests_cover_the_path_and_format_checks(self):
        header = (LAYER / "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h").read_text()
        tests = (LAYER / "chrome/browser/shaar/windows_tabs/shaar_windows_tabs_handlers_unittest.cc").read_text()
        build = (LAYER / "chrome/browser/shaar/BUILD.gn").read_text()

        self.assertIn("std::optional<base::FilePath> ValidSavePagePath(shaar_bytes path);", header)
        self.assertIn("std::optional<content::SavePageType> ToSavePageType(", header)
        for name in (
            "SavePageFormatsMapToOneFileTypesOnly",
            "SavePagePathMustBeAnAbsoluteFilePath",
            "SavePagePathIsLimitedToPathMaxBytes",
            "SavePageRejectsBadArgumentsBeforeLookup",
        ):
            self.assertIn(f"TEST(ShaarWindowsTabsHandlersTest, {name})", tests)
        layer_tests = build.split('test("shaar_layer_unittests")', 1)[1]
        self.assertIn('"windows_tabs/shaar_windows_tabs_handlers_unittest.cc"', layer_tests)

    def test_file_menu_routes_through_the_selected_bridge_tab(self):
        host = (ROOT / "Sources/ArcusisBrowser/NativeBrowserHost.swift").read_text()
        private_host = (ROOT / "Sources/ArcusisBrowser/PrivateBrowserHost.swift").read_text()
        bridge = (ROOT / "Sources/ChromiumBridge/ChromiumShaarBackend.mm").read_text()

        self.assertIn('add(.savePage, "Save Page As…", to: file)', host)
        self.assertIn("runtime.savePage(", host)
        self.assertIn("guard presentation == .visible", host)
        window_commands = host.split("private func windowCanPerform(", 1)[1]
        sheet_guard = window_commands.index("guard store.sheet == nil, context.window.attachedSheet == nil")
        self.assertLess(sheet_guard, window_commands.index("case .savePage:"))
        private_commands = private_host.split("func supportsPrivateCommand(", 1)[1].split("\n  }", 1)[0]
        self.assertNotIn(".savePage", private_commands)
        self.assertIn("SavePageCommand.present(pageTitle: tab.title, in: owner.window)", private_host)
        self.assertIn("decltype(&shaar_tab_save_page) tab_save_page = nullptr", bridge)
        self.assertIn("SHAAR_LOAD(tab_save_page, tab_save_page)", bridge)
        required_symbols = bridge.split("abi_minor &&", 1)[1].split(";", 1)[0]
        self.assertNotIn("tab_save_page", required_symbols)
        save = bridge.split("- (BOOL)savePageTabID:", 1)[1].split("\n}\n", 1)[0]
        self.assertRegex(save, r"selectedTabHandleForID:tabID windowID:windowID\s+profileID:profileID")
        private_save = bridge.split("- (BOOL)savePagePrivateTabID:", 1)[1].split("\n}\n", 1)[0]
        self.assertRegex(
            private_save, r"selectedPrivateTabHandleForID:tabID windowID:windowID\s+contextID:contextID")
        checks = bridge.split("- (BOOL)savePageTabHandle:", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("!tab || !fileURL.isFileURL", checks)

    def test_strings_have_english_and_hebrew(self):
        strings = json.loads((ROOT / "Sources/BrowserCore/Resources/Shell.xcstrings").read_text())["strings"]
        for key in ("Save Page As…", "Format:", "Web Page, Single File", "Web Page, HTML Only",
                    "Could not save the page"):
            localizations = strings[key]["localizations"]
            self.assertEqual(localizations["en"]["stringUnit"]["value"], key)
            self.assertTrue(localizations["he"]["stringUnit"]["value"])


if __name__ == "__main__":
    unittest.main()
