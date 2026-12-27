# 120 Hz rendering and resize guardrails

**0.3.7 design decision.** Keep the native page attached while browser chrome animates. At 120 Hz even a single synchronous resize can consume the 8.33 ms frame budget.

## View identity and geometry

1. Never resize Chromium’s `NSView` on every animation frame of a sidebar or drawer toggle. Animate chrome and clipping independently, then commit the final page bounds once. A reversed transition must discard its obsolete completion.
2. Never apply `.id(selectedSpaceID)` to `ChromiumPageContainerView` or its representable. Changing identity tears down the host, reparents the page and can lose first responder. Update selection in the existing host. Preserve the explicit fullscreen loan and return in [ChromiumPage.swift](../../Sources/ArcusisBrowser/ChromiumPage.swift).
3. Use `layerContentsPlacement = .topLeft` and a scoped `noActions` transaction for geometry changes. Anchor the last frame while the new surface arrives. Avoid implicit scaling and animation of the page layer.
4. Never use `CVDisplayLink` for this path. A wake-time callback waiting on the main thread can deadlock teardown. Use window-scoped display scheduling and invalidate it when detached. Never set `presentsWithTransaction` globally to mask a local synchronization issue.

## Regression checks

Count page attachments and frame changes during toggle, reversal, rapid Space switches and live resize. Toggle cost must remain independent of animation frame count. Check focus, hit testing, the final viewport and wake recovery on both 60 Hz and 120 Hz displays. Exercise live window resizing separately from chrome animation.

See [[Native_Window_Ownership]], [[Window_Chrome_Layout]] and [[Hardware_Adaptive_Performance]].
