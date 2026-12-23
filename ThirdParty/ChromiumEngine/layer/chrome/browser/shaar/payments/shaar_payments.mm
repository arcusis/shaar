// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/payments/shaar_payments.h"

#import <AppKit/AppKit.h>

#include <algorithm>

#include "content/public/browser/web_contents.h"
#include "ui/base/mojom/ui_base_types.mojom-shared.h"
#include "ui/views/view.h"
#include "ui/views/widget/widget.h"
#include "ui/views/widget/widget_delegate.h"
#include "ui/views/window/dialog_delegate.h"

namespace shaar::payments {

bool AllowsPaymentSheet(const HostWindowState& state) {
  return state.window_visible && !state.window_miniaturized &&
         state.page_visibility == content::Visibility::VISIBLE;
}

gfx::Rect SheetBounds(const gfx::Rect& page, const gfx::Size& preferred) {
  const int width = std::clamp(preferred.width(), 0, page.width());
  const int height = std::clamp(preferred.height(), 0, page.height());
  return gfx::Rect(page.x() + (page.width() - width) / 2, page.y(), width,
                   height);
}

bool HostsPage(content::WebContents* contents) {
  if (!contents || !contents->GetNativeView())
    return false;
  return !views::Widget::GetTopLevelWidgetForNativeView(
             contents->GetNativeView()) &&
         contents->GetTopLevelNativeWindow();
}

bool IsHostWindowActive(content::WebContents* contents) {
  if (!HostsPage(contents))
    return false;
  NSWindow* window = contents->GetTopLevelNativeWindow().GetNativeNSWindow();
  return AllowsPaymentSheet({
      .window_visible = static_cast<bool>(window.visible),
      .window_miniaturized = static_cast<bool>(window.miniaturized),
      .page_visibility = contents->GetVisibility(),
  });
}

views::Widget* ShowDialog(views::WidgetDelegate* dialog,
                          content::WebContents* contents) {
  // The page view's window is not a views::Widget, so a tab-modal dialog has
  // no host, and views shows a widget with a non-views parent as a top-level
  // window.
  dialog->SetModalType(ui::mojom::ModalType::kNone);
  views::Widget* widget = views::DialogDelegate::CreateDialogWidget(
      dialog, gfx::NativeWindow(), contents->GetNativeView());
  ShowOverPage(widget, contents);
  return widget;
}

void ShowOverPage(views::Widget* widget, content::WebContents* contents) {
  PositionDialog(widget, contents);
  widget->Show();
  // Attach the sheet to Shaar's window, as Chromium's tab-modal sheets are to
  // the browser window: it moves with the window and stays above it. A
  // top-level sheet would fall behind Shaar's window on a click on the page,
  // and the payment dialog closes itself when it is covered.
  NSWindow* host = contents->GetTopLevelNativeWindow().GetNativeNSWindow();
  NSWindow* sheet = widget->GetNativeWindow().GetNativeNSWindow();
  if (host && sheet && sheet.parentWindow != host)
    [host addChildWindow:sheet ordered:NSWindowAbove];
}

void PositionDialog(views::Widget* widget, content::WebContents* contents) {
  if (!widget || !contents)
    return;
  widget->SetBounds(SheetBounds(contents->GetContainerBounds(),
                                widget->GetRootView()->GetPreferredSize({})));
}

}  // namespace shaar::payments
