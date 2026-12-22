# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Verify patch 0192, engine layer, and bridge/Swift wiring for unhandled external OS file drops (#3993)."""

import hashlib
import json
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
LAYER = ENGINE / "layer"
MANIFEST = ENGINE / "source-build.json"
PATCH_REL = "ThirdParty/ChromiumEngine/patches/0192-shaar-unhandled-external-file-drop.patch"
PATCH = ROOT / PATCH_REL


def layer_digest(files: dict[str, str]) -> str:
    digest = hashlib.sha256()
    for name, file_digest in sorted(files.items()):
        digest.update(name.encode("utf-8") + b"\0" + file_digest.encode("ascii") + b"\n")
    return digest.hexdigest()


def reconstruct_patched_layer(directory: Path) -> None:
    shutil.copytree(LAYER / "chrome/browser/shaar", directory / "chrome/browser/shaar")
    manifest = json.loads(MANIFEST.read_text())
    for entry in manifest["patches"]:
        patch = ROOT / entry["file"]
        text = patch.read_text()
        if any(
            line.startswith(("--- a/chrome/browser/shaar/", "+++ b/chrome/browser/shaar/"))
            for line in text.splitlines()
        ):
            subprocess.run(
                [
                    "git",
                    "apply",
                    "--whitespace=nowarn",
                    "--include=chrome/browser/shaar/*",
                    str(patch),
                ],
                cwd=directory,
                check=True,
                capture_output=True,
                text=True,
            )
        if entry["file"] == PATCH_REL:
            break


class UnhandledFileDropPatchTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls._temp.cleanup)
        cls.layer_root = Path(cls._temp.name)
        reconstruct_patched_layer(cls.layer_root)
        cls.patch_text = PATCH.read_text()

    def test_patch_0192_is_pinned_after_0191_with_exact_sha256_and_layer_hashes(self):
        manifest = json.loads(MANIFEST.read_text())
        files = [entry["file"] for entry in manifest["patches"]]
        matches = [entry for entry in manifest["patches"] if entry["file"] == PATCH_REL]
        self.assertEqual(len(matches), 1)
        idx_191 = files.index(
            "ThirdParty/ChromiumEngine/patches/0191-shaar-mic-channels-without-audio-unit.patch"
        )
        idx_192 = files.index(PATCH_REL)
        self.assertEqual(idx_192, idx_191 + 1)
        self.assertEqual(matches[0]["sha256"], hashlib.sha256(PATCH.read_bytes()).hexdigest())

        layer_files = manifest["layer"]["files"]
        for relative in (
            "chrome/browser/shaar/BUILD.gn",
            "chrome/browser/shaar/navigation/shaar_local_file_url.h",
            "chrome/browser/shaar/navigation/shaar_navigation.h",
            "chrome/browser/shaar/navigation/shaar_navigation.cc",
            "chrome/browser/shaar/navigation/shaar_navigation_unittest.cc",
            "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h",
            "chrome/browser/shaar/windows_tabs/shaar_windows_tabs_lifecycle.cc",
            "chrome/browser/shaar/windows_tabs/shaar_windows_tabs_handlers_unittest.cc",
        ):
            self.assertIn(relative, layer_files)
            self.assertEqual(
                layer_files[relative],
                hashlib.sha256((LAYER / relative).read_bytes()).hexdigest(),
                relative,
            )
        self.assertEqual(manifest["layer"]["sha256"], layer_digest(layer_files))

    def test_abi_minor_is_bumped_to_29_and_layer_hunk_is_reversible(self):
        header = (self.layer_root / "chrome/browser/shaar/public/shaar_engine.h").read_text()
        self.assertIn("#define SHAAR_ENGINE_ABI_MAJOR 1u", header)
        self.assertIn("#define SHAAR_ENGINE_ABI_MINOR 29u", header)
        self.assertIn(
            "-#define SHAAR_ENGINE_ABI_MINOR 28u\n+#define SHAAR_ENGINE_ABI_MINOR 29u",
            self.patch_text,
        )
        result = subprocess.run(
            [
                "git",
                "apply",
                "--reverse",
                "--check",
                "--include=chrome/browser/shaar/*",
                str(PATCH),
            ],
            cwd=self.layer_root,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_patch_hunks_enforce_external_drag_deps_boundary_and_no_widened_grants(self):
        # Clean content/ -> chrome/ layering via WebContentsDelegate (no #include "chrome/..." in content/).
        sections = self.patch_text.split("diff --git ")
        for section in sections[1:]:
            target = section.splitlines()[0]
            if target.startswith("a/content/"):
                self.assertNotIn('#include "chrome/', section, target)

        # No new ChildProcessSecurityPolicy::Grant* added anywhere in 0192.
        added_lines = [
            line
            for line in self.patch_text.splitlines()
            if line.startswith("+") and not line.startswith("+++")
        ]
        for line in added_lines:
            self.assertNotIn("ChildProcessSecurityPolicy", line)
            self.assertNotIn("GrantRead", line)
            self.assertNotIn("GrantRequestOf", line)

        # External drag provenance and Blink return plumbing.
        self.assertIn("+  bool is_external_drag = false;", self.patch_text)
        self.assertIn("+  info->is_external_drag = ([nsInfo draggingSource] == nil);", self.patch_text)
        self.assertIn(
            "+                 uint32 key_modifiers) => (bool unhandled_file_drop);",
            self.patch_text,
        )
        self.assertIn("+  bool PerformDrop(DragData&,", self.patch_text)
        self.assertIn(
            "+    if (!drag_data.ContainsURL(DragData::kDoNotConvertFilenames) &&",
            self.patch_text,
        )
        self.assertIn("+        drag_data.ContainsFiles()) {", self.patch_text)
        self.assertIn("+  void DragTargetDropWithUnhandledFileDropCallback(", self.patch_text)
        self.assertIn("+                      DragTargetDropCallback callback) override {}", self.patch_text)

        # WebDragDest external-drop guards, 64-file cap, and delegate lifecycle cancellation.
        self.assertIn("info->is_external_drag", self.patch_text)
        self.assertIn("!_dropDataUnfiltered->did_originate_from_renderer", self.patch_text)
        self.assertIn("!_dropDataUnfiltered->is_from_privileged", self.patch_text)
        self.assertIn("!_dropDataUnfiltered->drag_id.has_value()", self.patch_text)
        self.assertIn("![self didInitiateDrag]", self.patch_text)
        self.assertIn("_dropDataUnfiltered->url_infos.empty()", self.patch_text)
        self.assertIn("!_dropDataUnfiltered->filenames.empty()", self.patch_text)
        self.assertIn("kMaxExternalDroppedFiles = 64", self.patch_text)
        self.assertIn("RegisterPendingExternalFileDrop(", self.patch_text)
        self.assertIn("CompletePendingExternalFileDrop(", self.patch_text)
        self.assertIn("CancelPendingExternalFileDrop(", self.patch_text)

        # Hygiene: zero literal /Users/ paths in 0192.
        self.assertNotIn("/Users/", self.patch_text)

    def test_open_url_from_tab_routes_local_file_links_after_devtools_branch(self):
        bwcd_start = self.patch_text.index(
            "diff --git a/chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate.cc"
        )
        next_diff = self.patch_text.find("\ndiff --git ", bwcd_start + 1)
        bwcd = self.patch_text[bwcd_start:] if next_diff == -1 else self.patch_text[bwcd_start:next_diff]
        open_url_idx = bwcd.index("BrowserWebContentsDelegate::OpenURLFromTab(")
        devtools_return_idx = bwcd.index("std::move(navigation_handle_callback));", open_url_idx)
        guard_idx = bwcd.index("HandleFileOpenURLFromTab(", devtools_return_idx)
        split_idx = bwcd.index("If the source is already split", guard_idx)
        self.assertLess(open_url_idx, devtools_return_idx)
        self.assertLess(devtools_return_idx, guard_idx)
        self.assertLess(guard_idx, split_idx)
        for marker in (
            'HasSwitch("shaar-embedder")',
            "params.url.SchemeIsFile()",
            "shaar::windows_tabs::HandleFileOpenURLFromTab(",
            "return nullptr;",
        ):
            self.assertIn(marker, bwcd[devtools_return_idx:split_idx])

    def test_engine_layer_avoids_ui_thread_fs_io_scopes_navigation_and_routes_local_file_links(self):
        shared_h = (LAYER / "chrome/browser/shaar/navigation/shaar_local_file_url.h").read_text()
        nav_cc = (LAYER / "chrome/browser/shaar/navigation/shaar_navigation.cc").read_text()
        lifecycle_cc = (
            LAYER / "chrome/browser/shaar/windows_tabs/shaar_windows_tabs_lifecycle.cc"
        ).read_text()
        wt_test = (
            LAYER / "chrome/browser/shaar/windows_tabs/shaar_windows_tabs_handlers_unittest.cc"
        ).read_text()

        self.assertIn("bool IsAllowedLocalFileURL(std::string_view raw_input, const GURL& parsed);", shared_h)
        self.assertIn('#include "chrome/browser/shaar/navigation/shaar_local_file_url.h"', nav_cc)
        self.assertIn('#include "chrome/browser/shaar/navigation/shaar_local_file_url.h"', lifecycle_cc)
        self.assertEqual(lifecycle_cc.count("bool IsAllowedLocalFileURL("), 0)
        self.assertIn("shaar::navigation::IsAllowedLocalFileURL(url.spec(), url)", lifecycle_cc)

        # No blocking filesystem calls on browser UI thread.
        self.assertNotIn("stat(", lifecycle_cc)
        self.assertNotIn("lstat(", lifecycle_cc)
        self.assertNotIn("access(", lifecycle_cc)
        self.assertNotIn("<sys/stat.h>", lifecycle_cc)

        # Subframe-safe navigation invalidation (local-root gated) and local-file link routing.
        for marker in (
            "PendingExternalFileDropGate",
            "OnNavigationStarted(",
            "navigating_frame_is_local_root",
            "previous->GetParent()",
            "handle->IsInPrimaryMainFrame()",
            "GetPreviousRenderFrameHostId()",
            "PrimaryPageChanged(",
            "ClassifyLocalFileLinkOpen(",
            "strip_query_and_ref.ClearQuery();",
            "strip_query_and_ref.ClearRef();",
            "HandleFileOpenURLFromTab(",
            "kRouteToAppForeground",
            "kRouteToAppBackground",
            "tab->window->kind != SHAAR_WINDOW_REGULAR",
            "context->IsOffTheRecord()",
            'payload.Set("kind", "unhandled_file_drop");',
            'payload.Set("schemaVersion", 1);',
            'payload.Set("foreground", foreground);',
        ):
            self.assertIn(marker, lifecycle_cc)

        for test_name in (
            "UnhandledFileDropFiltersLexicallyWithoutUIBlockingAndCapsAt64",
            "UnhandledFileDropPayloadBuildsSchemaV1ForegroundAndBackground",
            "PendingExternalFileDropGateEnforcesSingleUseWidgetBindingAndNavigationScope",
            "LocalFileLinkClassificationRoutesRegularFileToFileAndBlocksWebAndPrivate",
        ):
            self.assertIn(test_name, wt_test)

    def test_bridge_and_swift_offload_fs_checks_gate_abi_29_and_keep_native_tab_opened_closed(self):
        bridge_h = (ROOT / "Sources/ChromiumBridge/include/ChromiumBridge.h").read_text()
        backend_mm = (ROOT / "Sources/ChromiumBridge/ChromiumShaarBackend.mm").read_text()
        browser_store = (ROOT / "Sources/ArcusisBrowser/BrowserStore.swift").read_text()
        policy_swift = (ROOT / "Sources/ArcusisBrowser/IncomingFileOpenPolicy.swift").read_text()
        engine_swift = (ROOT / "Sources/ArcusisBrowser/BrowserEngine.swift").read_text()

        self.assertIn("ARCUnhandledFileDropURLsFromPayload", bridge_h)
        self.assertIn("ARCUnhandledFileDropForegroundFromPayload", bridge_h)
        self.assertIn("onUnhandledFileDrop", bridge_h)
        self.assertIn("kShaarUnhandledFileDropABIMinor = 29;", backend_mm)
        self.assertIn('isEqualToString:@"unhandled_file_drop"', backend_mm)
        self.assertIn("if (event->session_id.size) return;", backend_mm)

        # Swift regular-file check runs off main actor and re-checks window/store after hopping back.
        self.assertIn("Task.detached(priority: .userInitiated)", policy_swift)
        self.assertIn("resolveReadableFileURLs(from:", engine_swift)
        self.assertIn("unhandledFileDropTasks", engine_swift)
        self.assertIn("guard !Task.isCancelled, let self, !self.isClosed,", engine_swift)

        # nativeTabOpened stays closed to file: URLs.
        native_opened = browser_store.split("func nativeTabOpened(", 1)[1].split(
            "func openDevToolsRequestedTab(", 1
        )[0]
        # UnhandledFileDropTests.nativeTabOpenedRemainsClosedToFileURLs checks the behaviour.
        self.assertIn("NavigationInput.isWebURL(tab.url)", native_opened)
        self.assertNotIn("isLocalFileURL", native_opened)


if __name__ == "__main__":
    unittest.main()
