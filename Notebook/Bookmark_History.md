# Profile-owned bookmarks and history

Bookmarks and history come from Chromium's databases of each profile. Spaces that share a profile share them; other profiles have their own. They are not copied into the session file.

## Bookmarks

Command-D adds or edits the current page. Bookmarks have folders, and can be edited, moved and deleted; deleting a folder deletes what is in it, and open tabs stay open. Command-T searches the bookmarks and the loaded history of the profile. Only HTTP(S) addresses can be opened from the Library; others can still be edited and deleted.

## History

Command-Y opens the history page, see [[History_Timeline]]. The history also appears in the Library, which loads 500 recent addresses and more on request, up to 5,000. Its search covers the whole history (`HistorySearch`). The kept time is a setting: 3 months, 1 year or forever.

Clear History in Settings deletes the whole history of the profile with one request, also what the Library does not list, and the closed tabs of the profile ([[Closed_Tab_Recovery]]). The list of downloads stays. Private windows save no history.

## Export and import of the bookmarks file

**Export Bookmarks…** in the Bookmarks menu and **Export…** in the Bookmarks window save the bookmarks of the current profile as the HTML file that browsers exchange. `BookmarkExportCommand` asks the engine for the bookmarks first, so a failure or an empty profile is told before the user chooses a place. `BookmarkFile` writes the text. The bookmarks bar is a folder with the usual mark, and the contents of "Other bookmarks" lie at the top level. Only HTTP(S) addresses are written; the others are counted in a message. The file is written beside its place and then moved there, so a failed save leaves the old file whole. Private windows do not offer the command.

The save panel has the check box **Include Favorites and pinned tabs**, switched on, when the profile has any. They follow the bookmarks in the folders "Favorites" and "Pinned tabs", with a folder for each Space. A pinned tab is written with the address it was pinned with, and with the name the user gave it, if any. An import brings them back as bookmarks, not as pinned tabs.

`BrowserImport` reads the same file. A folder is an entry of its own, so empty folders arrive and two folders with the same name stay two. Dates of bookmarks and folders come along (`ADD_DATE`, in seconds). The bookmarks bar arrives as a folder inside "Other bookmarks". A name of more than 4,096 bytes is shortened, because the engine refuses it and would stop the import there.

The engine lists up to 100,000 entries in a response of up to 32 MiB. It copies the model in order and encodes the snapshot on a worker. A larger collection produces an explicit size error. The bridge decodes JSON off the main thread and the Library validates and indexes the tree before publishing it. A single change still has a 1 MiB request limit.

Unit tests cover the round trip with nested, empty and equally named folders, Hebrew, emoji, quotes, HTML signs, long names, dates and 20,000 bookmarks, and each message of the command. They apply the additions to a model of the engine and answer the save panel themselves. The window scenario `save_and_open` does the round trip with the shipping app: it imports a file with dates, an empty folder and two folders of one name, exports it through the real save panel, imports the result into a second profile and exports it there. See [[Real_Window_Tests]].

Related: [[Profile_Space_Isolation]], [[Browser_Import_Fidelity]].
