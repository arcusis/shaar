# Window chrome layout

A normal window has one chrome row: the page toolbar (sidebar toggle, back/forward/reload, address field, site controls, extensions) shares the transparent titlebar with the traffic lights, and the page card starts right below it (#3883). The row matches the system titlebar height (32 points on current macOS), so its controls center on the traffic lights; a borderless window (previews, tests) gets a 34-point row above the content instead. `BrowserChromeLayout.chromePlacement` decides the placement: titlebar in a window, inside the page card in window full screen (no titlebar, sidebar toggle row as before), hidden in HTML full screen.

`TitlebarInsetsObserver` measures the traffic lights and reserves their side of the row physically, not by layout direction: Shaar keeps them on the left in Hebrew, so the row's trailing end clears them there. Empty row space is `WindowDragRegion`, which drags the window and follows the system double-click setting. The former AppKit drag strip in the window frame is gone; it would have covered the row's controls. The engine host probe now checks that each titlebar drag region receives its own hit, and the traffic lights and page stay interactive.

Measured in a titled offscreen window at 1200x780: the web content frame starts 40 points from the window top instead of 75, a gain of 35 points (the full toolbar row and its divider). `TitlebarChromeCaptureTests` renders sidebar shown/hidden, private and split windows, checks that measurement, and checks hit testing against the real traffic lights. It runs without the engine, so the split capture shows the layout controls but not the per-pane toolbars.

Related: [[Browser_Architecture]], [[Hebrew_Localization]].
