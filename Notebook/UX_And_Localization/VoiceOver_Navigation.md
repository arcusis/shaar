# VoiceOver navigation

Each Split View pane exposes a native selection button. Close and Unsplit are separate accessibility actions. Browser and Mini window controls follow reading order. Tab playback state, folder disclosure and history visit times are accessibility values so state changes preserve the control’s identity.

## Verification

[SidebarVoiceOverAccessibilityTests](../../Tests/BrowserAppTests/SidebarVoiceOverAccessibilityTests.swift) inspects the offscreen accessibility tree and invokes the actions. Check both English and Hebrew labels, tab counts and reading order. Actual speech, focus transitions and keyboard interaction require a VoiceOver session.

The `agent_organize` scenario accepts the earlier combined folder label and the newer label with a separate disclosure value. Both representations must distinguish expanded from collapsed folders.

See [[Sidebar_Tab_Organization]], [[Hebrew_Localization]] and [[Keyboard_Commands]].
