# Release 0.3.8 build 16 preparation (draft)

Draft release notes and full real-window scenario checklist for the 0.3.8 release run on both `macos-26` and `xcode-27`.

## Draft release notes (`release.sh --notes` HTML)

```html
<li><strong>Before you update</strong>
<ul>
<li>If you use an agent, reconnect it once after this update.</li>
<li>Updating from Shaar 0.3.3 or earlier? Save your work first. If Shaar stays open with empty menus after <strong>Install and Relaunch</strong>, press Option-Command-Escape, select Shaar and choose <strong>Force Quit</strong>. Unsaved text will be lost. The update then finishes and Shaar opens again.</li>
</ul>
</li>
<li><strong>Floating video</strong>
<ul>
<li>Drag the timeline or skip ten seconds in either direction. Live video hides these controls. When a site offers them, you can also choose the previous or next track.</li>
<li>Enlarge the player and return to its previous size, minimize it or return to the tab.</li>
<li>When you leave full screen, the video keeps playing as it returns to the browser window.</li>
<li>On supported calls, use the microphone, camera and hang-up buttons in the floating window.</li>
</ul>
</li>
<li><strong>Works with the next version of Zerm</strong>
<ul>
<li><strong>Read Aloud with Zerm.</strong> Right-click selected text on a page, including inside embedded frames, and choose <strong>Read Aloud with Zerm</strong>.</li>
<li>While you dictate, Shaar lowers the sound of your tabs, in private windows too, and brings it back afterwards.</li>
<li><strong>Direct local link with Zerm.</strong> Connect Zerm directly to Shaar on your Mac.</li>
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
</ul>
</li>
<li><strong>Connected agents</strong>
<ul>
<li>Background agents can open tabs without switching the tab you are reading.</li>
</ul>
</li>
<li><strong>Windows, Settings and Hebrew menus</strong>
<ul>
<li>A page stays active while its window goes full screen.</li>
<li>Text you type right after Command-T or Command-F arrives even on a busy Mac.</li>
<li><strong>Floating Find bar.</strong> Press Command-F to search a page. Find stays open and keeps your text when the page changes its address without loading a new document.</li>
<li><strong>Arrow-key navigation in Settings on macOS 27.</strong> Move through the Settings sidebar with the Up and Down arrow keys. Settings also keeps focus after installing an extension, keeps scrollbars clear of profile buttons, and renders selected profile text clearly.</li>
<li><strong>Hebrew right-to-left menus.</strong> In Hebrew, Shaar’s sidebar and page right-click menus lay out from right to left while keeping web page dropdown lists in the page’s own direction.</li>
<li>Shaar now allows the sign-in cookies that Microsoft Teams needs, only on Teams pages and not in private windows.</li>
<li>Shaar gives the keyboard back to other apps after you leave a password field.</li>
<li>Closing a window with hundreds of tabs is faster.</li>
<li>Website alerts that need your attention stay on screen until you click or dismiss them.</li>
<li>Fixed a problem that could make macOS 27 ask for access to your local network when Shaar reopened your tabs after an update.</li>
<li>Bookmark search results stay visible while you type.</li>
<li>Shaar remembers tabs when you reopen the last regular window you closed.</li>
<li><strong>Consistent menu icons and VoiceOver improvements.</strong> Menus use consistent icons throughout Shaar, and VoiceOver reads the Add Extensions and media menus on macOS 27.</li>
</ul>
</li>
<li>Shaar now uses Chromium 159.</li>
<li><strong>Known limits</strong>
<ul>
<li>Office, iWork and CSV previews do not support text search or copying. Code previews use plain text.</li>
<li><strong>Website notifications.</strong> If you allow notifications for a website and nothing happens, click the clock in the menu bar, find “Shaar” Notifications there, and choose Options &gt; Allow. Then allow the website again.</li>
<li><strong>Import.</strong> Passwords, cookies, payment cards and extensions do not come along. You sign in to your websites again.</li>
<li><strong>A very long history takes time.</strong> Most histories are there within a minute or two. A very long one, with 100,000 visits, can take 20 minutes or more. You can browse meanwhile, but do not quit Shaar until the import is done.</li>
<li><strong>Arc and Safari.</strong> We tested the import from these two with sample data only. Nothing changes in the other browser, and <strong>Undo Import</strong> takes it out again.</li>
<li><strong>Groups.</strong> Tab groups that Chrome or Edge saved and closed do not come along. Colors of tab groups do not come along. Tabs from Firefox containers arrive as ordinary tabs.</li>
<li><strong>Favorites.</strong> A profile has room for 12. The others become pinned tabs in a folder named Favorites.</li>
<li><strong>Browser data on macOS 27.</strong> macOS 27 keeps other apps out of the data of browsers such as Chrome, Edge and Firefox. When prompted, choose the folder or allow Shaar in <strong>System Settings &gt; Privacy &amp; Security &gt; Files &amp; Folders</strong>. You can also choose a bookmarks file that you exported in the other browser.</li>
<li>Shaar does not include Google Widevine, so some protected audio and video may not play. It also cannot use passkeys from the Passwords app of macOS.</li>
<li>Private windows do not offer websites the camera, the microphone or screen sharing.</li>
</ul>
</li>
```

## Full real-window check scenario audit (`macos-26` and `xcode-27`)

Run the full suite once per runner with both builds and `release=true`. For the upload gate, use the successful macOS 26 run on the release commit on production. Review macOS 27 separately on the same commit.

| Target area | Scenario |
| --- | --- |
| DevTools folder rules (`#1597`) | `devtools_network_rules` |
| DevTools Workspace & Overrides sheet (`#1597`) | `devtools_sources_folders` |
| Hebrew RTL menus + LTR `<select>` (`#4668`) | `hebrew_menus` (+ `ltr-select.html`) |
| 60s persistent alert and normal banner dismissal (`#4663`) | `notifications_60s_proof` |
| Localhost pill & popover (`#4597`) | `localhost_error_pill` |
| Space departures (`#4659`) | `own_window_departures` |
| Extension errors, subframe Read Aloud, DevTools new tab | `engine84_features` |
| Agent focus isolation (`#4630`) + Dock / external link + localhost popup (`#4677`) | `agent_reopen_and_popup`, `agent_focus_isolation`, `agent_start`, `last_window_tabs`, `open_from_other_apps` |
| 300-page window close | `close_window_time` |
| Find after a page changes its own address, and after a reload (`#4696`) | `find_history_state` (+ `find-state.html`) |
| First floating video | `own_fullscreen_window` |
| Floating video control bar (`#4684`) | `floating_video_controls` (+ `floating-video.html`) |
| Teams sign-in cookie scope (`#4686` / `#4683`) | `meeting_cookie_scope` (+ `cookie-frame.html`) |

See [[Releasing]] and [[Real_Window_Tests]].
