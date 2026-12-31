# Media consent and fixture limits

Private windows deny camera and microphone access and cancel screen sharing ([[Private_Browsing]]).

Camera and microphone requests use native consent bound to the requesting origin, selected page, and profile. Every website permission sheet offers Not now, Block, and Allow (#4008). Not now dismisses the request temporarily without saving a block so the site can ask again later; Block persists a block for the profile and top-level origin on same-origin pages (and stops re-prompting in the session).

From ABI minor 27, `SHAAR_OP_MEDIA_PERMISSION_DECISION` carries an optional `decision` (`"allow"`, `"dismiss"`, or `"block"`) so Chromium permission prompts call `delegate->Dismiss(options)` on Not now, expiry, or stale requests, and `delegate->Deny(options)` only on Block. In a regular profile, choosing Allow for the camera or microphone on a same-origin page saves that choice as the site's setting for the profile and top-level origin (#3766), so Google Meet, Microsoft Teams and similar sites no longer ask again.

Before presenting a consent sheet in a regular window, `BrowserEngine` checks the saved site settings for the top-level page origin and profile (#4007): if any requested kind resolves to `block` (including a blocked global default), Shaar denies it without prompting; if the requesting frame matches the top-level page origin and every requested kind is saved as `allow` (and the request is still current and settings have not changed when the lookup completes), Shaar caches the approval in the session and resolves the request immediately with the saved device choice.

When the requesting frame's origin differs from the top-level page origin, Shaar never auto-approves from saved settings or session approvals and never persists the grant under either origin; it always asks again with visit-only wording. Changing or resetting site permissions while a page is open (via Site Controls, Settings, or Chromium's `settingsChanged` site-data event) clears the affected cached session approvals and blocks across all windows sharing that profile so subsequent requests immediately re-prompt or deny.

The consent sheet says that same-origin camera and microphone grants are saved per profile, while cross-origin embedded frames get visit-only wording. Within the session, Shaar also approves follow-up and already-queued same-origin requests for the same profile, origin and permission kind, which ended a repeated Allow prompt loop.

When a computer has more than one camera or microphone, the consent prompt shows a picker for each requested kind, and Site Controls lets the user change it later (#3885). The choice is saved per profile and site next to the saved Allow. A chosen device that is unplugged falls back to the system default, and the saved choice applies again once it is back. The app lists devices with AVFoundation and follows connects and disconnects.

The engine applies the choice from ABI minor 21; with an older engine the pickers stay hidden. Extension installation and media requests share one consent queue; unseen or stale requests cannot be granted. A toolbar indicator lists capturing tabs across spaces and returns to the owning tab. Switching spaces retains active calls. getDisplayMedia presents the Shaar screen-sharing picker when the engine sends a capture request bound to the requesting tab, origin, and frame.

A page title cannot open that picker. The request is accepted once the engine reports ABI minor 14. Choosing a source still needs that capture hook before a MediaStream is produced, and cancelling replies with no source.

While sharing a screen, Chromium's floating status bar (`NativeWidgetMacNSWindow`, borderless at `NSStatusWindowLevel`) is prevented from becoming key or main window in `ChromiumBridge` so typing and browser shortcuts remain with the browser window (#4024). navigator.share presents the Shaar share sheet when the engine sends a share request bound to the requesting tab, origin, and frame.

A page title cannot open that sheet. The reply symbol is optional, and a hidden window cancels instead of showing the system picker. File menu Share Page stays a separate path. Other website permission types are not implemented; unsupported permission requests are denied.

Media checks use Chromium fake camera/microphone devices and its simulated system-permission backend, restricted to marked disposable probe profiles. They verify separate-profile consent, temporary grants, denial, cancellation on context change, call continuity across space switches, and capture indicators.

They never request physical hardware or change real macOS permissions. `MediaDeviceChoiceProbe` checks the chosen device with two fake cameras and Chromium's two fake microphones once the engine reports ABI minor 21. These checks do not establish Google Meet compatibility or real camera/microphone, screen-sharing, or macOS privacy-prompt behavior.

On macOS, `AudioManagerMac::GetInputStreamParameters` previously opened an input `ScopedAudioUnit` in `GetInputDeviceChannels` during Blink's `GetAudioInputCapabilities` pre-check, which triggered the macOS microphone permission prompt before Shaar's site-consent sheet could appear (#4020). Patch `0191-shaar-mic-channels-without-audio-unit.patch` reads input channel counts from CoreAudio's `kAudioDevicePropertyStreamConfiguration` (`GetDeviceTotalChannelCount`) instead, so Shaar's sheet appears first and macOS asks only after the site is allowed.

## Questions from another Space

From ABI minor 33 the engine owns the lifetime of website questions, including location, notifications, access to apps on this Mac and local network access. Shaar keeps the question with the asking tab and profile, even when a different profile is in front. When a hidden tab closes, the app drops its route and lets Chromium end its own question with the document. Sending a dismissal during teardown could count toward automatic blocking. Camera and microphone requests retain their separate cancellation path. The real-window scenario is `space_questions`.

## Notifications

macOS asks whether Shaar may show notifications when the user allows the first website, in the sheet or in Site Controls (`MacNotifications.askPermission`). It asks only once, and has the last word: the page hears yes only after a yes of macOS, because macOS drops what a page shows before (`MacNotificationServiceUN::DoDisplayNotification` does not wait). macOS reports a refusal from the moment its question appears, also while nobody has answered (#4435). So the app looks for a yes for half a minute, whatever macOS says first. Then the page hears that nothing was decided, and can ask again. Site Controls saves its yes at once, also without macOS. Engines before ABI minor 33 start the notification service with the app, so macOS asked at the first start; from then on the service starts with the first notification.

The app and the engine have to use the same interface of macOS. Once an app has used `UNUserNotificationCenter`, macOS drops what it sends through the older `NSUserNotificationCenter`, also after a restart, and the page still hears that its notification was shown. Chromium 157 has no switch for this and uses the older one, so patch `0229` gives the notifications of the app to `MacNotificationServiceUN`. Notifications that stay until they are answered come from a helper program, which is another app for macOS. Patch `0231` switches that helper to the same API and requests its separate permission on the first alert. While the question is open, the helper keeps up to 32 alerts in memory. An update replaces an alert with the same profile and identifier. Closing an alert, a profile or all notifications removes the corresponding pending alerts. A grant releases the remaining alerts once. A denial or failure discards them.

The first-alert change requires a new engine with patch `0231`. The Engine 74 pin from #4553 predates this patch. Swift tests do not run the helper. Run `MacNotificationServiceUNTest` in the Chromium build and the `notifications` and `notifications_refused` real-window scenarios on fresh macOS 26 and 27 runners with the rebuilt engine.

The app suppresses the blocked notice while its own authorization request is pending, even if the website has stopped waiting. macOS can report an unanswered question from an earlier launch as denied. The app cannot distinguish that state from a refusal by reading the setting alone.

Related: [[Project_State]], [[Automatic_Picture_In_Picture]], [[Site_Control_Center]].
