// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_PAGE_VIEW_BINDING_H_
#define CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_PAGE_VIEW_BINDING_H_

#include "base/functional/callback_helpers.h"
#include "chrome/browser/shaar/public/shaar_engine.h"
#include "ui/views/view_tracker.h"

class Browser;

namespace content {
class WebContents;
}

namespace shaar::windows_tabs {

// True only for an attached selected tab in an engine host never ordered onscreen.
bool HasNeverShownPageHost(shaar_window* window, content::WebContents* contents);
// Only the verification app may present a selected host on an invisible,
// click-through window to provide compositor frames for trusted input probes.
bool HasTransparentVerificationPageHost(shaar_window* window,
                                        content::WebContents* contents);
void ReleasePageHost(shaar_window* window);
void ShowSelectedWebContents(content::WebContents* previous,
                             content::WebContents* selected);
// Selecting a tab puts its page into Chromium's own hidden window, which would
// lay the page out for that window. Keep this from before the selection until
// after ActivatePageHost, so that the page only ever gets sizes from Shaar.
class ScopedPageSize {
 public:
  explicit ScopedPageSize(Browser* browser);
  ScopedPageSize(const ScopedPageSize&) = delete;
  ScopedPageSize& operator=(const ScopedPageSize&) = delete;
  ~ScopedPageSize();

 private:
  views::ViewTracker contents_view_;
};
void ActivatePageHost(shaar_window* window, Browser* browser,
                      content::WebContents* previous,
                      content::WebContents* selected);
// The app has accepted a popup and is about to show `window`. Call before the
// page is added to a tab strip. `contents` may be null when Chromium creates
// the page later.
void ExpectPopup(shaar_window* window, content::WebContents* contents);
// Keeps a page that Shaar presents visible until the runner runs. Null for a
// page that Shaar does not present.
[[nodiscard]] base::ScopedClosureRunner HoldPageVisible(
    content::WebContents* contents);
// Ends the short wait for a page that is moving between views, so that its
// visibility is final. Does nothing for a page that Shaar does not present.
void SettlePageVisibility(content::WebContents* contents);
}  // namespace shaar::windows_tabs

#endif  // CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_PAGE_VIEW_BINDING_H_
