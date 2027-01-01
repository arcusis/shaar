// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "../../ChromiumBridge/include/ChromiumBridge.h"
#import "../../ChromiumBridge/ChromiumHttpsOnly.h"
#import "../../ChromiumBridge/ChromiumLocalState.h"
#import "../../ChromiumBridge/ChromiumShaarActivation.h"
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs the same Local State merge as browser startup on a disposable directory.
FOUNDATION_EXPORT BOOL ARCProbePrepareLaunchLocalState(NSURL *directory);

@interface ARCShaarRuntime (FrameworkDevToolsVerification)
/// Returns native component registration state only in SHAAR_ENGINE_TESTING mode.
- (void)probeFrameworkDevToolsForProfileID:(NSString *)profileID
    completion:(void (^)(NSDictionary<NSString *, id> * _Nullable, NSError * _Nullable))completion;
@end

// Verification interface for the ShaarVerification harness, imported from Swift as
// `ChromiumBridgeVerification`. The app never imports it. Each entry point does nothing
// unless the runtime started in testing mode with an owned, marked disposable probe root.

/// Test-only sanitizer for external-app audit fixtures; returns fixed primitive fields only.
FOUNDATION_EXPORT NSDictionary * _Nullable ARCProbeExternalAppLaunchAuditForTesting(
  NSString *url, NSArray *launches, NSURL *root, BOOL enabled);

/// Turns off Chromium background mode in the Local State of `userDataDirectory`; YES when it is off.
/// The runtime applies it before every launch. Exposed so tests can exercise the edit directly.
/// Verification callback transition: a pending/rejected dialog must retain its CDP hold.
FOUNDATION_EXPORT void ARCCompletePrivateQuitDialogCancellation(
  BOOL ownerCurrent, NSString * _Nullable dialogError, void (^releaseHold)(void), void (^reject)(void));

/// The pinned engine rejects a command id it does not know with this phrase.
FOUNDATION_EXPORT BOOL ARCProbeDevToolsCommandIsUnknown(NSString * _Nullable message);
/// The quit hold may run only against an http loopback document.
FOUNDATION_EXPORT BOOL ARCProbeLoopbackDocumentURL(NSString * _Nullable href);
/// Suppress only host activation events that match the host's latest target.
FOUNDATION_EXPORT BOOL ARCProbeShouldIgnoreHostTabActivationForTesting(
  NSString * _Nullable source, NSString * _Nullable tabID,
  NSString * _Nullable hostTargetTabID);
/// Exposes private runtime state dictionaries to verification and unit tests.
FOUNDATION_EXPORT NSMutableDictionary *ARCProbePrivateShaarStateForTesting(
  ARCShaarRuntime *runtime);
/// The JSON object an engine reply payload decodes to; nil for an empty, malformed or
/// non-object payload, which bridge callers report as a failure.
FOUNDATION_EXPORT NSDictionary * _Nullable ARCProbeShaarPayloadObjectForTesting(NSData *payload);
/// Names the dialog outcome recorded on private probe contexts.
FOUNDATION_EXPORT NSString *ARCProbePrivateQuitDialogResult(
  BOOL ownerCurrent, NSString * _Nullable dialogError);
/// A prepared native hold must be released when Swift will not own it.
/// A refused prepare never armed a hold. A dead runtime is left alone.
FOUNDATION_EXPORT BOOL ARCProbeNativePrepareShouldReleaseHold(
  BOOL runtimeAlive, BOOL replyFailed, BOOL prepared, BOOL stillEligible,
  BOOL existingOwnerIsForeign);
/// Native audit is visible only while the current Swift owner is the native hold.
FOUNDATION_EXPORT BOOL ARCProbeNativeHoldAuditVisible(
  BOOL ownerCurrent, BOOL nativeHold);
/// A canceled quit may still own the disposable probe hold; release it only for its live owner.
FOUNDATION_EXPORT BOOL ARCProbeShouldReleaseCanceledQuitHold(
  BOOL runtimeQuitting, BOOL ownerCurrent);
/// Drives the hidden-window visibility holds without an engine or a shown window.
FOUNDATION_EXPORT NSInteger ARCProbeVisibilityHoldsForTesting(void);
FOUNDATION_EXPORT void ARCProbeSetVisibilityHoldForTesting(NSWindow *window, BOOL visible);
FOUNDATION_EXPORT void ARCProbeShowHeldWindowAgainForTesting(NSWindow *window);
/// Trusted clicks are limited to authored fixture element ids.
FOUNDATION_EXPORT BOOL ARCProbeTrustedClickElementAllowed(NSString * _Nullable elementID);
/// Trusted wheel input is limited to the authored infinite-scroll fixture.
FOUNDATION_EXPORT BOOL ARCProbeTrustedScrollElementAllowed(NSString * _Nullable elementID);
/// Trusted typing is restricted to fixed fields in the hidden save-prompt fixture.
FOUNDATION_EXPORT BOOL ARCProbeTrustedTextFieldAllowed(NSString * _Nullable elementID);

@interface ARCShaarRuntime (TrustedProbeClick)
/// Trusted click on an authored fixture element. Requires testing mode and a hidden window.
- (void)submitTrustedProbeClickInTabID:(NSString *)tabID elementID:(NSString *)elementID
                            completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL))completion NS_SWIFT_UI_ACTOR;
@end

@interface ARCShaarRuntime (TrustedProbeScroll)
/// Trusted wheel scroll over an authored fixture element. Requires testing mode and hidden windows.
- (void)submitTrustedProbeScrollInTabID:(NSString *)tabID elementID:(NSString *)elementID
                            completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL))completion NS_SWIFT_UI_ACTOR;
@end

@interface ARCShaarRuntime (TrustedProbeText)
/// Focuses an authored hidden-probe input and commits text through Chromium's IME path.
- (void)submitTrustedProbeTextInTabID:(NSString *)tabID
                            elementID:(NSString *)elementID
                                 text:(NSString *)text
                           completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL))completion
    NS_SWIFT_UI_ACTOR;
@end

@interface ARCShaarRuntime (DeviceChooserProbe)
/// Runs an authored probe expression and returns its settled promise through the native DevTools callback.
- (void)evaluateDeviceChooserProbeInTabID:(NSString *)tabID
                               expression:(NSString *)expression
                               completion:(void (NS_SWIFT_UI_ACTOR ^)(NSString * _Nullable))completion
    NS_SWIFT_UI_ACTOR;
@end

/// The bridge's fail-safe for a quit that stalls, with a clock that the test moves by hand.
@interface ARCQuitFailSafeProbe : NSObject
@property(nonatomic, readonly) NSUInteger endCount;
- (instancetype)initWithPages:(NSUInteger)pages;
- (void)quit;
- (void)askToLeave:(NSString *)question;
- (void)answer:(NSString *)question leave:(BOOL)leave;
/// The question was answered without the app, for example by an agent.
- (void)dismiss:(NSString *)question;
/// Ends the page that asks, or the next one.
- (void)endTab;
- (void)cancelQuit;
- (void)passSeconds:(NSTimeInterval)seconds;
@end

@interface ARCShaarRuntime (UnroutedCaptureProbe)
/// Whether the loaded engine cancels a screen-sharing request by prompt ID (ABI minor 22).
@property(nonatomic, readonly) BOOL probeUnroutedCaptureCancelSupported;
/// Delivers a screen-sharing request event for a tab this runtime does not know, as the engine
/// would. Requires testing mode and an owned disposable probe root; returns NO otherwise.
- (BOOL)probeDeliverUnroutedCaptureRequestID:(NSString *)promptID profileID:(NSString *)profileID
    NS_SWIFT_UI_ACTOR;
@end

/// Decode a bounded PNG returned by Page.captureScreenshot; reject missing or malformed evidence.
FOUNDATION_EXPORT NSData * _Nullable ARCProbePNGFromDevToolsResult(NSDictionary * _Nullable result);
/// A popup id is the lowercase UUID the engine assigns to one extension host.
FOUNDATION_EXPORT BOOL ARCProbePopupIdentifier(NSString * _Nullable popupID);
/// Popup scripts stay short enough to send as one DevTools evaluate.
FOUNDATION_EXPORT BOOL ARCProbePopupExpression(NSString * _Nullable script);
/// JSON-encode a returnByValue evaluate result the same way tab evaluation does.
FOUNDATION_EXPORT NSString * _Nullable ARCProbeEvaluationJSON(NSDictionary * _Nullable result);

/// The shipped media reporter, for deterministic JavaScript event-order tests without an engine.
FOUNDATION_EXPORT NSString *ARCMediaSessionPageScript(void);

/// Tests native media state conversion without starting the Chromium engine.
FOUNDATION_EXPORT NSDictionary * _Nullable ARCProbeShaarMediaPublicState(NSDictionary *native);
/// Injects a scoped media event into a runtime without creating an engine or window.
FOUNDATION_EXPORT NSDictionary *ARCProbeShaarMediaEventDispatch(
  NSDictionary *payload, BOOL validOwner);
FOUNDATION_EXPORT NSDictionary *ARCProbePrivateShaarMediaEventDispatch(
  NSDictionary *payload);
/// Injects save-prompt events for fixture tab OWNED-TAB. `abiReady` stands in for minor 12.
FOUNDATION_EXPORT NSDictionary *ARCProbeShaarSavePromptDispatch(
  NSArray<NSDictionary *> *payloads, NSString *tabID, BOOL abiReady);
/// Sends the dialog of a page into a runtime that owns OWNED-TAB in OWNED-WINDOW and also knows
/// OTHER-WINDOW. `answers` holds what the runtime tells the engine by itself.
FOUNDATION_EXPORT NSDictionary *ARCProbeJavaScriptDialogDispatch(NSString *tabID, NSString *windowID);
FOUNDATION_EXPORT NSDictionary *ARCProbeDesktopCaptureEventDispatch(
    NSDictionary *payload, BOOL validOwner);
FOUNDATION_EXPORT NSDictionary *ARCProbeWebShareEventDispatch(
    NSDictionary *payload, uint32_t abiMinor, BOOL validOwner, BOOL replyAvailable);
/// Verifies closing one native window cancels only the web shares owned by its tabs.
FOUNDATION_EXPORT NSDictionary *ARCProbeWebShareWindowCloseDispatch(void);
FOUNDATION_EXPORT NSDictionary *ARCProbePrintEventDispatch(
    NSDictionary *payload, uint32_t abiMinor, BOOL validOwner);
FOUNDATION_EXPORT NSDictionary *ARCProbeExternalAppEventDispatch(
    NSDictionary *payload, BOOL validOwner);
/// Sends a tab activation request event and returns the callback's `tabID` and `reason`, if any.
FOUNDATION_EXPORT NSDictionary *ARCProbeTabActivationRequestDispatch(
    NSDictionary *payload, BOOL validOwner);
/// What the app receives for an engine window request with these bounds.
FOUNDATION_EXPORT ARCRequestedWindowBounds * _Nullable ARCProbeWindowRequestBounds(
    NSRect bounds, BOOL hasBounds, BOOL hasOrigin);
/// Injects a DevTools open-URL event and records its validated app callback.
FOUNDATION_EXPORT NSDictionary *ARCProbeShaarDevToolsURLDispatch(
  NSDictionary *payload, BOOL validOwner);

/// Test-only audit of a Shaar page view's attachment to its owning hidden window.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *ARCProbeNormalSelectionAudit(
  NSView * _Nullable tabView, NSView * _Nullable hostView, NSWindow * _Nullable window);

/// Extracts a JSON value from a scoped Shaar Runtime.evaluate reply.
FOUNDATION_EXPORT NSString * _Nullable ARCProbePrivateEvaluationJSON(NSDictionary *reply);

/// Observe the real private selection method during a synchronous product action, forwarding unchanged.
/// Requires the owned Inspector probe root; restores the original method before returning.
FOUNDATION_EXPORT NSArray<NSDictionary *> * _Nullable ARCProbeTracePrivateSelection(
  ARCChromiumRuntime *runtime, void (^action)(void));

/// Await async privacy scripts before returning a copied JSON value.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *ARCProbePrivacyEvaluationParameters(
  NSString *expression);
/// Only the dedicated permission fixture requests a scoped renderer visibility lease.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *ARCProbePrivateEvaluationPayload(
  NSString *expression, BOOL probeVisibleForRenderer);

/// Preserve native normal/private preference observations and wildcard rejection.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *ARCProbePrivatePrivacyPreferences(
  NSDictionary *status, NSInteger wildcardStatus);

/// Reads native-owned dock geometry without retaining or reparenting its frontend.
FOUNDATION_EXPORT NSDictionary * _Nullable ARCProbeDevToolsDockAudit(
  ARCChromiumRuntime *runtime, NSString *tabID, NSString *windowID,
  NSString * _Nullable contextID);

@interface ARCChromiumRuntime (Verification)
/// Evaluates `script` in the DevTools frontend open for a selected Shaar-owned tab (ABI 1.24).
/// The script may return a promise. Completes with its JSON value, or nil.
- (void)evaluateProbeDevToolsFrontendForTabID:(NSString *)tabID script:(NSString *)script
                                   completion:(void (^)(NSString * _Nullable))completion;
/// PNG of the DevTools frontend open for a selected Shaar-owned tab, or nil (ABI 1.24).
- (void)captureProbeDevToolsFrontendForTabID:(NSString *)tabID
                                  completion:(void (^)(NSData * _Nullable))completion;
/// Engine DevTools window state. Nil unless this process owns a disposable probe root.
- (void)probeDevToolsUIOpenForTabID:(NSString *)tabID
                         completion:(void (NS_SWIFT_UI_ACTOR ^)(NSNumber * _Nullable open))completion
    NS_SWIFT_UI_ACTOR;
/// Lets Chromium record paint and layout metrics for one off-screen sample.
/// The window stays at alpha 0, off the desktop, and is not made key.
/// YES takes a counted hold, so every YES needs exactly one NO.
- (void)probeSetRendererMetricsVisible:(BOOL)visible forTabID:(NSString *)tabID;
/// Posts the visibility change again for a tab whose window is already held. Takes no hold.
- (void)probeShowRendererMetricsAgainForTabID:(NSString *)tabID;
- (void)inspectorProbePointerInTabID:(NSString *)tabID selector:(NSString *)selector
                            frames:(NSArray<NSString *> *)frames click:(BOOL)click modifiers:(NSInteger)modifiers
                        completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL))completion NS_SWIFT_UI_ACTOR;
- (void)inspectorProbeKeyInTabID:(NSString *)tabID key:(NSString *)key
                    completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL))completion NS_SWIFT_UI_ACTOR;
/// Opens the engine's own Inspect menu command on an authored loopback page, offscreen.
- (BOOL)inspectProbeElementInTabID:(NSString *)tabID;
@property(readonly) BOOL probeInspectFound;
@property(readonly, nullable) NSDictionary *probeInspectAudit;
/// Test-only bounded audit. Requires explicit external-probe switch, testing mode, and owned marked root.
- (nullable NSDictionary *)probeExternalAppLaunchAuditForURL:(NSString *)url;
/// Captures only the disposable probe's own tab, without a remote debugging socket.
- (void)captureProbeTabID:(NSString *)tabID completion:(void (^)(NSData * _Nullable))completion;
/// Marketing capture only: captures the exact native viewport, excluding content below the window.
/// Requires the explicit capture flag and an owned disposable probe root.
- (void)captureMarketingProbeTabID:(NSString *)tabID completion:(void (^)(NSData * _Nullable))completion;
/// Only starts the authored video in a disposable loopback probe.
- (void)playPrivateProbeVideoInTabID:(NSString *)tabID
                          completion:(void (^)(BOOL))completion
    NS_SWIFT_NAME(playPrivateProbeVideo(inTabID:completion:));
- (void)evaluatePrivateProbeTabID:(NSString *)tabID script:(NSString *)script
                       completion:(void (^)(NSString * _Nullable))completion;
- (nullable NSDictionary *)privatePrivacyPreferencesForContextID:(NSString *)contextID;
- (void)evaluatePrivacyProbeTabID:(NSString *)tabID script:(NSString *)script
                          completion:(void (^)(NSString * _Nullable))completion;
- (void)evaluatePrivatePermissionProbeTabID:(NSString *)tabID script:(NSString *)script
                                completion:(void (^)(NSString * _Nullable))completion;
- (BOOL)attemptCancelledPrivateProbeCloseID:(NSString *)windowID;
- (nullable NSDictionary *)privateProbeAuditForContextID:(NSString *)contextID;
/// The selected owned loopback tab is loaded and attached; does not start a capture.
- (BOOL)privateProbeCaptureIsReadyForTabID:(NSString *)tabID windowID:(NSString *)windowID
                              contextID:(NSString *)contextID;
- (void)capturePrivateProbeTabID:(NSString *)tabID windowID:(NSString *)windowID
                       contextID:(NSString *)contextID
                      completion:(void (^)(NSData * _Nullable, NSString * _Nullable))completion;
- (NSDictionary *)normalProbeSelectionAuditForTabID:(NSString *)tabID;
- (nullable NSDictionary *)privateQuitCDPHoldAuditForTabID:(NSString *)tabID;
- (void)preparePrivateQuitCancellationProbeTabID:(NSString *)tabID
                                      completion:(void (^)(BOOL))completion;
- (void)cancelPrivateQuitDialogForProbeTabID:(NSString *)tabID
                                  completion:(void (^)(BOOL))completion;
/// Test-only component loader. Requires a path below the marked disposable probe root.
- (nullable NSString *)loadProbeExtensionAtURL:(NSURL *)url profileID:(NSString *)profileID error:(NSError **)error;
- (void)evaluateProbePopupID:(NSString *)popupID script:(NSString *)script
                 completion:(void (^)(NSString * _Nullable))completion;
- (void)captureProbePopupID:(NSString *)popupID completion:(void (^)(NSData * _Nullable))completion;
- (void)evaluateProbeUserGestureInTabID:(NSString *)tabID script:(NSString *)script
                           completion:(void (^)(NSString * _Nullable))completion;
/// Sends trusted renderer input only to the current disposable probe popup.
- (void)clickProbePopupID:(NSString *)popupID buttonTitle:(NSString *)title
              completion:(void (^)(BOOL clicked))completion;
- (void)clickProbeElementInTabID:(NSString *)tabID elementID:(NSString *)elementID
                    completion:(void (^)(BOOL clicked))completion;
/// The owned private tab's pre-navigation stage in a marked hidden probe.
- (nullable NSDictionary<NSString *, id> *)privateNavigationProbeAuditForTabID:(NSString *)tabID;
/// Whether the current engine implements a supported renderer crash hook for owned probe tabs.
- (BOOL)supportsRendererCrashProbe;
/// Intentionally terminates only an authored loopback page in a disposable probe profile.
- (BOOL)crashProbeTabID:(NSString *)tabID;
/// Chromium's keep-alive registry and quit state, for diagnosing a process that outlives Quit.
/// Valid only while the engine loop runs.
- (nullable NSString *)probeKeepAliveState;
/// Numeric-only audit of off-the-record browser state, when exported by the loaded engine.
/// Returns nil on engines without `shaar_test_private_runtime_audit` or outside a marked probe.
- (nullable NSDictionary<NSString *, id> *)probePrivateRuntimeAudit;
/// Loaded engine ABI minor version (`shaar_abi_minor()`), or 0 when unavailable.
- (uint32_t)probeEngineABIMinor;
@end

/// Sends private tab events to a runtime that has one private window with one tab, and no engine.
NS_SWIFT_UI_ACTOR
@interface ARCPrivateTabEventProbe : NSObject
@property(nonatomic, readonly) NSString *contextID;
@property(nonatomic, readonly) NSString *profileID;
@property(nonatomic, readonly) NSString *windowID;
@property(nonatomic, readonly) NSString *tabID;
@property(nonatomic) BOOL engineHasOpenedTab;
@property(nonatomic) BOOL showsOpenedTabs;
@property(nonatomic) BOOL windowIsClosing;
/// Stands for the picture-in-picture window that Chromium shows.
@property(nonatomic, nullable) NSWindow *floatingVideo;
@property(nonatomic, readonly) NSArray<NSDictionary<NSString *, id> *> *openedTabs;
@property(nonatomic, readonly) NSArray<NSString *> *requestedTabIDs;
/// Tabs taken over from the engine; it closes every other opened tab by itself.
@property(nonatomic, readonly) NSArray<NSString *> *claimedTabIDs;
@property(nonatomic, readonly) NSArray<NSString *> *closedTabIDs;
@property(nonatomic, readonly) NSUInteger regularEventCount;
- (void)sendTabEvent:(NSDictionary<NSString *, id> *)payload tabID:(NSString *)tabID
            windowID:(NSString *)windowID contextID:(NSString *)contextID
           profileID:(NSString *)profileID;
- (void)sendMediaEvent:(NSDictionary<NSString *, id> *)payload tabID:(NSString *)tabID;
- (void)sendNavigationEvent:(NSDictionary<NSString *, id> *)payload tabID:(NSString *)tabID;
/// What the app learns about a page: its address, loading, fullscreen, sleep and capture.
@property(nonatomic, readonly) NSArray<NSString *> *pageReports;
/// Questions whether to leave a page, as the app receives them.
@property(nonatomic, readonly) NSArray<NSDictionary<NSString *, id> *> *leaveQuestions;
@property(nonatomic, readonly) NSArray<NSString *> *dismissedQuestions;
/// Answers on their way to the engine, each with the tab it names.
@property(nonatomic, readonly) NSArray<NSDictionary<NSString *, id> *> *answers;
/// Questions that a quit waits for.
@property(nonatomic, readonly) NSUInteger openQuestionCount;
/// The results reported for the tab that was told to close.
@property(nonatomic, readonly) NSArray<NSNumber *> *closeResults;
@property(nonatomic, readonly) BOOL tabIsClosing;
/// Whether the window still gets the page of its tab.
@property(nonatomic, readonly) BOOL tabIsInView;
@property(nonatomic, readonly) BOOL windowIsInView;
/// Whether the app quits. The user can still cancel that.
@property(nonatomic) BOOL quits;
/// How often the time in which a quit may stall started anew, and how often it was stopped.
@property(nonatomic, readonly) NSUInteger quitTimeStarts;
@property(nonatomic, readonly) NSUInteger quitTimeStops;
/// How long a quit may stall now, in seconds.
@property(nonatomic, readonly) NSTimeInterval quitDelay;
- (BOOL)selectTab;
- (BOOL)navigateTab;
- (void)startClosingTab;
/// Opens a tab through the checks of the bridge. Only the call into the engine is left out.
- (BOOL)openTab:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID;
- (void)answerQuestion:(NSString *)requestID leave:(BOOL)leave;
- (void)sendDialogEvent:(NSDictionary<NSString *, id> *)payload tabID:(NSString *)tabID
               windowID:(NSString *)windowID contextID:(NSString *)contextID;
@end

NS_ASSUME_NONNULL_END
