# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A quit shows a page's beforeunload prompt and waits for the answer (issue #3930)."""

from pathlib import Path
import unittest

from Tests.ShaarEngineSourceBuildTests.abi_helper import parse_abi_minor


ROOT = Path(__file__).resolve().parents[2]
LAYER = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar"
BRIDGE = ROOT / "Sources/ChromiumBridge"
BACKEND = (BRIDGE / "ChromiumShaarBackend.mm").read_text()


def body(source, signature):
    start = source.rindex(signature)
    return source[start:source.index("\n}\n", start)]


class EngineTests(unittest.TestCase):
    def test_quit_options_are_abi_23(self):
        header = (LAYER / "public/shaar_engine.h").read_text()
        self.assertGreaterEqual(parse_abi_minor(header), 23)
        self.assertIn("SHAAR_QUIT_SKIP_BEFORE_UNLOAD = 1", header)
        self.assertIn("shaar_engine_request_quit_with_options(", header)
        self.assertIn("_shaar_engine_request_quit_with_options",
                      (LAYER / "shaar_engine.exports").read_text())

    def test_beforeunload_keeps_its_tab_during_a_quit(self):
        tabs = (LAYER / "windows_tabs/shaar_windows_tabs.cc").read_text()
        self.assertIn("EngineQuitRequested(engine)", body(tabs, "BrowserTabRegistryImpl::FindRegularTab("))
        handles = (LAYER / "windows_tabs/shaar_windows_tabs_lifecycle.cc").read_text()
        self.assertIn("EngineQuitRequested(tab->engine)", body(handles, "FindTabOfPage("))
        leaving = body(handles, "std::optional<PageTab> FindTabOfLeavingPage(")
        self.assertNotIn("EngineQuitRequested", leaving)
        self.assertIn("window->closing", leaving)
        dialogs = (LAYER / "javascript_dialogs/shaar_javascript_dialogs.cc").read_text()
        self.assertIn("FindTabOfLeavingPage(contents)", body(dialogs, "FindDialogTab(\n"))
        run = body(dialogs, "void Manager::RunBeforeUnloadDialog(")
        self.assertLess(run.index("QuitSkipsBeforeUnload"), run.index("Start("))

    def test_no_page_stays_in_a_window_that_closes(self):
        dialogs = (LAYER / "javascript_dialogs/shaar_javascript_dialogs.cc").read_text()
        run = body(dialogs, "void Manager::RunBeforeUnloadDialog(")
        self.assertLess(run.index("WindowOfPageIsClosing(web_contents)"), run.index("Run(true"))
        self.assertLess(run.index("Run(true"), run.index("Start("))
        self.assertIn("pending.window_id == window_id",
                      body(dialogs, "void LeavePendingBeforeUnloadInWindow("))
        handles = (LAYER / "windows_tabs/shaar_windows_tabs_lifecycle.cc").read_text()
        self.assertIn("window->closing", body(handles, "bool WindowOfPageIsClosing("))
        close = body(handles, "shaar_error_code shaar_window_close(")
        steps = ["BeginWindowClose(", "LeavePendingBeforeUnloadInWindow(", "LiveWindow(window) ?", "CloseBrowser("]
        places = [close.index(step) for step in steps]
        self.assertEqual(places, sorted(places))

    def test_a_question_and_its_end_name_the_session_of_the_page(self):
        dialogs = (LAYER / "javascript_dialogs/shaar_javascript_dialogs.cc").read_text()
        self.assertIn("{identity.session_id.data(), identity.session_id.size()}", body(dialogs, "bool Start("))
        self.assertIn("{pending.session_id.data(), pending.session_id.size()}", body(dialogs, "void EmitDismiss("))
        answer = body(dialogs, "shaar_error_code HandleJavaScriptDialogOperation(")
        self.assertLess(answer.index("!ScopeOwnsDialog("), answer.index("Finish("))

    def test_skipping_quit_answers_leave_for_pending_prompts(self):
        lifecycle = (LAYER / "lifecycle/shaar_lifecycle.cc").read_text()
        quit = body(lifecycle, "shaar_error_code shaar_engine_request_quit_with_options(")
        self.assertIn("LeavePendingBeforeUnload(engine)", quit)
        self.assertIn("QuitOptionsAreValid(options)", quit)
        self.assertIn("shaar_engine_request_quit_with_options(engine, 0, error)",
                      body(lifecycle, "shaar_error_code shaar_engine_request_quit("))
        cancelled = body(lifecycle, "void EngineQuitCancelled(")
        self.assertIn("skip_before_unload = false", cancelled)


class BridgeTests(unittest.TestCase):
    def test_quit_options_need_abi_23_and_the_optional_symbol(self):
        self.assertIn("static const uint32_t kShaarQuitOptionsABIMinor = 23;", BACKEND)
        method = body(BACKEND, "- (BOOL)quitWithoutBeforeUnloadPrompts {")
        self.assertIn("!_symbols.request_quit_with_options", method)
        self.assertIn("_symbols.abi_minor() < kShaarQuitOptionsABIMinor", method)
        self.assertIn("SHAAR_QUIT_SKIP_BEFORE_UNLOAD", method)
        self.assertIn("- (BOOL)quitWithoutBeforeUnloadPrompts { return NO; }",
                      (BRIDGE / "ChromiumBridge.mm").read_text())

    def test_fail_safe_waits_for_the_answer_and_rearms_after_leave(self):
        timer = body(BACKEND, "- (void)endQuitIfStalled:")
        self.assertLess(timer.index("_shaarBeforeUnloadRequests.count) return;"),
                        timer.index("[self endStalledQuit]"))
        resolve = body(BACKEND, "- (void)resolveJavaScriptDialogRequestID:")
        self.assertIn("[_shaarBeforeUnloadRequests removeObject:requestID]", resolve)
        self.assertIn("if (beforeUnload) [self leaveQuestionAnswered:accepted];", resolve)
        self.assertIn("[self stopQuitFailSafe];",
                      BACKEND[BACKEND.index('"engine.quitCancelled"'):])
        self.assertIn("[_shaarBeforeUnloadRequests addObject:requestID]",
                      body(BACKEND, "- (void)pageAsksToLeave:"))


if __name__ == "__main__":
    unittest.main()
