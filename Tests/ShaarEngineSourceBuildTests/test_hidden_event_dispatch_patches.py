# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Hidden documents dispatch scroll, resize, viewport and media-query events without a frame.

The consolidated Blink patch carries regression tests for each dispatch path.
"""

from dataclasses import dataclass
import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
PATCHES = ROOT / "ThirdParty/ChromiumEngine/patches"
LAYER = ROOT / "ThirdParty/ChromiumEngine/layer"
MANIFEST = ROOT / "ThirdParty/ChromiumEngine/source-build.json"
GUARD = "+  if (!GetExecutionContext())\n+    return;"


@dataclass(frozen=True)
class Check:
    """Requirements for a patch, or for the part of it between `start` and `end`."""

    contains: tuple[str, ...] = ()
    absent: tuple[str, ...] = ()
    counts: tuple[tuple[str, int], ...] = ()
    before: tuple[tuple[str, str], ...] = ()
    start: str | None = None
    end: str | None = None


def region(text: str, check: Check) -> str:
    if check.start is not None:
        text = text.split(check.start, 1)[1]
    if check.end is not None:
        text = text.split(check.end, 1)[0]
    return text


PATCH = PATCHES / "0140-blink-hidden-event-dispatch.patch"
CASES = {
    "scroll": (
        Check(
            contains=(
                "if (hidden())",
                "EnqueueHiddenScrollEvent",
                "+void ScriptedAnimationController::EnqueueHiddenScrollEvent(Event* event) {\n"
                "+  if (!GetExecutionContext())\n+    return;\n"
                "+  if (!InsertToPerFrameEventsMap(event))",
                "TaskType::kDOMManipulation",
                '+#include "third_party/blink/public/platform/task_type.h"',
                "event_type_names::kScrollend",
                "HiddenDocumentScrollEventsDispatchWithoutAnimationFrame",
                "HiddenDocumentElementScrollEventsDispatchWithoutAnimationFrame",
                "body->addEventListener(",
                "GetDocument().EnqueueScrollEventForNode(body)",
                "GetDocument().EnqueueScrollEndEventForNode(body)",
            ),
        ),
    ),
    "resize": (
        Check(
            contains=(
                "if (!hidden())",
                "EnqueueHiddenResizeEvent",
                " void Document::EnqueueResizeEvent() {\n+  if (!GetExecutionContext())\n+    return;",
                "TaskType::kDOMManipulation",
                "HiddenDocumentResizeEventDispatchesWithoutAnimationFrame",
                "hidden_media_query_change_task_pending_",
                "DispatchHiddenMediaQueryChangeTask",
                "DispatchMediaQueryListEventsAndCallbacks",
                "HiddenDocumentMediaQueryListListenersDispatchWithoutAnimationFrame",
                "HiddenDocumentMediaQueryListenerBatchesDispatchTogether",
                "EnqueueMediaQueryChangeListeners(first_batch)",
                "EnqueueMediaQueryChangeListeners(second_batch)",
            ),
        ),
        Check(
            start="void Document::DispatchHiddenResizeEventTask",
            end="void Document::EnqueueMediaQueryChangeListeners",
            contains=(GUARD,),
            before=(("+  if (!GetExecutionContext())",
                     "scripted_animation_controller_->DispatchHiddenResizeEvents"),),
        ),
        Check(
            start="void Document::EnqueueMediaQueryChangeListeners",
            end="void Document::DispatchHiddenMediaQueryChangeTask",
            contains=(GUARD,),
            before=(("+  if (!GetExecutionContext())",
                     "scripted_animation_controller_->EnqueueMediaQueryChangeListeners"),),
        ),
        Check(
            start="void Document::DispatchHiddenMediaQueryChangeTask",
            contains=(GUARD, "DispatchMediaQueryListEventsAndCallbacks"),
            before=(("+  if (!GetExecutionContext())",
                     "scripted_animation_controller_->DispatchMediaQueryListEventsAndCallbacks"),),
        ),
    ),
    "visual viewport": (
        Check(
            contains=(
                "hidden_visual_viewport_event_task_pending_",
                "+void Document::EnqueueVisualViewportEvent(Event* event) {\n"
                "+  if (!GetExecutionContext())\n+    return;\n"
                "   scripted_animation_controller_->EnqueuePerFrameEvent(event);",
                "TaskType::kDOMManipulation",
                "event->target() == target",
                "DispatchEvents(blink::BindRepeating(",
                "WrapPersistent(visual_viewport)));",
                "HiddenDocumentVisualViewportEventsDispatchWithoutAnimationFrame",
                'AtomicString("scroll")',
                'AtomicString("scrollend")',
                'AtomicString("resize")',
                "EnqueueVisualViewportScrollEvent",
                "EnqueueVisualViewportScrollEndEvent",
                "EnqueueVisualViewportResizeEvent",
                *(
                    "+  if (!GetExecutionContext() || !domWindow())\n"
                    f"+    return;\n   {event}* event ="
                    for event in (
                        "VisualViewportScrollEvent",
                        "VisualViewportScrollEndEvent",
                        "VisualViewportResizeEvent",
                    )
                ),
            ),
            counts=(
                ("EnqueueVisualViewportEvent(event)", 3),
                ("+  if (!GetExecutionContext() || !domWindow())", 4),
            ),
        ),
    ),
    "scroll snap": (
        Check(
            contains=(
                "EnqueueHiddenScrollRelatedEvent(",
                "TaskType::kDOMManipulation",
                "scrollsnapchange",
                "scrollsnapchanging",
                "if (hidden())",
                "EnqueueScrollSnapChangeEvent",
                "EnqueueScrollSnapChangingEvent",
                "EXPECT_TRUE(observer.Order().empty())",
                "testing::ElementsAre(1, 2, 3)",
            ),
            counts=(("blink/public/platform/task_type.h", 1),),
        ),
    ),
    "overscroll": (
        Check(
            contains=(
                "EnqueueHiddenScrollRelatedEvent",
                "+void ScriptedAnimationController::EnqueueHiddenScrollRelatedEvent(Event* event) {\n"
                "+  if (!GetExecutionContext())\n+    return;\n"
                "+  if (!InsertToPerFrameEventsMap(event))",
                'AtomicString("overscroll")',
                "EnqueueOverscrollEvent",
                '+  GetDocument().EnqueueOverscrollEvent(AtomicString("overscroll"),\n'
                "+                                       GetDocument().body(),\n"
                "+                                       GetDocument().body(),",
                "HiddenDocumentScrollRelatedEventsDispatchWithoutAnimationFrame",
                "+  GetDocument().body()->addEventListener(",
                "EXPECT_TRUE(observer.Order().empty())",
            ),
        ),
        Check(
            start="HiddenDocumentScrollRelatedEventsDispatchWithoutAnimationFrame",
            contains=("testing::ElementsAre(1, 2, 3)",),
        ),
        Check(
            start="HiddenDocumentMediaQueryListenerBatchesDispatchTogether",
            end="HiddenDocumentScrollRelatedEventsDispatchWithoutAnimationFrame",
            absent=("+  EXPECT_THAT(observer.Order(), testing::ElementsAre(1, 2, 3));",),
        ),
    ),
}


class HiddenEventDispatchPatchTests(unittest.TestCase):
    def test_hidden_event_dispatch_patches_keep_their_dispatch_shape(self):
        text = PATCH.read_text()
        for name, checks in CASES.items():
            for index, check in enumerate(checks):
                with self.subTest(event=name, check=index):
                    self.assert_check(text, check)

    def test_hidden_event_patch_is_listed_once(self):
        listed = [entry["file"] for entry in json.loads(MANIFEST.read_text())["patches"]]
        self.assertEqual(listed.count(str(PATCH.relative_to(ROOT))), 1)

    def assert_check(self, text: str, check: Check) -> None:
        part = region(text, check)
        for needle in check.contains:
            self.assertIn(needle, part)
        for needle in check.absent:
            self.assertNotIn(needle, part)
        for needle, count in check.counts:
            self.assertEqual(part.count(needle), count, needle)
        for first, second in check.before:
            self.assertLess(part.index(first), part.index(second))

    def test_trusted_scroll_uses_allowlisted_native_wheel_input(self):
        devtools = LAYER / "chrome/browser/shaar/devtools"
        source = (devtools / "shaar_devtools.cc").read_text()
        tests = (devtools / "shaar_devtools_unittest.cc").read_text()
        for needle in ("DispatchTrustedScroll", "ForwardWheelEvent(event)", "ParseProbeScrollArguments"):
            self.assertIn(needle, source)
        self.assertIn("SHAAR_OP_PROBE_TRUSTED_SCROLL", tests)
        self.assertIn('"feed"', tests)


if __name__ == "__main__":
    unittest.main()
