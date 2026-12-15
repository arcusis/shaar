# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Hidden documents dispatch scroll, resize, viewport and media-query events without a frame.

Each patch carries its own Blink regression test; this table pins the dispatch shape the
patches must keep. The manifest digest of every listed patch is verified once by
test_manifest_patches_validate_cleanly_with_engine_patches; here only listing is checked.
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


CASES = {
    "0140-blink-hidden-scroll-event-dispatch.patch": (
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
    "0141-blink-hidden-resize-event-dispatch.patch": (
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
    "0142-blink-hidden-visual-viewport-events.patch": (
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
    "0143-blink-hidden-scroll-snap-event-dispatch.patch": (
        Check(
            contains=(
                "EnqueueHiddenScrollSnapEvent",
                "TaskType::kDOMManipulation",
                "scrollsnapchange",
                "scrollsnapchanging",
                "if (hidden())",
                "HiddenDocumentScrollSnapEventsDispatchWithoutAnimationFrame",
                "EXPECT_TRUE(observer.Order().empty())",
                "testing::ElementsAre(1, 2)",
            ),
            absent=("task_type.h",),
        ),
    ),
    "0144-blink-hidden-scroll-related-events.patch": (
        Check(
            contains=(
                "EnqueueHiddenScrollRelatedEvent",
                "+void ScriptedAnimationController::EnqueueHiddenScrollRelatedEvent(Event* event) {\n"
                "+  if (!GetExecutionContext())\n+    return;\n"
                "   if (!InsertToPerFrameEventsMap(event))",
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
            end="HiddenDocumentScrollRelatedEventsDispatchWithoutAnimationFrame",
            absent=("+  EXPECT_THAT(observer.Order(), testing::ElementsAre(1, 2, 3));",),
        ),
    ),
}


class HiddenEventDispatchPatchTests(unittest.TestCase):
    def test_hidden_event_dispatch_patches_keep_their_dispatch_shape(self):
        for name, checks in CASES.items():
            text = (PATCHES / name).read_text()
            for index, check in enumerate(checks):
                with self.subTest(patch=name, check=index):
                    self.assert_check(text, check)

    def test_every_hidden_event_patch_is_listed_in_the_source_build_manifest(self):
        listed = [entry["file"] for entry in json.loads(MANIFEST.read_text())["patches"]]
        for name in CASES:
            with self.subTest(patch=name):
                self.assertEqual(listed.count(f"ThirdParty/ChromiumEngine/patches/{name}"), 1)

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
