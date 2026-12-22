// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_WINDOW_COVER_H_
#define CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_WINDOW_COVER_H_

#import <AppKit/AppKit.h>

#include <cstddef>
#include <optional>

#include "base/containers/span.h"

namespace shaar::windows_tabs {

// What the covering rule knows about one window.
struct WindowFacts {
  NSRect frame = NSZeroRect;
  bool key_or_main = false;
  // A browser window of Shaar. Picture in picture, panels, sheets and popovers
  // are not.
  bool hosts_pages = false;
  bool child_or_sheet = false;
  bool on_screen = false;
  bool on_active_space = false;
  bool in_fullscreen_change = false;
  // Fully opaque, and takes the mouse events in its frame.
  bool opaque = false;
};

// Reads the facts that AppKit knows. The caller sets the others.
WindowFacts ReadWindowFacts(NSWindow* window);

// macOS does not report a window covered by another one of the same size,
// because its rounded corners show through. Returns the position of the window
// that covers the one at `index`, or nothing in any doubt.
std::optional<size_t> FindCoveringWindow(
    base::span<const WindowFacts> front_to_back,
    size_t index);

}  // namespace shaar::windows_tabs

#endif  // CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_WINDOW_COVER_H_
