# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Verify patch 0190 and ChromiumBridge wiring for regular-tab agent automation (#3999)."""

import hashlib
import json
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH_REL = "ThirdParty/ChromiumEngine/patches/0190-shaar-devtools-agent-automation.patch"
PATCH = ROOT / PATCH_REL
HEADER = "chrome/browser/shaar/public/shaar_engine.h"
DEVTOOLS_CC = "chrome/browser/shaar/devtools/shaar_devtools.cc"
DEVTOOLS_TEST = "chrome/browser/shaar/devtools/shaar_devtools_unittest.cc"

EXPECTED_PREEXISTING_AUTOMATION_COMMANDS = {
    "SHAAR_DEVTOOLS_DOM_ENABLE": (5, "DOM.enable", "true", "false"),
    "SHAAR_DEVTOOLS_DOM_GET_DOCUMENT": (6, "DOM.getDocument", "true", "false"),
    "SHAAR_DEVTOOLS_DOM_GET_BOX_MODEL": (8, "DOM.getBoxModel", "true", "false"),
    "SHAAR_DEVTOOLS_PAGE_CAPTURE_SCREENSHOT": (18, "Page.captureScreenshot", "true", "true"),
    "SHAAR_DEVTOOLS_DOM_DESCRIBE_NODE": (24, "DOM.describeNode", "true", "false"),
}

EXPECTED_COMMANDS = {
    "SHAAR_DEVTOOLS_INPUT_DISPATCH_MOUSE_EVENT": (82, "Input.dispatchMouseEvent"),
    "SHAAR_DEVTOOLS_INPUT_DISPATCH_KEY_EVENT": (83, "Input.dispatchKeyEvent"),
    "SHAAR_DEVTOOLS_INPUT_INSERT_TEXT": (84, "Input.insertText"),
    "SHAAR_DEVTOOLS_DOM_SET_FILE_INPUT_FILES": (85, "DOM.setFileInputFiles"),
    "SHAAR_DEVTOOLS_ACCESSIBILITY_ENABLE": (86, "Accessibility.enable"),
    "SHAAR_DEVTOOLS_ACCESSIBILITY_GET_FULL_AX_TREE": (87, "Accessibility.getFullAXTree"),
    "SHAAR_DEVTOOLS_DOM_FOCUS": (88, "DOM.focus"),
    "SHAAR_DEVTOOLS_DOM_SCROLL_INTO_VIEW_IF_NEEDED": (89, "DOM.scrollIntoViewIfNeeded"),
}


def reconstruct_patched_layer(directory: Path, last_patch: str | None = PATCH_REL) -> None:
    """Copy the layer and apply the listed patches, up to `last_patch` or all of them."""
    shutil.copytree(ENGINE / "layer/chrome/browser/shaar", directory / "chrome/browser/shaar")
    manifest = json.loads((ENGINE / "source-build.json").read_text())
    for entry in manifest["patches"]:
        patch = ROOT / entry["file"]
        text = patch.read_text()
        if any(line.startswith(("--- a/chrome/browser/shaar/", "+++ b/chrome/browser/shaar/"))
               for line in text.splitlines()):
            subprocess.run(
                ["git", "apply", "--whitespace=nowarn",
                 "--include=chrome/browser/shaar/*", str(patch)],
                cwd=directory, check=True, capture_output=True, text=True)
        if entry["file"] == last_patch:
            break


class AgentAutomationPatchTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls._temp.cleanup)
        cls.layer_root = Path(cls._temp.name)
        reconstruct_patched_layer(cls.layer_root)
        cls.header = (cls.layer_root / HEADER).read_text()
        cls.devtools_cc = (cls.layer_root / DEVTOOLS_CC).read_text()
        cls.devtools_test = (cls.layer_root / DEVTOOLS_TEST).read_text()

    def test_patch_is_listed_with_exact_sha256_and_applies_reversibly(self):
        manifest = json.loads((ENGINE / "source-build.json").read_text())
        files = [entry["file"] for entry in manifest["patches"]]
        matches = [entry for entry in manifest["patches"] if entry["file"] == PATCH_REL]
        self.assertEqual(len(matches), 1)
        idx_189 = files.index("ThirdParty/ChromiumEngine/patches/0189-shaar-request-print-preview-native-panel.patch")
        idx_190 = files.index(PATCH_REL)
        idx_191 = files.index("ThirdParty/ChromiumEngine/patches/0191-shaar-mic-channels-without-audio-unit.patch")
        self.assertEqual(idx_190, idx_189 + 1)
        self.assertEqual(idx_191, idx_190 + 1)
        expected_sha = hashlib.sha256(PATCH.read_bytes()).hexdigest()
        self.assertEqual(matches[0]["sha256"], expected_sha)

        result = subprocess.run(
            ["git", "apply", "--reverse", "--check", str(PATCH)],
            cwd=self.layer_root, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_header_bumps_abi_minor_28_and_defines_capability_4_and_commands_82_to_89(self):
        self.assertIn("#define SHAAR_ENGINE_ABI_MAJOR 1u", self.header)
        self.assertIn("#define SHAAR_ENGINE_ABI_MINOR 28u", self.header)
        cap_match = re.search(
            r"typedef enum \{(.*?)\} shaar_devtools_capability;", self.header, re.S)
        self.assertIsNotNone(cap_match)
        self.assertIn("SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION = 4", cap_match.group(1))

        cmd_match = re.search(
            r"typedef enum \{(.*?)\} shaar_devtools_command;", self.header, re.S)
        self.assertIsNotNone(cmd_match)
        cmd_body = cmd_match.group(1)
        for enum_name, (numeric_id, _) in EXPECTED_COMMANDS.items():
            with self.subTest(command=enum_name):
                self.assertRegex(cmd_body, rf"\b{enum_name}\s*=\s*{numeric_id}\b")

    def test_patch_does_not_alter_core_abi_structs(self):
        patch_text = PATCH.read_text()
        self.assertIn("-#define SHAAR_ENGINE_ABI_MINOR 27u\n+#define SHAAR_ENGINE_ABI_MINOR 28u",
                      patch_text)
        header_start = patch_text.index("diff --git a/chrome/browser/shaar/public/shaar_engine.h")
        next_diff = patch_text.find("\ndiff --git ", header_start + 1)
        header_section = patch_text[header_start:] if next_diff == -1 else patch_text[header_start:next_diff]
        for struct_name in ("shaar_result", "shaar_error", "shaar_event", "shaar_scope"):
            self.assertNotIn(struct_name, header_section)

    def test_devtools_enforces_private_session_denial_and_http_https_only(self):
        self.assertIn("constexpr int kAutomation = 4;", self.devtools_cc)
        self.assertIn("SHAAR_PRIVATE_DISALLOWED", self.devtools_cc)
        self.assertIn("browser_context->IsOffTheRecord()", self.devtools_cc)
        self.assertIn("frame->IsErrorDocument()", self.devtools_cc)
        self.assertIn("url.SchemeIsHTTPOrHTTPS()", self.devtools_cc)
        self.assertIn("SHAAR_DEVTOOLS_DOM_SCROLL_INTO_VIEW_IF_NEEDED", self.devtools_cc)

        # Runtime.evaluate, Network.getCookies, HeapProfiler, and command 25
        # (Accessibility.getPartialAXTree) stay disallowed on automation.
        for disallowed in (
            r'\{SHAAR_DEVTOOLS_RUNTIME_EVALUATE,\s*"Runtime\.evaluate",\s*true,\s*true\}',
            r'\{SHAAR_DEVTOOLS_ACCESSIBILITY_GET_PARTIAL_AX_TREE,\s*"Accessibility\.getPartialAXTree",\s*true,\s*false\}',
            r'\{SHAAR_DEVTOOLS_NETWORK_GET_COOKIES,\s*"Network\.getCookies",\s*false,\s*true\}',
            r'\{SHAAR_DEVTOOLS_HEAP_PROFILER_TAKE_HEAP_SNAPSHOT,\s*"HeapProfiler\.takeHeapSnapshot",\s*false,\s*true\}',
        ):
            self.assertRegex(self.devtools_cc, disallowed)

        for enum_name, (_, method, inspector, developer) in EXPECTED_PREEXISTING_AUTOMATION_COMMANDS.items():
            with self.subTest(method=method):
                self.assertRegex(
                    self.devtools_cc,
                    rf'\{{{enum_name},\s*"{re.escape(method)}",\s*{inspector},\s*{developer},\s*true\}}',
                )

        for enum_name, (_, method) in EXPECTED_COMMANDS.items():
            with self.subTest(method=method):
                self.assertRegex(
                    self.devtools_cc,
                    rf'\{{{enum_name},\s*"{re.escape(method)}",\s*false,\s*false,\s*true\}}',
                )

        # Exactly the 13 needed commands (5, 6, 8, 18, 24, 82..89) are opened to capability 4.
        commands_match = re.search(
            r"constexpr CommandEntry kCommands\[\] = \{(.*?)\};", self.devtools_cc, re.S)
        self.assertIsNotNone(commands_match)
        automation_enabled = {
            enum_name
            for enum_name, _, _, _, auto in re.findall(
                r'\{(SHAAR_DEVTOOLS_[A-Z0-9_]+),\s*"([^"]+)",\s*(true|false),\s*(true|false)(?:,\s*(true|false))?\}',
                commands_match.group(1),
            )
            if auto == "true"
        }
        expected_all_13 = set(EXPECTED_PREEXISTING_AUTOMATION_COMMANDS) | set(EXPECTED_COMMANDS)
        self.assertEqual(len(expected_all_13), 13)
        self.assertEqual(automation_enabled, expected_all_13)
        self.assertNotIn("SHAAR_DEVTOOLS_ACCESSIBILITY_GET_PARTIAL_AX_TREE", automation_enabled)

    def test_file_input_validation_guards_count_absolute_path_traversal_and_control_chars(self):
        self.assertIn("kMaxAutomationFileInputCount = 32", self.devtools_cc)
        self.assertIn("path.front() != '/'", self.devtools_cc)
        self.assertIn("size_t pos = 1;", self.devtools_cc)
        self.assertIn("path_view.substr(pos, next - pos)", self.devtools_cc)
        self.assertNotIn("path.data() + pos", self.devtools_cc)
        self.assertIn('segment.empty() || segment == "." || segment == ".."', self.devtools_cc)
        self.assertIn("ch < 0x20 || ch == 0x7F", self.devtools_cc)
        self.assertIn("AutomationFileInputPathAllowed(", self.devtools_cc)
        self.assertIn("lstat(path.c_str(), &st)", self.devtools_cc)
        self.assertIn("S_ISREG(st.st_mode)", self.devtools_cc)
        self.assertIn("realpath(path.c_str(), nullptr)", self.devtools_cc)
        self.assertIn('base::FilePath("/dev")', self.devtools_cc)
        self.assertIn("chrome::DIR_USER_DATA", self.devtools_cc)
        self.assertIn("contents->GetBrowserContext()->GetPath()", self.devtools_cc)

    def test_red_team_security_tightenings_are_enforced(self):
        # C1: Async ephemeral close, retiring_ guard, explicit detach before delete this.
        self.assertIn("class AutomationProtocolClient final", self.devtools_cc)
        self.assertIn("AutomationProtocolClients()", self.devtools_cc)
        self.assertIn("bool retiring_ = false;", self.devtools_cc)
        self.assertIn("if (closing_ || retiring_)", self.devtools_cc)
        self.assertIn("if (active_ && !pending_.empty())", self.devtools_cc)
        self.assertIn("retiring_ = true;", self.devtools_cc)
        self.assertIn("base::BindOnce(&AutomationProtocolClient::Close, weak)", self.devtools_cc)
        close_section = self.devtools_cc.split("void CloseWithError(", 1)[1].split("static std::string SuccessPayload(", 1)[0]
        self.assertIn("closing_ = true;", close_section)
        self.assertIn("active_ = false;", close_section)
        self.assertIn("host_->DetachClient(this);", close_section)
        self.assertLess(close_section.index("host_->DetachClient(this);"), close_section.index("delete this;"))

        # C2: URL credentials rejection, WebUI/live/VisibleURL/view-source checks,
        # MayAttachToRenderFrameHost override, and StartNext() re-check.
        self.assertIn("!url.has_username() && !url.has_password()", self.devtools_cc)
        self.assertIn("contents->GetWebUI()", self.devtools_cc)
        self.assertIn("frame->GetWebUI()", self.devtools_cc)
        self.assertIn("!frame->IsRenderFrameLive()", self.devtools_cc)
        self.assertIn("contents->GetVisibleURL()", self.devtools_cc)
        self.assertIn("entry->IsViewSourceMode()", self.devtools_cc)
        self.assertIn("bool MayAttachToURL(const GURL& url, bool is_webui) override", self.devtools_cc)
        self.assertIn("return !is_webui && AutomationURLAllowed(url);", self.devtools_cc)
        self.assertIn("bool MayAttachToRenderFrameHost(content::RenderFrameHost* frame) override", self.devtools_cc)
        may_attach_rfh = self.devtools_cc.split(
            "bool MayAttachToRenderFrameHost(content::RenderFrameHost* frame) override", 1
        )[1].split("bool MayReadLocalFiles()", 1)[0]
        self.assertIn("!frame->IsRenderFrameLive()", may_attach_rfh)
        self.assertIn("contents != host_->GetWebContents()", may_attach_rfh)
        self.assertIn("!frame_url.is_empty() && !AutomationURLAllowed(frame_url)", may_attach_rfh)
        self.assertIn("bool MayWriteLocalFiles() override { return false; }", self.devtools_cc)
        self.assertIn("StartAutomationProtocolRequest(", self.devtools_cc)
        automation_client_body = self.devtools_cc.split("class AutomationProtocolClient final", 1)[1]
        start_next = automation_client_body.split("void StartNext() {", 1)[1].split("void OnTimeout()", 1)[0]
        self.assertIn("AutomationWebContentsAllowed(host_->GetWebContents())", start_next)
        self.assertIn("SHAAR_POLICY_BLOCKED", start_next)

        # H1: Command 85 requires backendNodeId (no nodeId), pending cap, ephemeral cap, close on failed Submit.
        file_case = self.devtools_cc.split("case SHAAR_DEVTOOLS_DOM_SET_FILE_INPUT_FILES:", 1)[1]
        file_case = file_case.split("case SHAAR_DEVTOOLS_ACCESSIBILITY_ENABLE:", 1)[0]
        self.assertNotIn('"nodeId"', file_case)
        self.assertNotIn('"objectId"', file_case)
        self.assertIn('"backendNodeId"', file_case)
        self.assertIn("kMaxAutomationPendingRequests = 64", self.devtools_cc)
        self.assertIn("kMaxAutomationEphemeralClientsPerHost = 1", self.devtools_cc)
        self.assertIn("if (created)\n      client->Close();", self.devtools_cc)

        # H3: Input.dispatchKeyEvent disallows commands/isSystemKey, Meta/Cmd,
        # unconditional Copy/Paste/Cut, Ctrl/Shift clipboard shortcuts, Carbon NVKs, and Shift+Delete.
        key_section = self.devtools_cc.split("case SHAAR_DEVTOOLS_INPUT_DISPATCH_KEY_EVENT:", 1)[1]
        key_section = key_section.split("case SHAAR_DEVTOOLS_INPUT_INSERT_TEXT:", 1)[0]
        self.assertNotIn('"commands"', key_section)
        self.assertNotIn('"isSystemKey"', key_section)
        self.assertIn("AutomationKeyEventAllowed(params)", key_section)
        self.assertIn("(modifiers & 4) != 0", self.devtools_cc)
        self.assertIn("(modifiers & 2) != 0", self.devtools_cc)
        self.assertIn("IsUnconditionalClipboardKey(*value)", self.devtools_cc)
        self.assertIn('EqualsASCIIFold(value, "paste")', self.devtools_cc)
        self.assertIn('EqualsASCIIFold(value, "delete")', self.devtools_cc)
        self.assertIn('EqualsASCIIFold(value, "u+007f")', self.devtools_cc)
        self.assertIn("code == 7 || code == 8 ||", self.devtools_cc)
        self.assertIn("code == 9 || code == 114 || code == 117", self.devtools_cc)

        # H4: HandleDevToolsOperation private-scope check avoids Profile::FromBrowserContext downcast.
        private_scope_block = self.devtools_cc.split("DevTools tab is outside profile scope", 1)[1]
        private_scope_block = private_scope_block.split("DevTools tab is outside private scope", 1)[0]
        self.assertNotIn("Profile::FromBrowserContext", private_scope_block)
        self.assertIn("target_context->IsOffTheRecord()", private_scope_block)

        # C4.3: Input.dispatchMouseEvent disallows "back"/"forward" buttons and bounds inputs.
        mouse_section = self.devtools_cc.split("case SHAAR_DEVTOOLS_INPUT_DISPATCH_MOUSE_EVENT:", 1)[1]
        mouse_section = mouse_section.split("case SHAAR_DEVTOOLS_INPUT_DISPATCH_KEY_EVENT:", 1)[0]
        self.assertIn("OptionalFiniteNumeric(params, \"x\"", mouse_section)
        self.assertIn("OptionalBoundedInteger(params, \"modifiers\", 0, 15)", mouse_section)
        self.assertIn("OptionalBoundedInteger(params, \"clickCount\", 0, 3)", mouse_section)
        button_fn = self.devtools_cc.split("bool ValidMouseButton(", 1)[1].split("}", 1)[0]
        self.assertNotIn('"back"', button_fn)
        self.assertNotIn('"forward"', button_fn)

        # M1: Command 87 bounds depth (default 64) & rejects empty frameId; 5 pre-existing commands validated for automation.
        for case_name in (
            "case SHAAR_DEVTOOLS_DOM_SET_FILE_INPUT_FILES:",
            "case SHAAR_DEVTOOLS_DOM_FOCUS:",
            "case SHAAR_DEVTOOLS_DOM_SCROLL_INTO_VIEW_IF_NEEDED:",
        ):
            section = self.devtools_cc.split(case_name, 1)[1].split("case ", 1)[0].split("}\n", 1)[0]
            self.assertNotIn('"objectId"', section, case_name)
        ax_section = self.devtools_cc.split("case SHAAR_DEVTOOLS_ACCESSIBILITY_GET_FULL_AX_TREE:", 1)[1]
        ax_section = ax_section.split("case SHAAR_DEVTOOLS_DOM_FOCUS:", 1)[0]
        self.assertIn('OptionalBoundedInteger(params, "depth", 1, 64)', ax_section)
        self.assertIn('OptionalNonEmptyBoundedString(params, "frameId", 256)', ax_section)
        self.assertIn('params->Set("depth", 64);', self.devtools_cc)
        self.assertIn("ValidateAutomationParams(", self.devtools_cc)
        validate_automation_section = self.devtools_cc.split(
            "bool ValidateAutomationParams(", 1
        )[1].split("bool HasRequiredFields(", 1)[0]
        for enum_name in EXPECTED_PREEXISTING_AUTOMATION_COMMANDS:
            self.assertIn(f"case {enum_name}:", validate_automation_section)
        self.assertNotIn(
            "case SHAAR_DEVTOOLS_ACCESSIBILITY_GET_PARTIAL_AX_TREE:",
            validate_automation_section,
        )
        self.assertLess(
            self.devtools_cc.index("bool HasRequiredInteger("),
            self.devtools_cc.index("bool ValidateAutomationParams("),
        )
        self.assertIn("ValidScreenshotClip(", self.devtools_cc)
        self.assertIn("width->GetDouble() * scale_value <= 16384.0", self.devtools_cc)
        self.assertIn("height->GetDouble() * scale_value <= 16384.0", self.devtools_cc)

        # Hygiene: zero literal /Users/ paths inside patch 0190.
        self.assertNotIn("/Users/", PATCH.read_text())

    def test_unittest_bumps_command_82_upper_bounds_to_90_and_adds_automation_coverage(self):
        self.assertIn("#include <algorithm>", self.devtools_test)
        self.assertIn("#include <utility>", self.devtools_test)
        self.assertNotIn('"capability":2,"command":82', self.devtools_test)
        self.assertEqual(self.devtools_test.count('"capability":2,"command":90'), 4)
        self.assertIn('"capability":4,"command":90', self.devtools_test)
        self.assertIn("if (last_attached == client)\n      last_attached = nullptr;", self.devtools_test)
        self.assertIn("EXPECT_EQ(1, host->detach_count);", self.devtools_test)
        self.assertIn(
            "CloseAutomationProtocolSessionForTesting(capped_host.get());\n"
            "  task_environment()->RunUntilIdle();\n"
            "  EXPECT_TRUE(capped_host->attached_clients.empty());\n"
            "  EXPECT_EQ(SHAAR_NOT_FOUND, queued_replies[0].code);\n"
            "  EXPECT_EQ(SHAAR_NOT_FOUND, queued_replies[63].code);",
            self.devtools_test,
        )
        sync_test = self.devtools_test.split(
            "AutomationEphemeralSynchronousReplyAndAgentHostClosedAreSafe)", 1
        )[1].split("manual_host", 1)[0]
        self.assertLess(sync_test.index("EXPECT_EQ(0, sync_host->detach_count);"),
                        sync_test.index("task_environment()->RunUntilIdle();"))
        self.assertLess(sync_test.index("task_environment()->RunUntilIdle();"),
                        sync_test.index("EXPECT_EQ(SHAAR_OK, sync_reply.code);"))
        for test_name in (
            "AutomationCapabilityAllowsCommands82Through89AndBlocksPrivileged",
            "AutomationFileInputValidationRejectsUnsafePaths",
            "AutomationInputCommandsValidateKeysAndRequiredFields",
            "AutomationRejectsPrivateSessionWithPrivateDisallowed",
            "AutomationFileInputPathAllowedEnforcesRegularCanonicalOutsideProfileAndDev",
            "AutomationProtocolClientEnforcesAttachPolicyAndIsolatesFromProtocolClients",
            "AutomationEphemeralSynchronousReplyAndAgentHostClosedAreSafe",
            "AutomationMidQueueNavigationBlocksQueuedRequestsAndDetaches",
            "AutomationDispatchRoundtripInsertTextAndFullAXTree",
        ):
            self.assertIn(test_name, self.devtools_test)
        for regression_marker in (
            "SHAAR_DEVTOOLS_ACCESSIBILITY_GET_PARTIAL_AX_TREE",
            '"capability":4,"command":25',
            '"capability":4,"command":5',
            "https://user:pass@example.test/",
            "/tmp//a.txt",
            "/tmp/./a.txt",
            '"modifiers":4,"key":"v"',
            '"modifiers":0,"key":"Paste"',
            '"modifiers":8,"key":"Delete"',
            '"modifiers":2,"nativeVirtualKeyCode":9',
            '"modifiers":2,"keyIdentifier":"u+0056"',
            "view-source:https://example.test/",
            "NavigateAndFailFromBrowser",
        ):
            self.assertIn(regression_marker, self.devtools_test)

    def test_bridge_gates_automation_on_abi_minor_31_and_keeps_requested_minor_7(self):
        bridge_h = (ROOT / "Sources/ChromiumBridge/include/ChromiumBridge.h").read_text()
        bridge_mm = (ROOT / "Sources/ChromiumBridge/ChromiumBridge.mm").read_text()
        devtools_mm = (ROOT / "Sources/ChromiumBridge/ChromiumDevTools.mm").read_text()
        backend_mm = (ROOT / "Sources/ChromiumBridge/ChromiumShaarBackend.mm").read_text()

        self.assertIn("config.requested_minor = 7;", backend_mm)
        self.assertIn("kShaarAutomationABIMinor = 31;", backend_mm)
        self.assertIn("- (BOOL)automationSupported", backend_mm)
        self.assertIn("_symbols.abi_minor() >= kShaarAutomationABIMinor", backend_mm)

        self.assertIn("@property(nonatomic, readonly) BOOL automationSupported;", bridge_h)
        self.assertIn("- (void)automationCall:", bridge_h)
        self.assertNotIn("privateAutomationCall", bridge_h)
        self.assertNotIn("privateAutomationCall", devtools_mm)

        self.assertIn("- (BOOL)automationSupported { return NO; }", bridge_mm)
        self.assertIn("SHAAR_UNSUPPORTED_CAPABILITY", bridge_mm)

        # M2: ChromiumDevTools.mm JSON validity guard, main-thread assert,
        # shaarDevToolsCall automation gate, and engine error preservation.
        self.assertIn("[NSJSONSerialization isValidJSONObject:payload]", devtools_mm)
        devtools_call_start = devtools_mm.index("- (void)shaarDevToolsCall:")
        automation_call_start = devtools_mm.index("- (void)automationCall:", devtools_call_start)
        private_call_start = devtools_mm.index("- (void)shaarPrivateDevToolsCall:", automation_call_start)
        devtools_call_body = devtools_mm[devtools_call_start:automation_call_start]
        automation_call_body = devtools_mm[automation_call_start:private_call_start]
        self.assertIn("capability == kShaarDevToolsCapabilityAutomation && !self.automationSupported",
                      devtools_call_body)
        self.assertIn("NSAssert(NSThread.isMainThread", automation_call_body)
        self.assertIn("if (!error && ![weakSelf shaarDevToolsOwnsTabID:", automation_call_body)

        private_call_end = devtools_mm.index("- (BOOL)shaarPrivateDevToolsSubmit:", private_call_start)
        self.assertNotIn("kShaarDevToolsCapabilityAutomation",
                         devtools_mm[private_call_start:private_call_end])

        for _, (numeric_id, method) in EXPECTED_COMMANDS.items():
            with self.subTest(method=method):
                self.assertIn(f'@"{method}": @{numeric_id}', devtools_mm)


if __name__ == "__main__":
    unittest.main()
