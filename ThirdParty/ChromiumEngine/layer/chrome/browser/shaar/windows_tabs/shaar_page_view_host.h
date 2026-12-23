// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_PAGE_VIEW_HOST_H_
#define CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_PAGE_VIEW_HOST_H_

#import <AppKit/AppKit.h>

#include <optional>

#include "base/memory/weak_ptr.h"
#include "chrome/browser/shaar/public/shaar_engine.h"
#include "chrome/browser/shaar/windows_tabs/shaar_page_visibility.h"
#include "content/public/browser/web_contents_observer.h"
#include "ui/gfx/geometry/rect.h"

namespace content {
class NavigationHandle;
class WebContents;
}

namespace shaar::windows_tabs {

// UI-thread AppKit owner. Chromium owns the tab view; this class only borrows it
// while selected. The window and its content view live until the ABI window closes.
// Pages shown in the window get their visibility from PageVisibility only.
class PageViewHost final : public content::WebContentsObserver {
 public:
  explicit PageViewHost(NSRect frame, NSWindow* window = nil);
  ~PageViewHost();
  PageViewHost(const PageViewHost&) = delete;
  PageViewHost& operator=(const PageViewHost&) = delete;

  NSWindow* window() const { return window_; }
  bool NeverShown() const;
  NSView* view() const { return view_; }
  NSView* selected_view() const { return selected_view_; }
  bool Attach(NSView* tab_view);
  bool Detach(NSView* tab_view);
  void Resize(NSSize size);
  bool Focus(NSView* tab_view);
  void SetSelectedWebContents(content::WebContents* contents);
  void RefreshVisibility();
  // The app has accepted a popup and shows this window next. `contents` may be
  // null when Chromium creates the page later.
  void ExpectPopup(content::WebContents* contents);
  void DidFinishNavigation(content::NavigationHandle* navigation_handle) override;
  void SetDevToolsView(NSView* frontend);
  void SetDevToolsContents(content::WebContents* frontend);
  void SetDevToolsPageBounds(const gfx::Rect& bounds);
  bool GetDevToolsGeometry(shaar_devtools_geometry* out) const;
  void LayoutPages();

 private:
  // Gives the selected view back without hiding its page.
  void ReleaseSelectedView();
  void SelectContents(content::WebContents* contents);
  // The area that `tab_view` fills in this window, in coordinates of `view_`.
  // Empty for a page that comes from elsewhere.
  std::optional<NSRect> PlaceOf(NSView* tab_view) const;

  __strong NSWindow* window_ = nil;
  __strong NSView* view_ = nil;
  __strong NSView* selected_view_ = nil;
  // Where the selected page waits in `view_` until the app puts it back into its
  // container. Without a value it fills `view_`.
  std::optional<NSRect> waiting_place_;
  __strong NSView* devtools_view_ = nil;
  base::WeakPtr<content::WebContents> devtools_contents_;
  gfx::Rect devtools_page_bounds_;
  __strong id frame_observer_ = nil;
  __strong id page_frame_observer_ = nil;
  bool laying_out_pages_ = false;
  base::WeakPtr<content::WebContents> selected_contents_;
  std::optional<WindowVisibility> visibility_;
};

}  // namespace shaar::windows_tabs

#endif  // CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_PAGE_VIEW_HOST_H_
