# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Keep global extension storage a small upstream hook plus layer-owned logic."""

from pathlib import Path
import hashlib
import json
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = ENGINE / "patches/0167-shaar-global-extension-storage.patch"
MANIFEST = ENGINE / "source-build.json"
LAYER = ENGINE / "layer/chrome/browser/shaar"
UPSTREAM_FILES = {
    "extensions/browser/api/storage/session_storage_manager.cc",
    "extensions/browser/api/storage/storage_api.cc",
    "extensions/browser/api/storage/storage_frontend.cc",
    "extensions/browser/api/storage/storage_frontend.h",
}
LAYER_SOURCES = (
    "shaar_extension_reply.h",
    "shaar_global_extension_operation.cc",
    "shaar_global_extension_operation.h",
    "shaar_global_extension_storage.cc",
    "shaar_global_extension_storage.h",
    "shaar_global_extension_storage_unittest.cc",
    "shaar_global_extension_transfer.cc",
    "shaar_global_extension_transfer.h",
    "shaar_shared_value_store_cache.cc",
    "shaar_shared_value_store_cache.h",
)


def text(relative: str) -> str:
    return (LAYER / relative).read_text()


class GlobalExtensionStoragePatchTests(unittest.TestCase):
    def test_patch_touches_only_the_storage_frontend_hook(self):
        touched = set(re.findall(r"^\+\+\+ b/(\S+)$", PATCH.read_text(), re.MULTILINE))
        self.assertEqual(touched, UPSTREAM_FILES)

    def test_patch_inverts_the_dependency_so_extensions_browser_never_includes_shaar(self):
        source = PATCH.read_text()
        self.assertIn("class SharedStorageDelegate", source)
        self.assertIn("SetSharedStorageDelegate", source)
        self.assertNotIn("chrome/browser/shaar", source)

    def test_off_the_record_callers_never_reach_the_shared_store(self):
        api = PATCH.read_text()
        self.assertIn("!browser_context()->IsOffTheRecord()", api)
        self.assertIn("bool allow_shared = false", api)
        self.assertNotIn("bool allow_shared = true", api)

    def test_restoring_a_profile_names_its_own_storage_explicitly(self):
        transfer = text("extensions/shaar_global_extension_transfer.cc")
        self.assertEqual(transfer.count("/*allow_shared=*/false"), 2)

    def test_demotion_restores_every_holder_before_the_set_changes(self):
        operation = text("extensions/shaar_global_extension_operation.cc")
        transfer = text("extensions/shaar_global_extension_transfer.cc")
        self.assertIn("DemoteExtension(", operation)
        self.assertIn("ProfilesWithCopy", operation)
        self.assertNotIn("DeleteSharedData", operation)
        commit = transfer[transfer.index("void CommitDemotion"):]
        self.assertLess(commit.index("SetGlobalIds"), commit.index("DeleteSharedData"))
        self.assertIn("AllKnownProfilesLoaded", commit)

    def test_session_storage_is_not_cleared_by_one_profile_unloading(self):
        patch = PATCH.read_text()
        self.assertIn("session_storage_manager.cc", patch)

    def test_operation_is_registered_and_the_abi_minor_is_bumped(self):
        header = text("public/shaar_engine.h")
        self.assertIn("SHAAR_OP_EXTENSION_GLOBAL_SET = 808", header)
        self.assertIn("#define SHAAR_ENGINE_ABI_MINOR 20u", header)
        adapter = text("extensions/shaar_extensions_lifecycle_adapter.cc")
        self.assertIn("SHAAR_OP_EXTENSION_GLOBAL_SET", adapter)
        self.assertIn("InstallGlobalExtensionStorage", adapter)

    def test_layer_sources_and_unit_tests_are_built(self):
        build = text("BUILD.gn")
        for name in LAYER_SOURCES:
            self.assertIn(f"extensions/{name}", build, name)
            self.assertTrue((LAYER / "extensions" / name).is_file(), name)
        self.assertIn("//components/value_store", build)

    def test_shared_stores_live_under_one_directory_keyed_by_extension_id(self):
        header = text("extensions/shaar_global_extension_storage.h")
        self.assertIn("Shaar Global Extensions", header)
        cache = text("extensions/shaar_shared_value_store_cache.cc")
        self.assertIn("LeveldbValueStore", cache)
        self.assertIn("SettingsStorageQuotaEnforcer", cache)

    def test_private_scopes_are_refused_and_requests_are_closed(self):
        operation = text("extensions/shaar_global_extension_operation.cc")
        self.assertIn("SHAAR_PRIVATE_DISALLOWED", operation)
        for action in ('"sync"', '"promote"', '"demote"'):
            self.assertIn(action, operation)

    def test_uninstall_in_one_profile_keeps_shared_data_while_another_has_it(self):
        storage = text("extensions/shaar_global_extension_storage.cc")
        self.assertIn("ShouldDeleteSharedData", storage)
        tests = text("extensions/shaar_global_extension_storage_unittest.cc")
        self.assertIn("ShouldDeleteSharedData", tests)

    def test_patch_is_listed_with_its_digest_in_the_manifest(self):
        manifest = json.loads(MANIFEST.read_text())
        listed = {entry["file"]: entry["sha256"] for entry in manifest["patches"]}
        name = str(PATCH.relative_to(ROOT))
        self.assertEqual(listed[name], hashlib.sha256(PATCH.read_bytes()).hexdigest())
        # Only the Mac App Store engine patches follow it in the series.
        later = list(listed)[list(listed).index(name) + 1:]
        self.assertTrue(all("-shaar-mas-" in later_name for later_name in later))
        files = manifest["layer"]["files"]
        for source in LAYER_SOURCES:
            relative = f"chrome/browser/shaar/extensions/{source}"
            self.assertIn(relative, files)
            digest = hashlib.sha256((LAYER / "extensions" / source).read_bytes()).hexdigest()
            self.assertEqual(files[relative], digest)


if __name__ == "__main__":
    unittest.main()
