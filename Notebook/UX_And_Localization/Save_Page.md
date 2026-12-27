# Save Page

File → Save Page As… (Control-Command-S) writes the selected page to a user-selected destination (#2994). Command-S toggles the sidebar ([[Keyboard_Commands]]), so the Chrome shortcut is not used. The app shows an `NSSavePanel` sheet with a Format pop-up: Web Page, Single File (MHTML, the default) or Web Page, HTML Only.

Both formats are one file, so the sandboxed App Store build can write them where the user chose. Chrome's "Web Page, Complete" also writes a sibling `_files` folder, which the sandbox does not grant, so it is not offered. The suggested name is the page title, cleaned like the print document title.

The engine side is `shaar_tab_save_page(tab, path, format, error)` in `shaar_windows_tabs_lifecycle.cc`. It accepts only the selected, live tab of its window and a path that `ValidSavePagePath` accepts (absolute, UTF-8, no NUL, no `..`, no trailing separator, at most 1023 bytes), checks `WebContents::IsSavable()`, then calls `WebContents::SavePage`, which runs Chromium's save-page job without its own file dialog.

`ToSavePageType` maps the two ABI formats and rejects anything else; both helpers are declared in `shaar_windows_tabs.h` and covered by gtests in `shaar_windows_tabs_handlers_unittest.cc`. The bridge loads the symbol as optional (`abi-optional-symbols.json`); with an engine that lacks it the menu item stays disabled. The item is also disabled for non-web, non-file pages, while the launcher is open, and while any sheet is attached to the window (including the save panel itself).

Private windows offer Save Page As and Print too, in the File menu, by shortcut and, for Print, in the page's context menu. `printPrivateTabID` and `savePagePrivateTabID` find the selected tab of the private window and share the checks with the regular commands. The file goes only where the user chose. Nothing is added to the profile's history, downloads list or recent items: in the engine source a private session has no download history, the app lists downloads of regular profiles only, and it never registers recent documents.

The layer gtests (`SavePage*` in `shaar_windows_tabs_handlers_unittest.cc`) run in `shaar_layer_unittests`. `Tests/ShaarEngineSourceBuildTests/test_save_page_menu_command.py` and `Tests/BrowserAppTests/SavePageCommandTests.swift` check the wiring, strings and panel setup, and `PrivatePageOutputTests` the private window. `abi-optional-symbols.json` names the first engine version with the symbol.

`scripts/test-save-page.py` (registry runner `save-page`, flag `--probe-save-page`, `SavePageProbe.swift`) proves a saved file with the verification bundle, in English and Hebrew. One hidden launch checks the File menu item, its Control-Command-S shortcut, its enabled state and its localized title; saves the loopback page as HTML Only and as Single File through `runtime.savePage`, at the path the panel would return; checks the HTML file holds the page and no MHTML, the MHTML file holds the page and its stylesheet; and checks each file is a finished item in the Download Library.

It writes `file-menu.png` (a drawing of the installed File menu), `save-format.png` (the Format choices) and `download-library.png` (the real `LibraryDownloadsView`). The system save panel needs a visible window, so the probe does not click through it.

Not covered by a test with a real engine: saving and printing from a private window, and the sandboxed App Store build.

Related: [[Engine_Layer]], [[Download_Library]], [[Keyboard_Commands]].
