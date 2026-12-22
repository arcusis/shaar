// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/windows_tabs/shaar_window_cover.h"

namespace shaar::windows_tabs {

namespace {

bool CanCover(const WindowFacts& window) {
  return window.hosts_pages && !window.child_or_sheet && window.on_screen &&
         window.on_active_space && !window.in_fullscreen_change &&
         window.opaque;
}

}  // namespace

WindowFacts ReadWindowFacts(NSWindow* window) {
  WindowFacts facts;
  facts.frame = window.frame;
  facts.key_or_main = window.isKeyWindow || window.isMainWindow;
  facts.child_or_sheet = window.parentWindow || window.isSheet;
  facts.on_screen = window.isVisible && !window.isMiniaturized &&
                    (window.occlusionState & NSWindowOcclusionStateVisible);
  facts.on_active_space = window.isOnActiveSpace;
  facts.opaque =
      window.isOpaque && window.alphaValue >= 1 && !window.ignoresMouseEvents;
  return facts;
}

std::optional<size_t> FindCoveringWindow(
    base::span<const WindowFacts> front_to_back,
    size_t index) {
  if (front_to_back[index].key_or_main)
    return std::nullopt;
  for (size_t i = 0; i < index; ++i) {
    if (CanCover(front_to_back[i]) &&
        NSContainsRect(front_to_back[i].frame, front_to_back[index].frame)) {
      return i;
    }
  }
  return std::nullopt;
}

}  // namespace shaar::windows_tabs
