# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Shaar owns the visible window while Chromium owns tab exclusive access."""

import hashlib
import json
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = ENGINE / "patches/0166-shaar-embedded-tab-fullscreen.patch"
LAYER = ENGINE / "layer/chrome/browser/shaar"


class EmbeddedTabFullscreenPatchTests(unittest.TestCase):
    def test_host_exit_requires_exact_tab_scope_and_content_fullscreen(self):
        abi = (LAYER / "public/shaar_engine.h").read_text()
        self.assertIn("#define SHAAR_ENGINE_ABI_MINOR 19u", abi)
        self.assertIn("SHAAR_OP_TAB_EXIT_FULLSCREEN = 305,", abi)
        windows = (LAYER / "windows_tabs/shaar_windows_tabs_lifecycle.cc").read_text()
        ownership = windows.split("shaar_error_code ValidateSelectedTabScope(", 1)[1].split(
            "\n}", 1
        )[0]
        for check in (
            "!LiveWindow(window)", "!LiveTab(tab)", "window->engine != engine",
            "tab->engine != engine", "tab->window != window", "tab->web_contents() != contents",
            "tab->profile != scope.profile", "tab->private_session != scope.private_session",
            "ResolveScope(engine, window, scope, &status)", "state->closing",
            "!registry.IsSelectedWebContents(engine, window, tab, contents)",
            "contents->GetBrowserContext() != profile",
        ):
            self.assertIn(check, ownership)
        navigation = (LAYER / "navigation/shaar_navigation.cc").read_text()
        dispatch = navigation.split("if (call->operation == SHAAR_OP_TAB_EXIT_FULLSCREEN)", 1)[1]
        guard, action = dispatch.split("WebContentsBackend backend(tab->second);", 1)
        self.assertIn("ValidateSelectedTabScope(", guard)
        self.assertIn("if (status != SHAAR_OK)", guard)
        exit_method = action.split("WebContentsBackend::ExitFullscreen()", 1)[1].split("\n}", 1)[0]
        self.assertIn("if (contents_->IsFullscreen())\n    contents_->ExitFullscreen(false);", exit_method)
        self.assertNotIn("Stop(", exit_method)
        self.assertNotIn("JavaScript", exit_method)

    def test_hidden_probe_focus_is_limited_to_its_loopback_click_lease(self):
        source = (LAYER / "devtools/shaar_devtools.cc").read_text()
        click = source.split("class ProbeTrustedInput final", 1)[1].split(
            "shaar_error_code Fail(", 1)[0]
        entry, reset = click.split("void ReleaseLease()", 1)
        self.assertIn('std::getenv("SHAAR_FULLSCREEN_FRAMEWORK_SHA256")', entry)
        self.assertIn('host() == "127.0.0.1"', entry)
        self.assertIn('path() == "/account/fullscreen"', entry)
        self.assertIn('HasHiddenNativeWindow(contents_.get())', entry)
        self.assertIn("view->SetHasFocusForTesting(true)", entry)
        self.assertIn("view->GetWeakPtr(), std::optional<bool>()", entry)
        self.assertIn("reset_focus_.RunAndReset()", reset)
        self.assertNotIn("SetHasFocusForTesting", PATCH.read_text())

    def test_tab_entry_keeps_exclusive_access_and_syncs_without_a_window_resize(self):
        patch = PATCH.read_text()
        lifecycle = (LAYER / "lifecycle/shaar_lifecycle.cc").read_text()
        self.assertIn('"--shaar-embedder"', lifecycle)
        self.assertNotIn('#include "chrome/browser/shaar/', patch)
        self.assertIn('#include "content/public/browser/render_widget_host.h"', patch)
        entry = patch.split("SetTabWithExclusiveAccess(web_contents);", 1)[1].split(
            "if (was_window_fullscreen_for_tab_or_pending)", 1
        )[0]
        self.assertIn("requesting_origin_ = requesting_frame->GetLastCommittedOrigin();", entry)
        self.assertIn("#if BUILDFLAG(IS_MAC)", entry)
        branch = entry.split('HasSwitch("shaar-embedder")', 1)[1].split("#endif", 1)[0]
        self.assertIn("state_prior_to_tab_fullscreen_ = STATE_SHAAR_EMBEDDED;", branch)
        self.assertLess(
            branch.index("tab_fullscreen_ = true;"),
            branch.index("SynchronizeVisualProperties();"),
        )
        self.assertIn("PostFullscreenChangeNotification();", branch)
        self.assertIn("return;", branch)
        self.assertNotIn("EnterFullscreenModeInternal(", branch)
        self.assertNotIn("SetIsFullscreenWithinTab", patch)

    def test_tab_exit_precedes_hidden_window_check_and_releases_exclusive_access(self):
        patch = PATCH.read_text()
        branch = patch.split("if (state_prior_to_tab_fullscreen_ == STATE_SHAAR_EMBEDDED)", 1)[1]
        branch, _ = branch.split("if (!exclusive_access_context->IsFullscreen())", 1)
        self.assertLess(
            branch.index("NotifyTabExclusiveAccessLost();"), branch.index("if (weak_ptr)")
        )
        self.assertIn("PostFullscreenChangeNotification();", branch)
        self.assertIn("popunder_preventer_.reset();", branch)
        self.assertIn("return;", branch)
        self.assertNotIn("ExitFullscreenModeInternal(", branch)

    def test_manifest_registers_exact_patch_once(self):
        entries = json.loads((ENGINE / "source-build.json").read_text())["patches"]
        path = str(PATCH.relative_to(ROOT))
        self.assertEqual(
            [entry["sha256"] for entry in entries if entry["file"] == path],
            [hashlib.sha256(PATCH.read_bytes()).hexdigest()],
        )


if __name__ == "__main__":
    unittest.main()
