# Window chrome layout

In a standard window, the sidebar toggle, navigation controls (back, forward and reload), address field, site controls and extensions share the transparent titlebar with the macOS window buttons. The page card starts immediately below this row.

The row matches the system titlebar height (32 points on current macOS), so its controls center on the traffic lights; a borderless window (previews, tests) gets a 34-point row above the content instead. `BrowserChromeLayout.chromePlacement` decides the placement: titlebar in a window, inside the page card in window full screen (no titlebar, sidebar toggle row as before), hidden in HTML full screen.

`TitlebarInsetsObserver` measures the traffic lights and reserves their side of the row physically, not by layout direction: Shaar keeps them on the left in Hebrew, so the row's trailing end clears them there. Empty row space is `WindowDragRegion`, which drags the window and follows the system double-click setting. Do not add an AppKit drag strip to the window frame: it would cover the row's controls. The engine host probe now checks that each titlebar drag region receives its own hit, and the traffic lights and page stay interactive.

`TitlebarChromeCaptureTests` renders sidebar shown/hidden, private and split windows, checks that the web content starts 40 points from the window top, and checks hit testing against the real traffic lights. It runs without the engine, so the split capture shows the layout controls but not the per-pane toolbars.

The address field and the pinned extensions share the room that the other controls leave. Pinned icons that do not fit are left out from the end; the Extensions button always stays and its list has every extension. A fixed-width icon row can overlap adjacent controls. `ExtensionToolbarLayoutTests` measures 3 to 60 pinned extensions in wide, narrow and Split View toolbars, in both directions. The icon row must retain `ExtensionManagerModel` until the engine replies. Shared references are weak.

The extension manager reads installed manifests and icon files in the background. Each refresh advances a generation counter so a late icon read cannot replace the results of a newer extension list.

Related: [[Browser_Architecture]], [[Hebrew_Localization]].
