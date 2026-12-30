# Engine 82 Prepared Patch: Secure Input & AutoFillPanelService Isolation (#4630)

Prepared against pinned Chromium 159 (`d5259508ce2741a8a95a777bc5322901f84ffbf2`).
Do **not** apply to Engine 81; stage into `ThirdParty/ChromiumEngine/patches/` when cutting Engine 82.

> **Note on scope:** Agent hidden-tab and visible-tab click+fill both passed on `52842997221` (macOS 26) and `52843003155` (macOS 27). The `SetTextInputActive` gate (limit 1 below) is a defensive safety net with no failing hidden-tab repro yet.

## Design Limits
1. Gate `RenderWidgetHostViewMac::SetTextInputActive` on `!IsHeadless() && is_window_key_ && [NSApp isActive]`, and re-evaluate when the window becomes key again (`OnWindowIsKeyChanged(true)` -> `SetActive(true)` -> `SetTextInputActive(true)`) so password protection is never missing when a person returns to type a password.
2. Call `[[self inputContext] deactivate]` in `RenderWidgetHostViewCocoa -resignFirstResponder` when `self.inputContext` is the active `NSTextInputContext`.
3. Do **not** add `OnWindowIsKeyChanged(false)` in `applicationDidResignActive:` unless a test proves macOS fails to report it.
4. Return `nil` from `RenderWidgetHostViewCocoa -inputContext` when `![self window] || ![[self window] isKeyWindow] || ![NSApp isActive]` so background/hidden agent input never opens `AutoFillPanelService`.

## Prepared Diff

```diff
diff --git a/content/browser/renderer_host/render_widget_host_view_mac.mm b/content/browser/renderer_host/render_widget_host_view_mac.mm
index 167caa4514..a1b2c3d4e5 100644
--- a/content/browser/renderer_host/render_widget_host_view_mac.mm
+++ b/content/browser/renderer_host/render_widget_host_view_mac.mm
@@ -1928,6 +1928,12 @@ void RenderWidgetHostViewMac::SetTextInputActive(bool active) {
   bool should_enable_password_input = [active, this] {
     if (!active) {
       return false;
     }
+    if (IsHeadless() || !is_window_key_ || ![NSApp isActive]) {
+      return false;
+    }
 
     if (!this->GetActiveWidget()) {
       return false;
diff --git a/content/app_shim_remote_cocoa/render_widget_host_view_cocoa.mm b/content/app_shim_remote_cocoa/render_widget_host_view_cocoa.mm
index 1111111111..2222222222 100644
--- a/content/app_shim_remote_cocoa/render_widget_host_view_cocoa.mm
+++ b/content/app_shim_remote_cocoa/render_widget_host_view_cocoa.mm
@@ -2264,6 +2264,10 @@
     [_responderDelegate resignFirstResponder];
 
   _host->OnFirstResponderChanged(false);
+  NSTextInputContext* activeContext = [NSTextInputContext currentInputContext];
+  if (activeContext && activeContext == [self inputContext]) {
+    [activeContext deactivate];
+  }
   if (_closeOnDeactivate) {
     [self setHidden:YES];
     _host->RequestShutdown();
@@ -2715,6 +2719,11 @@
     return [contentView inputContext];
   }
 
+  if (![self window] || ![[self window] isKeyWindow] || ![NSApp isActive]) {
+    return nil;
+  }
+
   if (_textInputType == ui::TEXT_INPUT_TYPE_NONE ||
       _textInputType == ui::TEXT_INPUT_TYPE_PASSWORD) {
     return nil;
```
