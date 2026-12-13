# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The page host must forward successful native focus to WebContents."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
HOST = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/windows_tabs"
NATIVE_TESTS = (HOST / "shaar_page_view_host_unittest.mm").read_text()


def native_test(name):
    return NATIVE_TESTS.split(f"TEST_F(ShaarTabVisibilityTest, {name}) {{", 1)[1].split("\n}", 1)[0]


class PageFocusDeliveryTests(unittest.TestCase):
    def test_native_focus_is_forwarded_after_first_responder_succeeds(self):
        source = (HOST / "shaar_page_view_host.mm").read_text()
        focus = source.split("bool PageViewHost::Focus(", 1)[1].split("\n}", 1)[0]
        self.assertLess(focus.index("if (![target makeFirstResponder:tab_view])"),
                        focus.index("contents->Focus();"))

    def test_native_regression_observes_widget_and_web_contents_focus(self):
        self.assertNotIn("content::ExecJs(", NATIVE_TESTS)
        self.assertNotIn("content::EvalJs(", NATIVE_TESTS)
        self.assertIn("return host()->is_focused();", NATIVE_TESTS)
        self.assertIn("void OnWebContentsFocused(", NATIVE_TESTS)
        self.assertIn("void OnWebContentsLostFocus(", NATIVE_TESTS)
        source = native_test("FocusForwardsToSelectedWebContents")
        focused, blurred = source.split("postNotificationName:NSWindowDidResignKeyNotification", 1)
        self.assertIn("EXPECT_EQ(probe->focus_requests, 1);", focused)
        self.assertIn("EXPECT_TRUE(probe->HasFocus());", focused)
        self.assertIn("EXPECT_EQ(observer.focused, 1);", focused)
        self.assertIn("EXPECT_EQ(observer.blurred, 0);", focused)
        self.assertIn("EXPECT_FALSE(probe->HasFocus());", blurred)
        self.assertIn("EXPECT_EQ(observer.blurred, 1);", blurred)

    def test_rejected_native_focus_does_not_emit_page_focus(self):
        source = native_test("RejectedNativeFocusDoesNotFocusWebContents")
        self.assertIn("target.rejectFirstResponder = YES;", source)
        self.assertIn("EXPECT_FALSE(host.Focus(tab));", source)
        self.assertIn("EXPECT_EQ(probe->focus_requests, 0);", source)
        self.assertIn("EXPECT_FALSE(probe->HasFocus());", source)

    def test_repeated_native_focus_does_not_duplicate_page_focus(self):
        source = native_test("RepeatedNativeFocusKeepsPageFocusEventIdempotent")
        self.assertEqual(source.count("ASSERT_TRUE(host.Focus(tab));"), 2)
        self.assertIn("EXPECT_EQ(probe->focus_requests, 2);", source)
        self.assertIn("EXPECT_EQ(observer.focused, 1);", source)
        self.assertIn("EXPECT_EQ(observer.blurred, 0);", source)

    def test_unselected_native_view_does_not_focus_the_selected_page(self):
        source = native_test("UnselectedNativeViewDoesNotFocusSelectedWebContents")
        unselected, selected = source.split("ASSERT_TRUE(host.Focus(tab));", 1)
        self.assertIn("EXPECT_FALSE(host.Focus(unselected));", unselected)
        self.assertIn("EXPECT_EQ(probe->focus_requests, 0);", unselected)
        self.assertIn("EXPECT_FALSE(probe->HasFocus());", unselected)
        self.assertIn("EXPECT_EQ(probe->focus_requests, 1);", selected)
        self.assertIn("EXPECT_TRUE(probe->HasFocus());", selected)


if __name__ == "__main__":
    unittest.main()
