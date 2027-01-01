// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_PAGE_VISIBILITY_H_
#define CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_PAGE_VISIBILITY_H_

#import <AppKit/AppKit.h>

#include <vector>

#include "base/functional/callback_helpers.h"
#include "base/memory/weak_ptr.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "content/public/browser/visibility.h"
#include "content/public/browser/web_contents_user_data.h"

namespace shaar::windows_tabs {

// ShaarPageHostWindow posts this after it was ordered in or out, or became
// transparent or opaque.
extern NSNotificationName const kPageHostWindowOrderedNotification;

// Decides whether the pages shown in one host window can be seen.
//
// macOS reports a window as covered until it has drawn it, so that report only
// counts after macOS has once reported the window visible since it was last
// shown. kWindowShownLimit ends the wait for a window that opens behind others
// or on another Space.
class WindowVisibility {
 public:
  static constexpr base::TimeDelta kWindowShownLimit = base::Seconds(2);
  // One last wait for a key window still moving into or out of fullscreen.
  static constexpr base::TimeDelta kFullscreenGrace = base::Seconds(1);
  // How long another Shaar window must cover this one before that counts.
  static constexpr base::TimeDelta kCoverLimit = base::Seconds(1);

  explicit WindowVisibility(NSWindow* window);
  ~WindowVisibility();
  WindowVisibility(const WindowVisibility&) = delete;
  WindowVisibility& operator=(const WindowVisibility&) = delete;

  // Null for a window that does not host Shaar pages.
  static WindowVisibility* For(NSWindow* window);
  // For a window without a WindowVisibility. Trusts the report of macOS.
  static content::Visibility DecideOnce(NSWindow* window);

  // The app has accepted a popup and shows this window next.
  void ExpectToBeShown();
  // Reads the window again and updates its pages.
  void Refresh();
  content::Visibility Decide() const;
  // Not on screen and not in the Dock.
  bool IsOrderedOut() const;
  bool IsOpening() const { return stage_ == Stage::kOpening; }

 private:
  friend class PageVisibility;

  enum class Stage {
    kNotShown,
    // Not ordered in yet, but about to be.
    kOpening,
    // Ordered in, and macOS has not reported it visible yet.
    kAppearing,
    kFullscreenGrace,
    kShown,
  };

  static content::Visibility Decide(NSWindow* window, Stage stage);
  void ReadWindow();
  void SetStage(Stage stage);
  bool CanWaitForFullscreen() const;
  void OnShownLimit();
  // This window was moved, resized, ordered or faded. That ends every cover it
  // is part of.
  void OnWindowChanged();
  static void UpdateCovers(NSWindow* changed);
  void UpdateCover(NSWindow* changed);
  void OnCoverLimit();
  // The window in front that covers this one now, if any.
  NSWindow* FindCover() const;
  void FullscreenChangeStarted();
  void FullscreenChangeEnded();
  void AppUnhidden();
  void DisplaysAsleep(bool asleep);

  __strong NSWindow* window_ = nil;
  Stage stage_ = Stage::kNotShown;
  bool displays_asleep_ = false;
  // macOS reports a window covered and visible in turns while it moves between
  // Spaces.
  bool fullscreen_change_ = false;
  base::OneShotTimer shown_limit_;
  bool covered_ = false;
  base::OneShotTimer cover_limit_;
  __strong NSMutableArray* observers_ = nil;
  __strong NSMutableArray* workspace_observers_ = nil;
  base::WeakPtrFactory<WindowVisibility> weak_factory_{this};
};

// The only writer of a page's visibility once Shaar presents the page.
class PageVisibility final
    : public content::WebContentsUserData<PageVisibility> {
 public:
  // How long a page may lack a place in a window before that hides it. The app
  // moves page views between its containers.
  static constexpr base::TimeDelta kPlaceLostLimit = base::Milliseconds(100);

  ~PageVisibility() override;

  // Takes the page over from Chromium. Does not change its visibility.
  static PageVisibility& Own(content::WebContents* contents);
  static PageVisibility* Get(content::WebContents* contents);
  // Chromium decides again.
  static void GiveBack(content::WebContents* contents);

  // The page is the selected tab of `window`.
  void Select(WindowVisibility* window);
  // The page was deselected. Hides it until its view gets a new place.
  void Dismiss();
  // Reads where the page's view is now. Hides the page at once when the app has
  // hidden its view, and after kPlaceLostLimit when the view has no parent.
  void PlaceChanged();
  // Decides from the place of the view now, without waiting for a new one.
  void SettlePlace();
  // Keeps the page visible until the runner runs.
  [[nodiscard]] base::ScopedClosureRunner Hold();
  void Update();

  // A window has changed. Updates the pages in all windows, because one window
  // can cover another.
  static void UpdatePages();
  // The window is going away.
  static void ForgetWindow(WindowVisibility* window);

 private:
  friend class content::WebContentsUserData<PageVisibility>;
  explicit PageVisibility(content::WebContents* contents);

  static std::vector<base::WeakPtr<PageVisibility>> PagesInWindows();
  NSView* view();
  // The host window that shows the page's view now, if any.
  WindowVisibility* WindowWithView();
  bool AwaitsWindow() const;
  void SetWindow(WindowVisibility* window);
  void ReleaseHold();
  content::Visibility Decide();

  bool selected_ = false;
  int holds_ = 0;
  // The window that decides for this page. Kept for kPlaceLostLimit after the
  // view has left it. Null means the page is shown nowhere.
  base::WeakPtr<WindowVisibility> window_;
  base::OneShotTimer place_lost_;
  base::WeakPtrFactory<PageVisibility> weak_factory_{this};
  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

}  // namespace shaar::windows_tabs

#endif  // CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_PAGE_VISIBILITY_H_
