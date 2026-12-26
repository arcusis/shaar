# Launch and setup

A start shows the browser windows at once. Nothing comes before them: no picture, no sound and no wait. Only on the first start a setup window comes first.

## A start

- `runtime.onReady` calls `NativeBrowserHost.restore()`, which attaches every saved window, opens what other apps asked for, and then shows the windows through `revealWindows`. Tests replace that closure and hold the windows back.
- A link that starts Shaar opens its Mini window before the browser windows show. They come behind it, so the requested page is in front and has the keyboard (#4031). The same holds for a link that arrives during setup.
- A start for an AI agent (`BackgroundStart`) shows every window behind the other programs and leaves setup to the next start by the user.
- Until 0.3.6 an animation with a sound covered the screen for up to nine seconds. It is gone with its four sound files, because nobody could turn it off and it held up every start.

## Setup

`FirstRunSetupModel` holds the choices, `FirstRunSetupView` shows them, and `FirstRunSetupWindow` ends them. There are four steps, and each can be skipped:

1. **Welcome**, with how to install Shaar when it runs from the disk image or from Downloads.
2. **Import from another browser**, the same import as in the File menu; see [[Browser_Import_Fidelity]]. Without an engine that can import there is no such step.
3. **Make it yours**: name, icon and color of the first profile and of the Space that comes with it, the appearance, and the default browser. Without a name the old one stays, and the icon and the color count all the same.
4. **Tools for builders**: local development mode, and AI control ([[AI_Control]]), which stays off until the user turns it on. Shaar looks for AI programs only after that, because it reads their settings files. The App Store version has no AI control.

- The marker `first-run-pending` in the data folder says that setup is due. Skip Setup, Start Browsing, the close button and Command-W all delete it and keep what was chosen. From the disk image it stays, because setup goes on once Shaar is in Applications. It also stays when the user quits Shaar.
- A marker that cannot be deleted is logged and never holds the window open.
- The window moves at its top part only (`OnboardingFrame`). Everywhere else a click belongs to the controls, also the click that brings the window forward (#4082).
- Reduce Motion removes the fade between the steps. VoiceOver starts to read at the title of each step.

## After setup

A new user has one Space with one profile (`BrowserSession.newUser`). The window shows it, or the first imported Space. A Space without a page shows `SpaceStartSurface`: its name and a button that opens the launcher. As long as nothing was opened, saved or imported in any Space, it also offers the import and a new Space.

## New Profile

`ProfileOnboardingView` uses the same frame for two steps: name, color and icon, then an account if the user wants one. A sign-in needs the engine storage of the profile before the profile is saved. `UnsavedProfileData` notes the profile before its first page opens. Cancel deletes its data in the engine, its folder and its WebKit store. After a crash or a quit in between, the next start finds the note and deletes the data then.

## Verification

`LaunchLinkWindowOrderTests` checks the order of the windows, `FirstRunSetupTests` the steps, the marker and the first click, `UnsavedProfileDataTests` what Cancel deletes. `FirstRunVisualTests`, `BrowserImportViewTests` and `SpaceStartSurfaceTests` draw every step offscreen. With `SHAAR_SETUP_CAPTURE` or `SHAAR_IMPORT_CAPTURE` the pictures stay in that folder. In a real window, `launch_shortcuts` looks and listens for anything before the browser window, and `setup_clicks` uses setup with the mouse ([[Real_Window_Tests]]).

Related: [[Native_Window_Ownership]], [[Managed_Workspace_Persistence]].
