# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Regression tests for Chromium 157 patchset hygiene and build reproducibility."""

from __future__ import annotations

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
        for filename in (
            "0140-blink-hidden-scroll-event-dispatch.patch",
            "0141-blink-hidden-resize-event-dispatch.patch",
            "0142-blink-hidden-visual-viewport-events.patch",
            "0143-blink-hidden-scroll-snap-event-dispatch.patch",
            "0144-blink-hidden-scroll-related-events.patch",
        ):
            with self.subTest(patch=filename):
                text = (PATCHES / filename).read_text()
                self.assertNotIn("WrapPersistent(this)", text)
                self.assertIn("WrapWeakPersistent(this)", text)
        for filename in (
            "0140-blink-hidden-scroll-event-dispatch.patch",
            "0141-blink-hidden-resize-event-dispatch.patch",
            "0142-blink-hidden-visual-viewport-events.patch",
            "0144-blink-hidden-scroll-related-events.patch",
        ):
            with self.subTest(pause_guard=filename):
                text = (PATCHES / filename).read_text()
                self.assertIn("GetExecutionContext()->IsContextPaused()", text)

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
        self.assertIn("chrome_pgo_phase = 0", builder.GN_ARGS)
        self.assertIs(spec["chromium"]["checkoutPgoProfiles"], False)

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

    def test_manifest_patches_validate_cleanly_with_engine_patches(self):
        engine_patches = load_module("engine_patches_verify", ENGINE_PATCHES)
        root, _revision, patches = engine_patches.manifest_inputs(MANIFEST)
        resolved = engine_patches.checked_patches(root, patches)
        self.assertEqual(len(resolved), len(patches))


if __name__ == "__main__":
    unittest.main()
