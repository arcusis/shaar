# Native browser architecture

The development app uses a SwiftUI/AppKit interface and the pinned Shaar Chromium framework through a direct Objective-C++ bridge. The native shell includes spaces, profiles, tabs, pinning, session persistence, and command search across tabs and spaces. Some features still need native Shaar support; unsupported calls fail closed.

When a security interstitial's "Back to safety" action has no earlier history entry, Chromium navigates the WebContents to its internal New Tab page (`chrome://newtab/`, `chrome://new-tab-page/`, or `chrome://new-tab-page-third-party/`). Because `BrowserSession` does not persist `chrome:` URLs, leaving that page open would display Chromium's New Tab page under the refused address and "Privacy error" title. `BrowserEngine` closes the tab on the next main-queue turn so the window returns to the previous tab or Shaar's empty space view; in private windows, `PrivatePageSession` redirects the tab to `about:blank` to show Shaar's native private start page.

Related: [[Profile_Space_Isolation]], [[Native_Window_Ownership]], [[Window_Chrome_Layout]].
