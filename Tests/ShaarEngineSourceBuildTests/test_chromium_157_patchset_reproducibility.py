# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Regression tests for Chromium 157 patchset hygiene and build reproducibility."""

from __future__ import annotations

import ast
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
MANIFEST = ROOT / "ThirdParty/ChromiumEngine/source-build.json"
PATCHES = ROOT / "ThirdParty/ChromiumEngine/patches"
BUILD_SCRIPT = ROOT / "scripts/build-chromium-157-source.py"
ENGINE_PATCHES = ROOT / "scripts/engine_patches.py"


def load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Chromium157PatchsetReproducibilityTests(unittest.TestCase):
    def test_hidden_document_patches_use_weak_persistent_and_pause_guards(self):
        text = (PATCHES / "0140-blink-hidden-event-dispatch.patch").read_text()
        self.assertNotIn("WrapPersistent(this)", text)
        self.assertEqual(text.count("WrapWeakPersistent(this)"), 5)
        added = [line for line in text.splitlines() if line.startswith("+")]
        self.assertEqual(sum("GetExecutionContext()->IsContextPaused()" in line for line in added), 10)

    def test_keychain_patch_drops_dead_network_service_cookie_monster_hunks(self):
        text = (PATCHES / "0012-shaar-keychain-prompt-continuation.patch").read_text()
        self.assertIn("components/os_crypt/async/browser/keychain_key_provider.mm", text)
        self.assertIn("net/extras/sqlite/sqlite_persistent_cookie_store.cc", text)
        self.assertNotIn("net/cookies/cookie_monster.h", text)
        self.assertNotIn("net/cookies/cookie_monster.cc", text)
        self.assertNotIn("ReleasePendingTasksForShaar", text)

    def test_system_quit_patch_queues_pending_terminate_before_engine_ready(self):
        text = (PATCHES / "0013-shaar-system-quit.patch").read_text()
        self.assertIn("g_shaar_pending_terminate", text)
        self.assertIn("flushPendingShaarTerminate", text)
        self.assertIn("EngineIsShuttingDown", text)
        self.assertIn("shaar_engine_request_quit", text)
        cancel_block = text.split("- (void)cancelTerminate:(id)sender {", 1)[1]
        self.assertIn("g_shaar_pending_terminate = false;", cancel_block)

    def test_gn_args_and_manifest_flags_are_consistent_and_unwindable(self):
        builder = load_module("build_chromium_157_source", BUILD_SCRIPT)
        spec = json.loads(MANIFEST.read_text())
        self.assertIn("exclude_unwind_tables = false", builder.GN_ARGS)
        self.assertNotIn("exclude_unwind_tables = true", builder.GN_ARGS)
        self.assertIn("symbol_level = 1", builder.GN_ARGS)
        self.assertIn("use_thin_lto = true", builder.GN_ARGS)
        for setting in ("chrome_pgo_phase = 2", "v8_symbol_level = 0",
                        "use_icf = true", "enable_stripping = true",
                        "skia_use_dawn = true", "dawn_enable_metal = true",
                        "is_official_build = true", 'target_cpu = "arm64"',
                        "disable_fieldtrial_testing_config = true"):
            self.assertIn(setting, builder.GN_ARGS.splitlines())
        self.assertNotRegex(builder.GN_ARGS, r"-Ofast|-ffast-math")
        self.assertIs(spec["chromium"]["checkoutPgoProfiles"], True)
        with tempfile.TemporaryDirectory() as tmp:
            builder.write_gclient(Path(tmp))
            line = (Path(tmp) / ".gclient").read_text().splitlines()[0]
            solution, = ast.literal_eval(line.removeprefix("solutions = "))
            self.assertIs(solution["custom_vars"]["checkout_pgo_profiles"], True)

    def test_build_script_removes_hardcoded_local_paths_and_wrapper_requirement(self):
        script_text = BUILD_SCRIPT.read_text()
        self.assertNotIn(str(Path.home()) + "/", script_text)
        self.assertNotIn("shaar-engine/chromium_git", script_text)
        self.assertNotIn("bin/shaar-heavy", script_text)

        builder = load_module("build_chromium_157_source_env", BUILD_SCRIPT)
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("SHAAR_BUILD_WRAPPER", None)
            self.assertEqual(builder.build_wrapper(), [])

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            wrapper = root / "custom-wrapper"
            wrapper.write_text("#!/bin/sh\n")
            with mock.patch.dict(os.environ, {"SHAAR_BUILD_WRAPPER": str(wrapper)}):
                self.assertEqual(builder.build_wrapper(), [str(wrapper.resolve())])

            source = root / "chromium_git/chromium/src"
            output = source / "out/Release_GN_arm64"
            autoninja = root / "depot_tools/autoninja"
            autoninja.parent.mkdir(parents=True)
            autoninja.write_text("#!/bin/sh\n")
            cmd = builder.ninja_command(source, root, output, ["chrome_framework"])
            self.assertEqual(cmd, [str(autoninja), "-C", str(output), "chrome_framework"])

    def test_source_patch_overlap_is_limited_to_shared_chromium_files(self):
        engine_patches = load_module("engine_patches_overlap", ENGINE_PATCHES)
        root, _, patches = engine_patches.manifest_inputs(MANIFEST)
        owners = {}
        for entry in patches:
            patch = root / entry["file"]
            records = engine_patches.git_bytes(root, "apply", "--numstat", "-z", str(patch))
            for record in records.rstrip(b"\0").split(b"\0"):
                name = os.fsdecode(record.split(b"\t", 2)[2])
                owners.setdefault(name, []).append(patch.name[:4])

        # These paths host independent features. Keep their replay order explicit.
        shared = {name: numbers for name, numbers in owners.items() if len(numbers) > 1}
        self.assertEqual(shared, {
            "chrome/browser/chrome_content_browser_client.cc": ["0086", "0205", "0212"],
            "chrome/browser/devtools/devtools_ui_bindings.cc": ["0010", "0064", "0236"],
            "chrome/browser/ui/autofill/chrome_autofill_client.cc": ["0066", "0212"],
            "chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate.cc":
                ["0047", "0192", "0205"],
            "chrome/browser/ui/navigator/browser_navigator.cc": ["0083", "0205"],
            "chrome/services/mac_notifications/mac_notification_provider_impl.mm": ["0229", "0233"],
            "content/app_shim_remote_cocoa/web_contents_view_cocoa.mm": ["0192", "0198"],
            "content/browser/renderer_host/render_frame_host_impl.cc": ["0205", "0212"],
            "content/browser/renderer_host/render_widget_host_view_mac.mm": ["0008", "0235"],
            "content/browser/web_contents/web_contents_impl.cc": ["0085", "0205", "0212"],
            "content/browser/web_contents/web_contents_view_mac.mm": ["0198", "0230"],
            "content/public/browser/shaar_page_place.h": ["0198", "0230"],
            "content/public/browser/BUILD.gn": ["0016", "0198"],
        })

    def test_manifest_patches_validate_cleanly_with_engine_patches(self):
        engine_patches = load_module("engine_patches_verify", ENGINE_PATCHES)
        root, _revision, patches = engine_patches.manifest_inputs(MANIFEST)
        extra = engine_patches.extra_series(MANIFEST.with_name("mas-build.json"), patches)
        resolved = engine_patches.checked_patches(root, [*patches, *extra])
        numbers = [path.name[:4] for _, path in resolved]
        self.assertEqual(len(set(numbers)), len(numbers))
        self.assertEqual({path for _, path in resolved}, set(PATCHES.glob("*.patch")))


if __name__ == "__main__":
    unittest.main()
