# Launch experience

At every app start, Shaar plays a short vector animation of the Gateway opening (שער, "gateway") before it shows the browser windows. `LaunchExperience` (`Sources/ArcusisBrowser/LaunchExperience.swift`) owns it. The design changed during 0.3.0: #3761 first extended it and deferred the workspace reveal, and #3765 rebuilt it as one full-screen vector window with 60 frames per second pacing.

## Behavior

- **One window.** `showGatewaySplash()` opens a single borderless, transparent, floating window that covers the main screen below the menu bar. The scene (`GatewayLaunchStageView`) is a SwiftUI `Canvas` driven by a 60 fps `TimelineView`. An earlier version split a backdrop and a stage into separate windows.
- **Deferred reveal.** `NativeBrowserHost` registers the restore or first-run-setup step with `LaunchExperience.shared.deferReveal(_:)`. The step runs when the Gateway opens, and runs at once when no animation is showing. Several deferred actions run in registration order. The workspace windows therefore appear as the Gateway opens instead of before the animation (#3761). When an external link starts Shaar (or arrives during the Gateway animation or first-run setup), its Mini window loads immediately without ordering front early; once the workspace reveals (and after first-run setup closes), restored browser windows order behind the Mini window so the requested page stays in front and key (#4031).
- **Timing.** A normal run reveals the workspace after about 8.6 seconds and then fades out over 0.85 seconds. With macOS Reduce Motion the animation is not time-driven: it renders a settled frame, reveals after 2 seconds and fades out in 0.3 seconds.
- **Skip.** Clicking the animation reveals the workspace and fades out in 0.42 seconds. `dismissImmediately()` removes it with no fade, and it flushes any pending reveal first. A tab switch or a menu shortcut that needs a browser window does the same as a click and then runs in the revealed window (#4083). Close Tab and Close Window do not, because their target is still hidden. Nothing is revealed while another app is active or before first-run setup finishes.
- **Sound.** A short ambient sound plays with the animation. Four bundled tracks in `Resources/Audio` rotate in order, and the next index is stored in user defaults (`launchSoundRotationIndex`). The user default `launchSoundEnabled` turns the sound off; it is on when unset. The sound fades out with the animation.
- **Click handling.** Once the reveal has run, the animation window ignores mouse events, so it cannot swallow the first click on the revealed browser window (#3765).

## Verification

`LaunchExperienceTests` checks the arch shape, renders `GatewayLaunchStageView` offscreen at several time offsets and in Reduce Motion (set `SHAAR_DUMP_LAUNCH_FRAMES` to a folder to save the frames), and checks that present and dismiss respect the sound preference and run deferred reveals. `LaunchLinkWindowOrderTests` checks offscreen window ordering when external links start Shaar, arrive during the launch reveal, or arrive on first run. They do not measure real display pacing or audio output.

Related: [[Native_Window_Ownership]], [[Managed_Workspace_Persistence]], [[Shaar_0.3_Releases]].
