# Native browser architecture

Shaar is a SwiftUI and AppKit application with its own Chromium engine layer. It has Spaces, profiles, tabs and pinned tabs, saved sessions, and command search over tabs and Spaces.

| Part | Where |
| --- | --- |
| Models and policy without windows or engine | `Sources/BrowserCore` |
| The app: windows, sidebar, stores, panels | `Sources/ArcusisBrowser` |
| Bridge to the engine, in Objective-C++ | `Sources/ChromiumBridge` ([[Engine_Interop_Boundary]]) |
| Engine layer and patches | [[Engine_Layer]] |

A Profile owns browser and account data and the preferences for them. A Space organizes tabs, has its own look and points to one Profile. Spaces that share a Profile share its account data. Choosing another profile in Settings changes which profile the settings are for, not the account of any window. See [[Profile_Space_Isolation]].

Calls that the engine cannot serve fail with an error; they never pretend to succeed.

## Two behaviors that are easy to miss

- **Back to safety without history.** When a security warning page has no page to go back to, Chromium moves the tab to its own New Tab page. The app does not save `chrome:` addresses, so `BrowserEngine` closes such a tab. In a private window `PrivatePageSession` shows the private start page instead.
- **Default browser.** `DefaultBrowserService.makeDefault` asks for `http` first and for `https` only if macOS did not switch both after its one question. A scheme that already opens in Shaar counts as done even if the call reports an error.

## A phone app (none exists)

`Sources/BrowserCore` imports neither AppKit nor SwiftUI, so it could hold the rules that a Mac and a phone app share: Spaces, tabs, history and the handling of typed addresses. Each app would have its own views, engine and system services. On iPhone and iPad the pages would use WebKit, the page type that Shaar already has for protected video ([[Protected_Video]]).

Related: [[Native_Window_Ownership]], [[Window_Chrome_Layout]].
