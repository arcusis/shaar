# Picture-in-picture controls

Merged in [PR #329](https://github.com/arcusis/shaar/pull/329).

The pinned engine replaces Chromium's overlay with its own (`chrome/browser/ardia/pip/ac_pip_window.cc` upstream), which shows only close, back to tab, play/pause and a progress bar and hides Chromium's skip, minimize and track buttons unconditionally. Registering Media Session `seekbackward`/`seekforward` handlers cannot bring them back, and changing the overlay means a source build of the engine. So Chromium keeps drawing and playing the video while Shaar places a transparent, non-activating child panel over its window (`PictureInPictureControls`). Chromium's window is found as the visible frameless views window that floats on every Space, and only while the engine reports a video (not document) picture-in-picture for an owned tab.

The panel shows Back to Tab, Minimize and Close in the top corners and Skip Back 10 s, Play/Pause and Skip Forward 10 s in the middle while the pointer is over it. It covers the whole video, so the engine's own buttons never appear. Dragging the interior moves the video window and dragging its border resizes it with the video's shape kept, within Chromium's minimum and maximum size. Minimize tucks the window to the nearer screen side, leaving a 28 pt strip that restores it; playback continues. Close and Back to Tab first restore a tucked window so Chromium remembers a visible place. Close exits picture-in-picture and the video keeps playing in its tab, as the engine's own close does; Back to Tab also selects the tab.

Play/pause and skipping act on `document.pictureInPictureElement` itself through the page script, not the page's Media Session handlers, which may drive another element or ignore seek offsets. Skipping is hidden while the video's duration is infinite (live) and until the page reports the video. The page reports the window's video (playing, live) with its media state; the bridge merges it from whichever frame has it.

The engine fixture runs with `ARDIA_BACKGROUND=picture-in-picture`, which makes Chromium's overlay transparent and click-through, and checks that leaving the playing fixture tab or its Space opens the window, returning closes it, and a site turned off stays in its tab. The controls follow the window's transparency, so they stay invisible too. The fixture presses each control: play/pause, minimize and restore, Back to Tab and the hidden skip buttons on the live canvas stream; skip back and forward (exact 10 s with the clip paused) and close on a 40 s seekable WebM clip; and it drags the interior and a corner with synthetic pointer events.

## Above another app's fullscreen window

macOS admits a window of a regular app to another app's fullscreen Space only when the window is non-activating and has the auxiliary behavior. Chromium's video window joins every ordinary Space but is an activating window, so only Shaar's transparent controls reached the fullscreen Space and the video was not visible there. Before it adds the controls, `ARCShowVideoWindowOverFullscreenApps` makes the video window non-activating and then auxiliary. The order matters: AppKit checks the window when its behavior changes. Clicks land on the controls, which never activated Shaar, and Back to Tab activates it explicitly in `showRequestedTab`.

A private window has no Shaar controls, so the bridge does the same when the engine reports `pip_changed` for a private tab. Chromium has shown the window by then. Its own Back to Tab asks for the tab with `activationRequested`, and `onPrivateTabActivationRequest` activates Shaar; this needs an engine that sends the event for a floating video. The click no longer activates Shaar, so a browser shortcut typed in the video also brings its browser window forward with `bringForward`.

Picture-in-picture documents are not changed and stay behind on the ordinary Spaces. They take typing and browser shortcuts, and the click that gives them the keyboard also has to activate Shaar.

## Clear of the Dock

Chromium places the video by the screen area it knows when the video opens. It learns a new area only from `NSApplication.didChangeScreenParametersNotification`. When Shaar leaves fullscreen for another app, the video can open before that, by the area of the whole screen, and the Dock then covers its lower part. The controls move the video into the visible area when they attach, when the active Space changes and when the screen area changes. They leave it alone while it is tucked away or dragged, and for good once the user has moved or resized it.

Private windows retain the engine overlay without Shaar controls. Page-opened video PiP receives Shaar controls too; document PiP does not. `PictureInPictureControlsTests` render control states offscreen; synthetic events and real button target actions in the engine probe test attachment, movement, resizing, seeking and teardown without moving the physical pointer. These do not prove physical input behavior. The PR separately reports a temporary headless YouTube seek check; it is not part of the retained loopback fixture.

Related: [[Automatic_Picture_In_Picture]], [[Media_Playback]], [[Engine_Source_Build]].
