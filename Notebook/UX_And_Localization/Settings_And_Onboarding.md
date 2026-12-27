# Settings and first launch

[NativeBrowserHost](../../Sources/ArcusisBrowser/NativeBrowserHost.swift) presents `FirstRunSetupWindow` before revealing browser windows when a first-run marker and a workspace context are available. Closing setup resumes the reveal. An agent-initiated background launch defers setup to the next user launch.

Settings can create or rename Profiles without opening a browser window. Changing the Profile selected in Settings leaves existing window sessions intact. A private window supplies no Profile to Settings. Opening a Space from Settings can create a workspace window when none exists.

Check first launch, external links during setup and reopen with no browser windows. Verify that the intended window receives focus and that Profile edits survive restart.

See [[Launch_Experience]], [[Profile_Space_Isolation]], [[Private_Browsing]] and [[First_Run_Setup]] for developer checkout setup.
