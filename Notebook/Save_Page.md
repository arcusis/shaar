# Save Page

File > Save Page As… (Control-Command-S) saves the selected tab's page to a file the user picks (#2994). Command-S stays with the sidebar ([[Keyboard_Commands]]), so the Chrome shortcut is not used. The app shows an `NSSavePanel` sheet with a Format pop-up: Web Page, Single File (MHTML, the default) or Web Page, HTML Only. Both formats are one file, so the sandboxed App Store build can write them where the user chose. Chrome's "Web Page, Complete" also writes a sibling `_files` folder, which the sandbox does not grant, so it is not offered. The suggested name is the page title, cleaned like the print document title.

The engine side is `shaar_tab_save_page(tab, path, format, error)` in `shaar_windows_tabs_lifecycle.cc`. It accepts only the selected, live tab of its window and a path that `ValidSavePagePath` accepts (absolute, UTF-8, no NUL, no `..`, no trailing separator, at most 1023 bytes), checks `WebContents::IsSavable()`, then calls `WebContents::SavePage`, which runs Chromium's save-page job without its own file dialog. `ToSavePageType` maps the two ABI formats and rejects anything else; both helpers are declared in `shaar_windows_tabs.h` and covered by gtests in `shaar_windows_tabs_handlers_unittest.cc`. The bridge loads the symbol as optional (`abi-optional-symbols.json`); with an engine that lacks it the menu item stays disabled. The item is also disabled for non-web, non-file pages, while the launcher is open, while any sheet is attached to the window (including the save panel itself), and in private windows (like Print).

Status: the layer change is in the repository but no published engine contains it yet. Engine 63 and earlier have no `shaar_tab_save_page`, so the command is disabled until an engine built from this layer is pinned. The layer sources and gtests were syntax-checked with the engine compiler flags, but not linked or run. `Tests/ShaarEngineSourceBuildTests/test_save_page_menu_command.py` and `Tests/BrowserAppTests/SavePageCommandTests.swift` check the wiring, strings and panel setup; they do not prove a saved file.

Unverified until a built engine runs it (probe on the mini under the App Store entitlements, both formats):

- that the file lands at the chosen path. HTML Only goes through Chromium's temporary file and a rename, which the sandbox may refuse outside the user-selected file.
- that Chromium reports the job as a download item, so it shows in the Download Library.
- that the Chromium 157 calls behave as read from source.

Landing order: the layer edits overlap the engine 64 pin (#3921) and ABI 1.22 (#3916) in `shaar_engine.h` and `source-build.json`. Land those first, rebase, recompute the layer hashes, and set the `abi-optional-symbols.json` minimum to the first engine release that contains `shaar_tab_save_page`.

Related: [[Engine_Module_windows-tabs]], [[Download_Library]], [[Keyboard_Commands]].
