# Save Page

File > Save Page As… (Control-Command-S) saves the selected tab's page to a file the user picks (#2994). Command-S stays with the sidebar ([[Keyboard_Commands]]), so the Chrome shortcut is not used. The app shows an `NSSavePanel` sheet with a Format pop-up: Web Page, Single File (MHTML, the default) or Web Page, HTML Only. Both formats are one file, so the sandboxed App Store build can write them where the user chose. Chrome's "Web Page, Complete" also writes a sibling `_files` folder, which the sandbox does not grant, so it is not offered. The suggested name is the page title, cleaned like the print document title.

The engine side is `shaar_tab_save_page(tab, path, format, error)` in `shaar_windows_tabs_lifecycle.cc`. It accepts only the selected, live tab of its window and an absolute UTF-8 path without `..`, checks `WebContents::IsSavable()`, then calls `WebContents::SavePage`, which runs Chromium's save-page job without its own file dialog. The job is a download item, so it shows in the Download Library. The bridge loads the symbol as optional (`abi-optional-symbols.json`); with an engine that lacks it the menu item stays disabled. The item is also disabled for non-web, non-file pages, while the launcher is open, and in private windows (like Print).

Status: the layer change is in the repository but no published engine contains it yet. Engine 63 and earlier have no `shaar_tab_save_page`, so the command is disabled until an engine built from this layer is pinned. `Tests/ShaarEngineSourceBuildTests/test_save_page_menu_command.py` and `Tests/BrowserAppTests/SavePageCommandTests.swift` check the wiring, strings and panel setup; they do not prove a saved file.

Related: [[Engine_Module_windows-tabs]], [[Download_Library]], [[Keyboard_Commands]].
