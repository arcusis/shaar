# Release 0.3.8 preparation (draft)

Draft release notes and full real-window scenario checklist for the 0.3.8 release run on both `macos-26` and `xcode-27`.

## Draft release notes (`release.sh --notes` HTML)

```html
<li><strong>Works with Zerm</strong>
<ul>
<li><strong>Read Aloud with Zerm.</strong> Right-click selected text on a page, including inside embedded frames, and choose <strong>Read Aloud with Zerm</strong>.</li>
<li><strong>Direct local link with Zerm.</strong> Connect Zerm directly to Shaar on your Mac.</li>
<li><strong>Quieter tabs while you dictate.</strong> Shaar automatically lowers tab audio while you dictate with Zerm and brings the volume back when you finish.</li>
</ul>
</li>
<li><strong>For developers</strong>
<ul>
<li><strong>Share Network rules across a project folder.</strong> Choose a project folder in DevTools Network rules to reuse the same rules across sites in that project. Shaar asks with a native macOS folder-access prompt before DevTools edits files for Network rules, Workspace, or Overrides.</li>
<li><strong>Calmer Inspector with accurate highlights.</strong> Inspector highlights now match the visible page area, key-value rows are easier to scan, and search works across the panel.</li>
<li><strong>Links from DevTools open cleanly in a new tab.</strong></li>
<li><strong>Unpacked extension errors in Settings.</strong> When Developer Mode is on, errors from unpacked extensions appear right in <strong>Settings &gt; Developer Mode</strong>.</li>
<li><strong>Docked extension popups stay open</strong> as you switch tabs or move to another page. The Extensions page in Settings restores its list-and-details layout, and Dev Mode controls match Shaar’s native look.</li>
<li><strong>Errors on local pages on macOS 26.</strong> Clicking the local errors count now opens the <strong>Local issues</strong> popover on macOS 26 as well as macOS 27.</li>
</ul>
</li>
<li><strong>Files, Library and sharing</strong>
<ul>
<li><strong>Open Office documents and local files in tabs.</strong> View Word (<code>.docx</code>) and other local documents directly in Shaar tabs, or open the Library file viewer pane beside a page.</li>
<li><strong>Cleaner document previews.</strong> Word (<code>.docx</code>) previews keep their scrollbar at the window edge, local file tabs can be shared directly, and previews of downloaded files stay offline.</li>
<li><strong>One Share panel for websites and Shaar.</strong> Click the Share button beside extensions, or use a website’s own Share button, to open Shaar’s Share panel with the requesting site clearly named.</li>
<li><strong>Floating Find bar.</strong> Press Command-F to search a page in a floating glass capsule.</li>
</ul>
</li>
<li><strong>AI agents</strong>
<ul>
<li><strong>AI agents stay out of your way.</strong> Background agent tabs no longer steal keyboard focus, switch the tab you are looking at, or bring Shaar windows forward while you work.</li>
<li><strong>Faster with many tabs and smoother updates.</strong> Many AI agents working across many tabs run faster, and open agent sessions update smoothly across Shaar updates.</li>
</ul>
</li>
<li><strong>macOS, Hebrew and windowing polish</strong>
<ul>
<li><strong>Arrow-key navigation in Settings on macOS 27.</strong> Move through the Settings sidebar with the Up and Down arrow keys. Settings also keeps focus after installing an extension, keeps scrollbars clear of profile buttons, and renders selected profile text clearly.</li>
<li><strong>Persistent website notifications stay on screen</strong> until you click or dismiss them.</li>
<li><strong>Floating video stays with you.</strong> Floating video stays in the active Space when you switch Spaces, stays above the Dock, and opens smoothly on the first try.</li>
<li><strong>Hebrew right-to-left menus.</strong> In Hebrew, Shaar’s sidebar and page right-click menus lay out from right to left while keeping web page dropdown lists in the page’s own direction.</li>
<li><strong>Large bookmark collections stay responsive.</strong> The Bookmark Editor stays smooth even with 50,000 bookmarks, and bookmark search results stay visible while you type.</li>
<li><strong>Fast 300-tab window closing and preserved tabs.</strong> Closing a window with 300 tabs stays fast, and closing your last regular window keeps its tabs when you reopen Shaar.</li>
<li><strong>Consistent menu icons and VoiceOver improvements.</strong> Menus use consistent icons throughout Shaar, and VoiceOver reads the Add Extensions and media menus on macOS 27.</li>
</ul>
</li>
<li><strong>Known limits</strong>
<ul>
<li><strong>Notifications of websites:</strong> If you allow notifications for a website and nothing happens: click the clock in the menu bar, find “Shaar” Notifications there, and choose Options &gt; Allow. Then allow the website again.</li>
<li><strong>Import:</strong> passwords, cookies, payment cards and extensions do not come along. You sign in to your websites again.</li>
<li><strong>A very long history takes time.</strong> Most histories are there within a minute or two. A very long one, with 100,000 visits, can take 20 minutes or more. You can browse meanwhile, but do not quit Shaar until the import is done.</li>
<li><strong>Arc and Safari:</strong> we tested the import from these two with sample data only. Nothing changes in the other browser, and <strong>Undo Import</strong> takes it out again.</li>
<li><strong>Groups:</strong> tab groups that Chrome or Edge saved and closed do not come along. Colors of tab groups do not come along. Tabs from Firefox containers arrive as ordinary tabs.</li>
<li><strong>Favorites:</strong> a profile has room for 12. The others become pinned tabs in a folder named Favorites.</li>
<li><strong>What macOS 27 may block:</strong> macOS 27 keeps other apps out of the data of browsers such as Chrome, Edge and Firefox. Shaar then shows what you can do: choose the folder, or allow Shaar in <strong>System Settings &gt; Privacy &amp; Security &gt; Files &amp; Folders</strong>. You can also choose a bookmarks file that you exported in the other browser.</li>
<li>Shaar does not include Google Widevine, so some protected audio and video may not play. It also cannot use passkeys from the Passwords app of macOS.</li>
<li>Private windows do not offer websites the camera, the microphone or screen sharing.</li>
</ul>
</li>
```

## Full real-window check scenario audit (`macos-26` and `xcode-27`)

All scenarios below are wired into `scripts/real_window/select_runs.py` (`SHARDS`, not in `ONLY_BY_NAME`) so a full release run (`release=true`) executes them on both `macos-26` and `xcode-27`:

| Target area | Scenario | Status on `origin/production` | Status on draft branch |
| --- | --- | --- | --- |
| DevTools folder rules (`#1597`) | `devtools_network_rules` | Not yet merged (on `test/engine-84-proofs`) | Added + sharded |
| DevTools Workspace & Overrides sheet (`#1597`) | `devtools_sources_folders` | Not yet merged (on `test/engine-84-proofs`) | Added + sharded |
| Hebrew RTL menus + LTR `<select>` (`#4668`) | `hebrew_menus` (+ `ltr-select.html`) | Not yet merged (on `test/combined-swift-proofs`) | Added + sharded |
| 60s persistent alert + 5s auto-dismiss (`#4663`) | `notifications_60s_proof` | Not yet merged (on `test/combined-swift-proofs`) | Added + sharded |
| Localhost pill & popover (`#4597`) | `localhost_error_pill` | Present (`panel_input` shard) | Present |
| Space departures (`#4659`) | `own_window_departures` | Present (`own_window_departures` shard; 3 rounds default) | Present (kept at 3 rounds, not 30-round soak) |
| Extension errors, subframe Read Aloud, DevTools new tab | `engine84_features` | Not yet merged (on `test/engine-84-proofs`) | Added + sharded |
| Agent focus isolation (`#4630`) + Dock / external link + localhost popup (`#4677`) | `agent_reopen_and_popup`, `agent_focus_isolation`, `agent_start`, `last_window_tabs`, `open_from_other_apps` | `agent_reopen_and_popup` on `test/combined-swift-proofs-2`; others present | Added + `agent_reopen_and_popup` shard (foreground `Login popup` + Case 4 localhost `postMessage`/`window.close()`) |
| 300-page window close | `close_window_time` | Present (`close_window_time` shard) | Present |
| First floating video | `own_fullscreen_window` | Present (`own_fullscreen_window` shard) | Present |
| Floating video control bar (`#4684`) | `floating_video_controls` (+ `floating-video.html`) | On PR `#4684` (`feat/floating-video-control-bar`) | Added + `floating_video_controls` shard |
| Teams sign-in cookie scope (`#4686` / `#4683`) | `meeting_cookie_scope` (+ `cookie-frame.html`) | On `test/meeting-comparison-4683` | Added + `meeting_cookie_scope` shard |

See [[Releasing]] and [[Real_Window_Tests]].
