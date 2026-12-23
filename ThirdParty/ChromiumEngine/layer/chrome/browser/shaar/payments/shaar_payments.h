// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_PAYMENTS_SHAAR_PAYMENTS_H_
#define CHROME_BROWSER_SHAAR_PAYMENTS_SHAAR_PAYMENTS_H_

#include "content/public/browser/visibility.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/geometry/size.h"

namespace content {
class WebContents;
}

namespace views {
class Widget;
class WidgetDelegate;
}  // namespace views

// Web payment sheets (PaymentRequest, Secure Payment Confirmation) for pages
// Shaar shows in its own window. Chromium's browser window for such a page
// stays hidden, so its "is the window active" answer and its tab-modal dialog
// host both describe a window the user never sees (#3938).
namespace shaar::payments {

// What the window showing a page looks like to the user.
struct HostWindowState {
  bool window_visible = false;
  bool window_miniaturized = false;
  content::Visibility page_visibility = content::Visibility::HIDDEN;
};

// A payment sheet may open only over the visible page of a visible window.
// Hidden, minimized, background and fully covered pages are refused, as
// Chromium refuses background tabs.
bool AllowsPaymentSheet(const HostWindowState& state);

// Centred over the page and aligned to its top edge, never larger than the
// page. All rectangles are in screen coordinates.
gfx::Rect SheetBounds(const gfx::Rect& page, const gfx::Size& preferred);

// True when the page's view sits in a window Shaar owns rather than in a views
// widget. Stock Chromium pages are always inside a views widget.
bool HostsPage(content::WebContents* contents);

// Replaces Chromium's browser-window check for a page HostsPage() accepts.
bool IsHostWindowActive(content::WebContents* contents);

// Shows `dialog` as a child window of the page's Shaar window, placed over the
// page, instead of in Chromium's hidden browser window. The widget owns the
// dialog the same way constrained_window::ShowWebModalDialogViews would.
views::Widget* ShowDialog(views::WidgetDelegate* dialog,
                          content::WebContents* contents);

// Shows a dialog that has a widget already, for example after Hide().
void ShowOverPage(views::Widget* widget, content::WebContents* contents);

// Keeps a shown sheet over the page after the sheet or the page resized.
void PositionDialog(views::Widget* widget, content::WebContents* contents);

}  // namespace shaar::payments

#endif  // CHROME_BROWSER_SHAAR_PAYMENTS_SHAAR_PAYMENTS_H_
