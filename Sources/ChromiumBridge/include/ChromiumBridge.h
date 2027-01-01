// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Exact modifier matching keeps extension shortcuts such as Command-Shift-L available.
FOUNDATION_EXPORT BOOL ARCReservedBrowserShortcut(NSString *key, NSEventModifierFlags modifiers);
/// Zoom that fits a page needing `requiredWidth` CSS pixels into `viewportWidth` points, clamped to 67%.
FOUNDATION_EXPORT double ARCWebStoreFitZoom(double viewportWidth, double requiredWidth);

/// Errors of a clearing of the cache or site data that the engine did not report itself.
FOUNDATION_EXPORT NSErrorDomain const ARCDataClearingErrorDomain;
typedef NS_ERROR_ENUM(ARCDataClearingErrorDomain, ARCDataClearingErrorCode) {
  /// The engine did not answer in time. The data may be cleared already or later.
  ARCDataClearingErrorNotConfirmed = 1,
};

/// Fixed extension-management operations; the bridge builds each script from a constant template.
typedef NS_ENUM(NSInteger, ARCExtensionManagementOperation) {
  ARCExtensionManagementOperationList,
  ARCExtensionManagementOperationSetEnabled,
  ARCExtensionManagementOperationUninstall,
  ARCExtensionManagementOperationDetails,
};

/// What a page asked for in `window.open`, in points from the primary display's top-left corner.
NS_SWIFT_SENDABLE
@interface ARCRequestedWindowBounds : NSObject
/// The size of the page itself, without the window's own chrome.
@property(nonatomic, readonly) NSSize contentSize;
@property(nonatomic, readonly) BOOL hasOrigin;
/// The window's outer top-left corner, y growing downwards. Meaningful only with `hasOrigin`.
@property(nonatomic, readonly) NSPoint origin;
- (instancetype)initWithContentSize:(NSSize)contentSize hasOrigin:(BOOL)hasOrigin
                             origin:(NSPoint)origin NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

/// Converts an engine extension-list response to rows shown in Shaar's UI.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
ARCVisibleShaarExtensionRows(NSString *json);

/// Media Session actions sent to the frame that reports a tab's playback.
typedef NS_ENUM(NSInteger, ARCMediaSessionAction) {
  ARCMediaSessionActionPlay,
  ARCMediaSessionActionPause,
  ARCMediaSessionActionPreviousTrack,
  ARCMediaSessionActionNextTrack,
  ARCMediaSessionActionSeekBackward,
  ARCMediaSessionActionSeekForward,
  ARCMediaSessionActionSeekTo,
};

/// Commands for the video in Chromium's picture-in-picture window.
typedef NS_ENUM(NSInteger, ARCPictureInPictureCommand) {
  ARCPictureInPictureCommandPlay,
  ARCPictureInPictureCommandPause,
  /// Seeks by `seconds`, negative to go back; ignored for live video.
  ARCPictureInPictureCommandSkip,
  ARCPictureInPictureCommandSeek,
  ARCPictureInPictureCommandMicrophone,
  ARCPictureInPictureCommandCamera,
  ARCPictureInPictureCommandHangUp,
};

/// How the selected page reloads.
typedef NS_ENUM(NSInteger, ARCPageReloadMode) {
  ARCPageReloadModeNormal,
  /// Revalidates every resource with its server instead of using cached copies.
  ARCPageReloadModeBypassingCache,
  /// Releases the page's renderer process, then loads the page again in a new one.
  ARCPageReloadModeNewRenderer,
};

/// The file a saved page becomes. Values match the engine's `shaar_save_page_format`.
typedef NS_ENUM(NSInteger, ARCSavePageFormat) {
  /// One `.mhtml` file holding the page and its resources.
  ARCSavePageFormatSingleFile = 2,
  /// The page's HTML alone.
  ARCSavePageFormatHTMLOnly = 1,
};

/// What one can ask of the record of a page's console and requests.
typedef NS_ENUM(NSInteger, ARCPageRecordOperation) {
  ARCPageRecordOperationOpen,
  ARCPageRecordOperationClose,
  ARCPageRecordOperationResponseBody,
  /// Takes the panel leaseID, a fixed commandID and a params dictionary.
  ARCPageRecordOperationPhase2Command = 1012,
};

/// Hidden children of a regular tab have a separate lease from the panel recording.
typedef NS_ENUM(NSInteger, ARCViewportOperation) {
  ARCViewportOperationOpen = 1013,
  ARCViewportOperationClose = 1014,
  ARCViewportOperationAdd = 1015,
  ARCViewportOperationRemove = 1016,
  ARCViewportOperationAction = 1017,
  ARCViewportOperationFrame = 1018,
};

/// Installs the package localization bundle before engine startup. English literals remain fallback.
FOUNDATION_EXPORT void ARCConfigureLocalization(NSURL *bundleURL, NSString *languageIdentifier);
FOUNDATION_EXPORT NSString *ARCBridgeLocalizedString(NSString *message);

/// Removes every environment variable whose name starts with SHAAR_. They all belong to tests, and
/// the engine and its helper processes would inherit them. Release builds call this before the
/// engine starts.
FOUNDATION_EXPORT void ARCRemoveTestSettings(void);
/// The plist or host asked for the mock keychain, and the bundle is ad-hoc signed.
/// Developer ID and any other team signature never qualify.
FOUNDATION_EXPORT BOOL ARCMockKeychainEnabled(BOOL requested, BOOL adHocSigned);
/// True only for an ad-hoc signature with no certificate and no team identifier.
FOUNDATION_EXPORT BOOL ARCBundleIsAdHocSigned(NSBundle *bundle);
/// True when `url` is a safe local `file:` document URL eligible for `openFileTabID:`.
FOUNDATION_EXPORT BOOL ARCIsAllowedLocalFileURL(NSString *url);

/// SHAAR_OP_MEDIA_PERMISSION_DECISION arguments. The chosen device IDs are included only when
/// the engine accepts them (ABI minor 21), the request is allowed and the ID is valid; older
/// engines reject unknown fields.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *ARCWebsiteMediaDecisionPayload(
    NSString *requestID, BOOL accepted, NSString *_Nullable audioDeviceID,
    NSString *_Nullable videoDeviceID, BOOL deviceChoiceSupported);

/// SHAAR_OP_MEDIA_PERMISSION_DECISION arguments with an explicit decision ("allow", "dismiss", or
/// "block"). `decision` is included only when the engine accepts it (ABI minor 27); older engines
/// reject unknown fields.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *ARCWebsitePermissionDecisionPayload(
    NSString *requestID, NSString *decision, NSString *_Nullable audioDeviceID,
    NSString *_Nullable videoDeviceID, BOOL deviceChoiceSupported,
    BOOL decisionSupported);

/// Whether the engine ends this website question together with the document that asks.
FOUNDATION_EXPORT BOOL ARCWebsiteQuestionIsBoundToDocument(NSString *kind, uint32_t abiMinor);

/// Validates an engine `unhandled_file_drop` tab event payload for ABI minor 29+,
/// returning up to 64 non-empty URL strings, or nil when gated out or invalid.
FOUNDATION_EXPORT NSArray<NSString *> * _Nullable ARCUnhandledFileDropURLsFromPayload(
    NSDictionary<NSString *, id> *payload, uint32_t abiMinor, BOOL isPrivateSession);

/// Returns the `foreground` flag from an `unhandled_file_drop` payload (defaults to YES).
FOUNDATION_EXPORT BOOL ARCUnhandledFileDropForegroundFromPayload(
    NSDictionary<NSString *, id> *payload);

/// Whether the engine can let websites save in private windows until the last one closes.
FOUNDATION_EXPORT BOOL ARCPrivateSiteDataAvailable(void);

/// Whether a private session reports every protection that belongs to it. When websites may save,
/// it has to say so, and that cookies of other companies are blocked.
FOUNDATION_EXPORT BOOL ARCPrivateProtectionsAreActive(NSDictionary *status, BOOL keepsSiteData);

/// All methods and callbacks run on the main thread. The engine owns the AppKit run loop.
@protocol ARCBrowserCoreBackend <NSObject>
- (int)runWithDataDirectory:(NSURL *)directory testing:(BOOL)testing;
- (void)loadProfileID:(NSString *)profileID completion:(void (^)(NSError * _Nullable))completion;
- (BOOL)createWindowID:(NSString *)windowID error:(NSError **)error;
- (BOOL)closeWindowID:(NSString *)windowID;
- (BOOL)isWindowOpenID:(NSString *)windowID;
- (void)retireClosedWindowID:(NSString *)windowID;
- (BOOL)openTabID:(NSString *)tabID profileID:(NSString *)profileID windowID:(NSString *)windowID
               url:(NSString *)url error:(NSError **)error;
- (BOOL)openFileTabID:(NSString *)tabID profileID:(NSString *)profileID windowID:(NSString *)windowID
                  url:(NSString *)url error:(NSError **)error;
- (BOOL)navigateTabID:(NSString *)tabID profileID:(NSString *)profileID windowID:(NSString *)windowID
                 url:(NSString *)url;
- (void)closeTabID:(NSString *)tabID;
- (nullable NSView *)hostViewForWindowID:(NSString *)windowID;
@end

@interface ARCChromiumRuntime : NSObject <ARCBrowserCoreBackend>
/// Set before `runWithDataDirectory:testing:`; configures Chromium UI locale and Accept-Language.
@property(nonatomic, copy) NSString *languageIdentifier;
/// Lets websites save in private contexts that are created from now on, if the engine can.
@property(nonatomic) BOOL keepsPrivateSiteData;
/// Tab-scoped simulations and page diagnostics share the in-process protocol bridge.
- (BOOL)beginDeveloperSessionForTabID:(NSString *)tabID profileID:(NSString *)profileID windowID:(NSString *)windowID;
- (void)endDeveloperSessionForTabID:(NSString *)tabID profileID:(NSString *)profileID windowID:(NSString *)windowID;
- (void)developerCall:(NSString *)method params:(NSDictionary *)params tabID:(NSString *)tabID
           profileID:(NSString *)profileID windowID:(NSString *)windowID
          completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> * _Nullable, NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
- (void)privateDeveloperCall:(NSString *)method params:(NSDictionary *)params tabID:(NSString *)tabID
                    windowID:(NSString *)windowID contextID:(NSString *)contextID
                  completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> * _Nullable, NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Restricted Inspector commands. Each call validates the tab's profile and native window.
- (BOOL)beginInspectorForTabID:(NSString *)tabID profileID:(NSString *)profileID windowID:(NSString *)windowID;
- (void)endInspectorForTabID:(NSString *)tabID;
- (BOOL)beginInspectorForPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID;
- (void)privateInspectorCall:(NSString *)method params:(NSDictionary *)params tabID:(NSString *)tabID
                    windowID:(NSString *)windowID contextID:(NSString *)contextID
                  completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> * _Nullable, NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
- (void)toggleDevToolsForPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID
                         completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Records the console and the requests of one regular tab. No private counterpart exists. A tab has
/// one record: opening it again answers with the same `leaseID`, or a new one if the old one ended.
/// What the page does arrives through `onDevToolsPanelEvent`.
/// `Close` takes `leaseID`; `ResponseBody` takes `leaseID` and `requestID`.
- (void)pageRecordRequest:(ARCPageRecordOperation)operation payload:(NSDictionary<NSString *, id> *)payload
                    tabID:(NSString *)tabID profileID:(NSString *)profileID
                 windowID:(NSString *)windowID
               completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> * _Nullable,
                                                       NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Remote agent control is regular-tab only. Native enforcement owns the token and listener.
- (void)agentBridgeRequest:(NSUInteger)operation forTabID:(NSString *)tabID
                 profileID:(NSString *)profileID windowID:(NSString *)windowID
                completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> * _Nullable,
                                                        NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
- (void)inspectorCall:(NSString *)method params:(NSDictionary *)params tabID:(NSString *)tabID
           profileID:(NSString *)profileID windowID:(NSString *)windowID
          completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> * _Nullable, NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Whether the loaded engine is good enough for regular-tab automation (ABI minor 31).
@property(nonatomic, readonly) BOOL automationSupported;
/// Regular-tab automation commands (`SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION`). No private counterpart exists.
- (void)automationCall:(NSString *)method params:(NSDictionary *)params tabID:(NSString *)tabID
             profileID:(NSString *)profileID windowID:(NSString *)windowID
            completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> * _Nullable, NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
@property(copy, nullable) void (^onReady)(void);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onQuitCancelled)(void);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onQuitRequested)(void);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onWindowClosed)(NSString *windowID, BOOL quitting);
/// Synchronous: return a newly created window before Chromium attaches its browser. `bounds` is
/// nil when the page named no size, or when the engine is older than ABI minor 25.
@property(copy, nullable) NSString * _Nullable (NS_SWIFT_UI_ACTOR ^onWindowRequest)(
    NSString *profileID, NSString *type, BOOL userGesture,
    ARCRequestedWindowBounds * _Nullable bounds);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onWindowShowRequest)(NSString *windowID, BOOL active);
/// DevTools external navigation; the app validates source ownership before opening a tab.
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onDevToolsOpenURLRequest)(NSDictionary<NSString *, id> *request);
@property(copy, nullable) void (^onNotice)(NSString *message);
/// An engine request sent without a completion failed, such as an answer to a prompt the page
/// no longer has: its `shaar_operation` number and engine error code. The bridge also writes it
/// to the unified log (subsystem com.arcusis.browser, category EngineRequests).
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onRequestFailure)(NSInteger operation, NSInteger code);
/// A launch-wide notice retained for windows created after the engine reports it.
@property(nonatomic, readonly, nullable) NSString *startupNotice;
@property(copy, nullable) void (^onInstallRequest)(NSDictionary<NSString *, id> *request);
/// The engine ended an install prompt on its own (ABI minor 30). `requestID` names a question
/// the app may still be showing. `userGesture` is false when a page asked without a click.
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onInstallDeclined)(
    NSString *_Nullable requestID, NSString *windowID, BOOL userGesture);
@property(copy, nullable) void (^onExtensionPopup)(NSDictionary<NSString *, id> *popup);
@property(copy, nullable) void (^onExtensionPopupClosed)(NSString *popupID);
@property(copy, nullable) void (^onExtensionPopupSize)(NSString *popupID, NSSize size);
/// The engine finished installing a global extension into a profile (`installed`), or gave up.
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onSharedExtensionInstallFinished)(
    NSString *profileID, NSString *extensionID, BOOL installed);
/// websiteMediaRequested and websitePermissionRequested share this callback.
/// Both payloads carry schemaVersion, id, pageURL, origin, and permissions.
@property(copy, nullable) void (^onWebsiteMediaRequest)(NSDictionary<NSString *, id> *request);
/// websiteMediaDismissed and websitePermissionDismissed share this callback.
@property(copy, nullable) void (^onWebsiteMediaDismissed)(NSString *requestID);
/// Chromium offered to save a password, card, or address. The payload has no secret.
@property(copy, nullable) void (^onSavePromptRequest)(NSDictionary<NSString *, id> *request);
@property(copy, nullable) void (^onSavePromptDismissed)(NSString *requestID);
/// The engine asked the app to choose a capture source for a live tab.
/// A page called getDisplayMedia; the request is bound to its live tab and frame.
@property(copy, nullable) void (^onDesktopCaptureRequest)(NSDictionary<NSString *, id> *request);
@property(copy, nullable) void (^onDesktopCaptureDismissed)(NSString *requestID);
/// The engine asked the app to present a share sheet for a live tab.
@property(copy, nullable) void (^onWebShareRequest)(NSDictionary<NSString *, id> *request);
/// The engine asked the app to confirm printing for a live tab.
@property(copy, nullable) void (^onPrintRequest)(NSDictionary<NSString *, id> *request);
@property(copy, nullable) void (^onJavaScriptDialogRequest)(NSDictionary<NSString *, id> *request);
@property(copy, nullable) void (^onJavaScriptDialogDismissed)(NSString *requestID);
@property(copy, nullable) void (^onExternalAppRequest)(NSDictionary<NSString *, id> *request);
@property(copy, nullable) void (^onExternalAppDismissed)(NSString *requestID);
/// deviceChooserRequested, deviceChooserUpdated, and deviceChooserDismissed.
/// The payload is the engine permission event plus profileID, tabID, and windowID.
@property(copy, nullable) void (^onDeviceChooserEvent)(NSDictionary<NSString *, id> *event);
/// HTTP Basic authentication challenge routed to the tab's owning window.
@property(copy, nullable) void (^onHTTPAuthRequest)(NSDictionary<NSString *, id> *request);
@property(copy, nullable) void (^onHTTPAuthDismissed)(NSString *requestID);
@property(copy, nullable) void (^onMediaAccess)(NSString *tabID, NSDictionary<NSString *, NSNumber *> *access);
@property(copy, nullable) void (^onAgentBridgeStatus)(NSString *tabID, NSString *profileID,
                                                      NSDictionary<NSString *, id> *status);
/// Raw scoped panel event; the app validates its lease and projected fields.
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onDevToolsPanelEvent)(NSString *tabID,
    NSString *profileID, NSString *windowID, NSData *payload, uint64_t sequence);
/// A tab's validated Media Session state changed; `state` is nil when the tab has no media.
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onMediaSessionChanged)(NSString *tabID,
    NSDictionary<NSString *, id> * _Nullable state);
/// Chromium's picture-in-picture window opened or closed for a tab's page.
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPictureInPictureChanged)(NSString *tabID, BOOL active);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onTabFullscreenChanged)(NSString *tabID, BOOL active);
/// The engine asks to show a tab, for example from the picture-in-picture window's Back to Tab
/// button (`reason` is "pictureInPicture").
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onTabActivationRequest)(NSString *tabID, NSString *reason);
@property(copy, nullable) void (^onFindResult)(NSString *tabID, NSString *requestID, int count, int active, BOOL final);
@property(copy, nullable) void (^onDownloadChanged)(NSString *profileID, NSDictionary<NSString *, id> *download);
@property(copy, nullable) void (^onDownloadRemoved)(NSString *profileID, NSString *downloadID);
@property(copy, nullable) void (^onDownloadsRestored)(NSString *profileID, NSArray<NSDictionary<NSString *, id> *> *downloads);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onLibraryChanged)(NSString *profileID, NSString *section);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onLibraryError)(NSString *profileID, NSString *section, NSString *message);
/// Site settings changed or were reset for a regular profile.
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onSiteSettingsChanged)(NSString *profileID);
- (void)bookmarksForProfileID:(NSString *)profileID completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary * _Nullable, NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
- (void)applyBookmarkOperation:(NSDictionary *)operation profileID:(NSString *)profileID completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
- (void)historyForProfileID:(NSString *)profileID limit:(NSInteger)limit completion:(void (NS_SWIFT_UI_ACTOR ^)(NSArray<NSDictionary *> * _Nullable, NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Searches titles and addresses in the whole history of the profile. Nil or an empty search lists the newest addresses.
- (void)historyForProfileID:(NSString *)profileID matching:(nullable NSString *)search limit:(NSInteger)limit
  completion:(void (NS_SWIFT_UI_ACTOR ^)(NSArray<NSDictionary *> * _Nullable, NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
- (void)deleteHistoryURL:(NSString *)url profileID:(NSString *)profileID completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Whether the loaded engine can delete the whole history of a profile with one request.
@property(nonatomic, readonly) BOOL clearsWholeHistory;
/// Whether the loaded engine answers when it has cleared a profile's cache or site data.
@property(nonatomic, readonly) BOOL answersDataClearing;
/// Deletes every visit of the profile, also the ones that the history does not list. Needs `clearsWholeHistory`.
- (void)clearHistoryForProfileID:(NSString *)profileID completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Whether the loaded engine can delete only the newest visits of a profile.
@property(nonatomic, readonly) BOOL clearsRecentHistory;
/// Deletes every visit from this moment on. Needs `clearsRecentHistory`.
- (void)clearHistoryForProfileID:(NSString *)profileID since:(NSDate *)start completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Whether the loaded engine lists the history by day, counts the pages of each day, and deletes a day or a website.
@property(nonatomic, readonly) BOOL knowsHistoryByDay;
/// Lists the visits by day. The keys of the question and the answer are in Notebook/Engine/Engine_Module_history.md.
/// A newer question with the same searcher ends it with NSUserCancelledError.
- (void)historyDaysForProfileID:(NSString *)profileID question:(NSDictionary<NSString *, id> *)question
                     completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> * _Nullable, NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Counts the pages of each day. The question is the same, without `enoughVisits`.
- (void)countHistoryDaysForProfileID:(NSString *)profileID question:(NSDictionary<NSString *, id> *)question
                          completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> * _Nullable, NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Deletes every visit from `start` until just before `end`.
- (void)deleteHistoryForProfileID:(NSString *)profileID from:(NSDate *)start to:(NSDate *)end completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Deletes every page of one host, given in lower case and without "www.".
- (void)deleteHistoryForProfileID:(NSString *)profileID website:(NSString *)website completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Whether the loaded engine keeps history as long as the app says. An engine before 73 always deletes it after 90 days.
@property(nonatomic, readonly) BOOL keepsHistoryForChosenTime;
/// Deletes what is older in every open profile, and tells each profile that opens later.
/// Without a call nothing is deleted by age. Needs `keepsHistoryForChosenTime`.
- (void)keepHistoryForDays:(NSInteger)days completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
- (void)importHistoryRows:(NSArray<NSDictionary<NSString *, id> *> *)rows source:(NSString *)source
  profileID:(NSString *)profileID completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
@property(copy, nullable) void (^onTabChanged)(NSString *tabID, NSString *url, NSString *title,
                                             BOOL loading, BOOL canGoBack, BOOL canGoForward);
@property(copy, nullable) void (^onTabClosed)(NSString *tabID, NSString *windowID);
/// A browser window is about to close and its remaining tab closures are teardown.
@property(copy, nullable) void (^onWindowClosing)(NSString *windowID, BOOL closing);
/// Chromium discarded, froze, or woke a tab. `state` is active, frozen, or discarded.
@property(copy, nullable) void (^onTabLifecycle)(NSString *tabID, NSString *state, BOOL audible, BOOL capturing);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onTabActivated)(NSString *tabID, NSString *profileID);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivateTabChanged)(NSString *contextID, NSString *windowID,
    NSString *tabID, NSString *url, NSString *title, BOOL loading, BOOL canGoBack, BOOL canGoForward);
/// A page opened a tab in a private window. Return NO to close it.
@property(copy, nullable) BOOL (NS_SWIFT_UI_ACTOR ^onPrivateTabOpened)(NSString *contextID, NSString *windowID,
    NSString *tabID, NSString *url, NSString * _Nullable openerTabID, BOOL foreground);
/// The private counterpart of `onTabActivationRequest`.
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivateTabActivationRequest)(NSString *contextID,
    NSString *windowID, NSString *tabID);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivateDocumentCommitted)(NSString *contextID,
    NSString *windowID, NSString *tabID, BOOL sameDocument);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivateTabSelected)(NSString *contextID, NSString *windowID,
    NSString *tabID);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivateFindResult)(NSString *contextID, NSString *windowID,
    NSString *tabID, NSString *requestID, int count, int active, BOOL final);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivateNavigationFailed)(NSString *contextID, NSString *windowID, NSString *tabID, NSString *message);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivateTabClosed)(NSString *contextID, NSString *windowID,
    NSString *tabID);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivateTabFullscreenChanged)(NSString *contextID,
    NSString *windowID, NSString *tabID, BOOL active);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivateVideoChanged)(NSString *contextID,
    NSString *windowID, NSString *tabID, NSWindow *_Nullable video);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivateTabLifecycle)(NSString *contextID,
    NSString *windowID, NSString *tabID, NSString *state, BOOL audible, BOOL capturing);
/// Camera, microphone, or screen capture on an off-the-record tab.
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivateMediaAccess)(NSString *contextID,
    NSString *windowID, NSString *tabID, NSDictionary<NSString *, NSNumber *> *access);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivatePrintRequest)(NSString *contextID,
    NSString *windowID, NSString *tabID, NSDictionary<NSString *, id> *request);
/// A page of a private window asks whether to leave it.
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivateLeaveQuestion)(NSString *contextID,
    NSString *windowID, NSString *tabID, NSDictionary<NSString *, id> *request);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivateLeaveQuestionDismissed)(NSString *contextID,
    NSString *windowID, NSString *requestID);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onPrivateWindowClosed)(NSString *contextID, NSString *windowID);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onRendererGone)(NSString *tabID, NSString *profileID, NSString *status, int exitCode);
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onDocumentCommitted)(NSString *tabID, NSString *profileID,
    BOOL sameDocument);
@property(copy, nullable) void (^onNewTab)(NSString *tabID, NSString *profileID, NSString *url,
                                         NSString * _Nullable openerID, BOOL foreground);
/// Regular-window unhandled external OS file drop or local-file link open (ABI minor 29+).
/// Never emitted for private sessions.
@property(copy, nullable) void (NS_SWIFT_UI_ACTOR ^onUnhandledFileDrop)(
    NSString *windowID, NSString *tabID, NSArray<NSString *> *urls, BOOL foreground);
@property(readonly, nullable) NSWindow *window;
@property(readonly, nullable) NSView *hostView;
@property(readonly) NSString *chromiumVersion;
@property(readonly) NSString *primaryWindowID;
@property(readonly, getter=isQuitting) BOOL quitting;
/// Windowless compatibility methods target the primary window. Live tabs cannot be implicitly reassigned.
- (BOOL)createWindowID:(NSString *)windowID error:(NSError **)error;
- (BOOL)closeWindowID:(NSString *)windowID;
- (nullable NSWindow *)windowForID:(NSString *)windowID;
- (nullable NSView *)hostViewForWindowID:(NSString *)windowID;
- (nullable NSString *)windowIDForTabID:(NSString *)tabID;
- (nullable NSString *)profileIDForTabID:(NSString *)tabID;
- (nullable NSImage *)faviconForTabID:(NSString *)tabID profileID:(NSString *)profileID windowID:(NSString *)windowID;
- (int)chromeWindowIDForProfileID:(NSString *)profileID windowID:(NSString *)windowID;
- (void)clearActiveTabInWindowID:(NSString *)windowID;
- (void)activateProfileID:(NSString *)profileID windowID:(NSString *)windowID;
- (BOOL)openTabID:(NSString *)tabID profileID:(NSString *)profileID windowID:(NSString *)windowID url:(NSString *)url error:(NSError **)error;
- (BOOL)openFileTabID:(NSString *)tabID profileID:(NSString *)profileID windowID:(NSString *)windowID url:(NSString *)url error:(NSError **)error;
/// Whether the loaded engine exports `shaar_tab_open_file` at ABI minor 26 or newer.
@property(nonatomic, readonly) BOOL supportsOpenFileTab;
- (BOOL)navigateTabID:(NSString *)tabID profileID:(NSString *)profileID windowID:(NSString *)windowID url:(NSString *)url
  NS_SWIFT_NAME(navigateTabID(_:profileID:windowID:url:));
- (BOOL)placeTabIDs:(NSArray<NSString *> *)tabIDs pinnedIDs:(NSArray<NSString *> *)pinnedIDs profileID:(NSString *)profileID windowID:(NSString *)windowID;

- (nullable instancetype)initWithFrameworkURL:(NSURL *)url error:(NSError **)error;
- (int)runWithDataDirectory:(NSURL *)directory testing:(BOOL)testing;
- (void)loadProfileID:(NSString *)profileID completion:(void (^)(NSError * _Nullable))completion;
- (BOOL)openTabID:(NSString *)tabID profileID:(NSString *)profileID url:(NSString *)url
           error:(NSError **)error;
- (nullable NSView *)viewForTabID:(NSString *)tabID;
- (void)activateTabID:(NSString *)tabID;
- (void)focusTabID:(NSString *)tabID;
/// Requests dismissal for the selected, owned tab. Engines before ABI 1.19 use a best-effort DOM exit.
- (BOOL)exitFullscreenForTabID:(NSString *)tabID windowID:(NSString *)windowID profileID:(NSString *)profileID
  NS_SWIFT_NAME(exitFullscreen(forTabID:windowID:profileID:));
- (void)activateProfileID:(NSString *)profileID;
- (void)clearActiveTab;
- (void)closeTabID:(NSString *)tabID;
- (void)discardTabID:(NSString *)tabID;
/// Asks a live tab for lifecycle state. A missing handler returns unsupported immediately.
- (void)probeTabLifecycleForTabID:(NSString *)tabID
                       completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL capable))completion NS_SWIFT_UI_ACTOR;
- (void)sleepTabID:(NSString *)tabID reason:(NSString *)reason
        completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL accepted))completion NS_SWIFT_UI_ACTOR;
- (void)wakeTabID:(NSString *)tabID
       completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL accepted))completion NS_SWIFT_UI_ACTOR;
- (void)freezeTabID:(NSString *)tabID
         completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL accepted))completion NS_SWIFT_UI_ACTOR;
- (void)goBackInTabID:(NSString *)tabID;
- (void)goForwardInTabID:(NSString *)tabID;
- (BOOL)stopTabID:(NSString *)tabID profileID:(NSString *)profileID;
- (void)reloadTabID:(NSString *)tabID;
- (BOOL)reloadTabID:(NSString *)tabID profileID:(NSString *)profileID;
- (BOOL)reloadTabID:(NSString *)tabID profileID:(NSString *)profileID mode:(ARCPageReloadMode)mode;
- (BOOL)findInTabID:(NSString *)tabID profileID:(NSString *)profileID requestID:(NSString *)requestID
              text:(NSString *)text forward:(BOOL)forward;
- (BOOL)performPageZoomAction:(NSString *)action tabID:(NSString *)tabID
                     profileID:(NSString *)profileID;
- (void)stopFindingInTabID:(NSString *)tabID;
- (void)downloadCommand:(NSString *)command downloadID:(NSString *)downloadID profileID:(NSString *)profileID
            completion:(void (^)(NSError * _Nullable))completion;
- (void)refreshDownloadsForProfileID:(NSString *)profileID;
- (BOOL)placeTabIDs:(NSArray<NSString *> *)tabIDs pinnedIDs:(NSArray<NSString *> *)pinnedIDs
         profileID:(NSString *)profileID;
/// Reserved JavaScript evaluation route; completion currently receives nil because Shaar lacks a handler.
- (void)evaluateInTabID:(NSString *)tabID script:(NSString *)script
            completion:(void (^)(NSString * _Nullable))completion;
- (void)resolveInstallRequestID:(NSString *)requestID accepted:(BOOL)accepted;
- (void)resolveWebsiteMediaRequestID:(NSString *)requestID accepted:(BOOL)accepted;
/// Allows or denies a camera/microphone request with the devices the user chose. Nil keeps the
/// system default. Engines before ABI minor 21 ignore the choice.
- (void)resolveWebsiteMediaRequestID:(NSString *)requestID accepted:(BOOL)accepted
                       audioDeviceID:(nullable NSString *)audioDeviceID
                       videoDeviceID:(nullable NSString *)videoDeviceID;
/// Resolves a website permission request with `"allow"`, `"dismiss"` ("Not now"), or `"block"`.
/// Engines before ABI minor 27 receive only `accepted` (and chosen devices from ABI minor 21).
- (void)resolveWebsitePermissionRequestID:(NSString *)requestID decision:(NSString *)decision
                            audioDeviceID:(nullable NSString *)audioDeviceID
                            videoDeviceID:(nullable NSString *)videoDeviceID;
/// Whether the loaded engine grants the camera and microphone chosen in Shaar.
@property(nonatomic, readonly) BOOL websiteMediaDeviceChoiceSupported;
/// Whether the loaded engine ends an ignored card or address offer without a decline strike.
@property(nonatomic, readonly) BOOL ignoredSaveOffersSupported;
/// `decision` is save, dismiss (the user's "Not now"), never, or ignore (the offer ended without
/// a user choice). Engines before ABI minor 22 get dismiss for ignore. Ignored until a
/// save-prompt event arrives.
- (void)resolveSavePromptRequestID:(NSString *)requestID decision:(NSString *)decision;
- (void)resolveDesktopCaptureRequestID:(NSString *)requestID sourceID:(nullable NSString *)sourceID;
/// `sourceID` can also be "window" or "screen", which opens the picker of macOS. The sound is
/// that of a shared tab; engines before ABI minor 32 do not know it.
- (void)resolveDesktopCaptureRequestID:(NSString *)requestID
                              sourceID:(nullable NSString *)sourceID
                           sharesSound:(BOOL)sharesSound;
/// `outcome` is "shared" or "cancelled". The reply symbol is optional until patch 0072.
- (void)resolveWebShareRequestID:(NSString *)requestID outcome:(NSString *)outcome;
- (void)resolvePrintRequestID:(NSString *)requestID accepted:(BOOL)accepted;
- (void)resolveJavaScriptDialogRequestID:(NSString *)requestID accepted:(BOOL)accepted
                                  input:(nullable NSString *)input;
- (void)resolveExternalAppRequestID:(NSString *)requestID accepted:(BOOL)accepted;
/// `optionID` nil cancels. A selection is sent only when the engine reports minor 13 or newer.
- (void)resolveDeviceChooserRequestID:(NSString *)requestID
                             optionID:(nullable NSString *)optionID;
- (void)resolveHTTPAuthRequestID:(NSString *)requestID tabID:(NSString *)tabID
                        username:(nullable NSString *)username
                        password:(nullable NSString *)password;
/// Canonical browser-managed download directory for a regular profile.
- (nullable NSURL *)downloadsDirectoryForProfileID:(NSString *)profileID;
/// On-disk Chromium profile directory for a loaded regular profile.
- (nullable NSURL *)profileDataDirectoryForProfileID:(NSString *)profileID;
- (int)nativeTabIDForID:(NSString *)tabID;
- (void)quit;
/// Quits and answers every beforeunload prompt of the quit with Leave, for a quit the user
/// already confirmed (an update relaunch). NO, with nothing done, when the engine is older
/// than ABI 1.23; call `quit` then.
- (BOOL)quitWithoutBeforeUnloadPrompts;
@end

/// Shaar C ABI implementation of the core profile/window/tab/navigation backend.
@interface ARCShaarRuntime : ARCChromiumRuntime <ARCBrowserCoreBackend>
/// Opens Chromium's native print panel for the selected live tab when supported by the engine.
- (BOOL)supportsNativePrint;
- (BOOL)printTabID:(NSString *)tabID windowID:(NSString *)windowID profileID:(NSString *)profileID;
/// Whether a page stays visible while its view is in another window than its browser window.
- (BOOL)supportsSeparatePageWindow;
/// Saves the selected live tab's page to a file the user chose, when supported by the engine.
/// The save job then runs like a download.
- (BOOL)supportsSavePage;
- (BOOL)savePageTabID:(NSString *)tabID
             windowID:(NSString *)windowID
            profileID:(NSString *)profileID
                toURL:(NSURL *)fileURL
               format:(ARCSavePageFormat)format
    NS_SWIFT_NAME(savePage(tabID:windowID:profileID:to:format:));
/// Keeps every page of a live tab away from this Mac and the local network, or lifts that for
/// good. It can be set while the tab is blank, and passes to tabs that its pages open. Such a
/// page opens no file panel either: it hears that the user cancelled. `DOM.setFileInputFiles`
/// still hands files to a field. NO means that the tab is not as asked, also with an engine
/// before ABI minor 31: then open nothing.
- (BOOL)setLocalNetworkRefused:(BOOL)refused
                         tabID:(NSString *)tabID
                      windowID:(NSString *)windowID
                     profileID:(NSString *)profileID;
/// Loads the one local address that the user allowed in such a tab. Its host and port stay
/// reachable until the main page goes anywhere else. NO, with nothing loaded, when the tab does
/// not carry the mark or the engine is older than ABI minor 31.
- (BOOL)loadAllowedLocalURL:(NSURL *)url
                      tabID:(NSString *)tabID
                   windowID:(NSString *)windowID
                  profileID:(NSString *)profileID;
/// Printing and saving for the selected live tab of a private window.
- (BOOL)printPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID;
- (BOOL)savePagePrivateTabID:(NSString *)tabID
                    windowID:(NSString *)windowID
                   contextID:(NSString *)contextID
                       toURL:(NSURL *)fileURL
                      format:(ARCSavePageFormat)format
    NS_SWIFT_NAME(savePage(privateTabID:windowID:contextID:to:format:));
@end

@interface ARCChromiumRuntime (Extensions)
- (NSArray<NSDictionary<NSString *, id> *> *)extensionsForProfileID:(NSString *)profileID;
/// The current action title for an extension in the selected tab's owning profile.
- (nullable NSString *)extensionActionTitleForID:(NSString *)extensionID tabID:(NSString *)tabID;
- (BOOL)executeExtensionID:(NSString *)extensionID tabID:(NSString *)tabID error:(NSError **)error;
/// Runs one fixed extension-management operation against a validated extension ID and profile.
- (void)manageExtensionsForProfileID:(NSString *)profileID
                           operation:(ARCExtensionManagementOperation)operation
                         extensionID:(nullable NSString *)extensionID
                             enabled:(BOOL)enabled
                          completion:(void (^)(NSString * _Nullable json))completion;
/// Submits a manage payload. The completion code is a `shaar_error_code`.
- (void)submitExtensionManageForProfileID:(NSString *)profileID
                                    tabID:(nullable NSString *)tabID
                                  payload:(NSDictionary<NSString *, id> *)payload
                               completion:(void (^)(NSString * _Nullable json, NSInteger code))completion;
/// Submits a profile-scoped Shaar ABI extensions operation (list, manage or global set) with raw JSON arguments.
- (void)submitExtensionsOperation:(uint32_t)operation
                        profileID:(NSString *)profileID
                    argumentsJSON:(NSData *)argumentsJSON
                       completion:(void (^)(NSData * _Nullable responseJSON, NSInteger code))completion;
/// The profile's installed-extensions folder, for reading extension manifests and icons.
- (nullable NSURL *)extensionsDirectoryForProfileID:(NSString *)profileID;
- (nullable NSView *)viewForExtensionPopupID:(NSString *)popupID;
- (void)closeExtensionPopup;
- (void)closeExtensionPopupForWindowID:(NSString *)windowID;
@end

/// Chromium's own inspector, hosted alongside its inspected page inside the page card.
@interface ARCChromiumRuntime (DevTools)
/// Open takes an empty payload. All other requests require the returned viewport leaseID.
- (void)viewportRequest:(ARCViewportOperation)operation payload:(NSDictionary<NSString *, id> *)payload
                    tabID:(NSString *)tabID profileID:(NSString *)profileID
                 windowID:(NSString *)windowID
               completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, id> * _Nullable,
                                                       NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
- (BOOL)showDevToolsForTabID:(NSString *)tabID;
- (void)toggleDevToolsForTabID:(NSString *)tabID
                   completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
- (BOOL)closeDevToolsForTabID:(NSString *)tabID;
- (nullable NSView *)devToolsViewForTabID:(NSString *)tabID;
@end

/// Media Session state reported by a tab's pages, and actions sent back to them.
@interface ARCChromiumRuntime (MediaSession)
/// Keys: playbackState (none, paused, playing), title, artist, album, artwork (http or https URL
/// or empty), actions (supported Media Session action names), hasVideo, canSeek and muted (the
/// tab's native audio mute), and volume (0...1, or null without a media element).
- (nullable NSDictionary<NSString *, id> *)mediaSessionStateForTabID:(NSString *)tabID;
/// `seconds` is the offset for seeking backward or forward and the position for seeking to.
/// Returns NO when the tab has no media state or does not support the action.
- (BOOL)sendMediaSessionAction:(ARCMediaSessionAction)action seconds:(double)seconds
                         tabID:(NSString *)tabID
  NS_SWIFT_NAME(sendMediaSessionAction(_:seconds:tabID:));
/// Mutes the tab's audio output in the engine, independently of the page's own volume.
- (BOOL)setMuted:(BOOL)muted tabID:(NSString *)tabID;
/// Sets the reporting frame's active media volume in [0, 1]. Positive volume also unmutes.
/// Returns NO for invalid values or when the tab has no controllable media element.
- (BOOL)setMediaVolume:(double)volume tabID:(NSString *)tabID;
/// Ducks tab audio via MediaSession multiplier in [0, 1]. Values < 1.0 duck immediately;
/// 1.0 soft-ramps back to normal and stops ducking. Leaves page volume and mute UI unchanged.
- (BOOL)setMediaDuckingMultiplier:(double)multiplier tabID:(NSString *)tabID;
- (BOOL)setPrivateMediaDuckingMultiplier:(double)multiplier tabID:(NSString *)tabID
                               windowID:(NSString *)windowID contextID:(NSString *)contextID
    NS_SWIFT_NAME(setPrivateMediaDuckingMultiplier(_:tabID:windowID:contextID:));
@end

/// Whether `window` is a picture-in-picture window of Chromium, for a video or a document.
FOUNDATION_EXPORT BOOL ARCIsPictureInPictureWindow(NSWindow *window);

/// Lets Chromium's video window appear above another app's fullscreen window.
/// Not for picture-in-picture documents: a click on one must still activate Shaar.
FOUNDATION_EXPORT void ARCShowVideoWindowOverFullscreenApps(NSWindow *window);

@interface ARCShaarRuntime (PictureInPictureWindow)
/// Chromium has one picture-in-picture window at a time. Only use on an engine video report.
- (nullable NSWindow *)visiblePictureInPictureVideoWindow;
@end

/// Chromium's built-in video picture-in-picture, driven for automatic picture-in-picture and
/// Shaar's own window controls.
@interface ARCChromiumRuntime (PictureInPicture)
/// Asks the page to open Chromium's picture-in-picture window for its largest playing video.
/// `requested` is NO when the page has no playing video that allows picture-in-picture; the
/// window itself is confirmed by `onPictureInPictureChanged`.
- (void)enterPictureInPictureInTabID:(NSString *)tabID completion:(void (^)(BOOL requested))completion;
- (void)exitPictureInPictureInTabID:(NSString *)tabID;
/// YES when Chromium's own automatic picture-in-picture will open a window as the tab hides:
/// the page registered `enterpictureinpicture` and the content setting allows it.
- (BOOL)engineHandlesAutoPictureInPictureForTabID:(NSString *)tabID;
/// Allows or withholds the page's `enterpictureinpicture` handler from Chromium, which keeps
/// Chromium's automatic picture-in-picture off for a site the user turned it off for.
- (void)setAutoPictureInPictureAllowed:(BOOL)allowed tabID:(NSString *)tabID;
/// Chromium's video picture-in-picture window while it shows this tab's video, once shown.
/// Chromium shows one such window at a time.
- (nullable NSWindow *)pictureInPictureVideoWindowForTabID:(NSString *)tabID;
/// Sends a command to the frame whose video is in picture-in-picture. Returns NO for a tab
/// without a video in picture-in-picture.
- (BOOL)sendPictureInPictureCommand:(ARCPictureInPictureCommand)command seconds:(double)seconds
                              tabID:(NSString *)tabID
  NS_SWIFT_NAME(sendPictureInPictureCommand(_:seconds:tabID:));
@end

/// Site controls for the selected tab of a regular profile. Origins are http(s) origins; settings
/// and site data are Chromium's own per-profile content settings and storage.
@interface ARCChromiumRuntime (SiteControls)
/// Profile-wide settings actions first load the exact normal profile, including unused profiles.
- (void)clearProfileSiteDataForProfileID:(NSString *)profileID
                    completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Exact-origin exceptions exposed by the pinned engine; wildcard/policy rules are not enumerated.
- (void)sitePermissionOriginsForProfileID:(NSString *)profileID
                    completion:(void (NS_SWIFT_UI_ACTOR ^)(NSArray<NSString *> * _Nullable, NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
- (void)resetSitePermissionsForOrigin:(NSString *)origin profileID:(NSString *)profileID
                    completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// nil means the pinned host preference allowlist cannot read this policy.
- (nullable NSNumber *)thirdPartyCookiesBlockedForProfileID:(NSString *)profileID;
- (void)setThirdPartyCookiesBlocked:(BOOL)blocked profileID:(NSString *)profileID
                    completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Schedules Chromium's profile deletion. Completion does not prove on-disk erasure has finished.
- (void)deleteEngineProfileID:(NSString *)profileID
                    completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Chromium's security summary for the selected tab: `level`, `origin` and, for HTTPS pages, a
/// `certificate` summary with the leaf's `sha256` fingerprint.
- (nullable NSDictionary<NSString *, id> *)securityInfoForTabID:(NSString *)tabID profileID:(NSString *)profileID;
/// Each content setting keyed by its engine name, with `value` (allow, block or ask) and `isDefault`.
- (void)siteSettingsForOrigin:(NSString *)origin profileID:(NSString *)profileID
                   completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary<NSString *, NSDictionary *> * _Nullable,
                                                          NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// `value` is allow, block, ask or default; default removes the site's exception.
- (void)setSiteSetting:(NSString *)type value:(NSString *)value origin:(NSString *)origin
             profileID:(NSString *)profileID
            completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Deletes cookies and stored data for the origin's whole site in this profile.
- (void)clearSiteDataForOrigin:(NSString *)origin profileID:(NSString *)profileID
                    completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Empties this profile's HTTP cache, as Chromium's Empty Cache and Hard Reload does.
- (void)clearCacheForProfileID:(NSString *)profileID
                    completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
/// Deletes every cookie the selected tab's page would send, including partitioned ones.
- (void)clearCookiesForTabID:(NSString *)tabID profileID:(NSString *)profileID
                  completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
@end

/// Product private browsing API. Contexts bind to an already-loaded regular Profile.
@interface ARCChromiumRuntime (PrivatePrivacy)
/// Private site controls never bind an OTR identity as a regular service profile.
- (void)privateCookiesForTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID origin:(NSString *)origin
                  completion:(void (NS_SWIFT_UI_ACTOR ^)(NSNumber * _Nullable, NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
- (void)setPrivateCookiesAllowed:(BOOL)allowed tabID:(NSString *)tabID windowID:(NSString *)windowID
                      contextID:(NSString *)contextID origin:(NSString *)origin
                     completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;


@end

@interface ARCChromiumRuntime (PrivateBrowsing)
@property(readonly) BOOL privatePrivacyAvailable;
- (void)privatePrivacyStatusForContextID:(NSString *)contextID
  completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary *result))completion NS_SWIFT_UI_ACTOR;
- (void)setPrivateCookieSettingForContextID:(NSString *)contextID origin:(NSString *)origin
  value:(NSString *)value completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary *result))completion
  NS_SWIFT_UI_ACTOR NS_SWIFT_NAME(setPrivateCookieSetting(contextID:origin:value:completion:));
- (void)setPrivateTrackerAllowanceForContextID:(NSString *)contextID origin:(NSString *)origin
  allow:(BOOL)allow completion:(void (NS_SWIFT_UI_ACTOR ^)(NSDictionary *result))completion NS_SWIFT_UI_ACTOR;
- (void)createPrivateContextID:(NSString *)contextID sourceProfileID:(NSString *)sourceProfileID
                    completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL, NSError * _Nullable))completion NS_SWIFT_UI_ACTOR;
- (BOOL)createPrivateWindowID:(NSString *)windowID contextID:(NSString *)contextID tabID:(NSString *)tabID
                          url:(NSString *)url error:(NSError **)error;
- (BOOL)openPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID
                     url:(NSString *)url error:(NSError **)error;
- (BOOL)selectPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID;
- (BOOL)focusPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID;
- (BOOL)exitFullscreenForPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID
  NS_SWIFT_NAME(exitFullscreen(forPrivateTabID:windowID:contextID:));
- (void)closePrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID
               completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL))completion NS_SWIFT_UI_ACTOR;
- (BOOL)navigatePrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID url:(NSString *)url;
- (BOOL)reloadPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID;
- (BOOL)stopPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID;
- (BOOL)reloadPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID
                    mode:(ARCPageReloadMode)mode;
- (BOOL)goBackPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID;
- (BOOL)goForwardPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID;
- (void)probePrivateTabLifecycleForTabID:(NSString *)tabID windowID:(NSString *)windowID
                              contextID:(NSString *)contextID
                             completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL capable))completion NS_SWIFT_UI_ACTOR;
- (void)sleepPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID
                   reason:(NSString *)reason
               completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL accepted))completion NS_SWIFT_UI_ACTOR;
- (void)wakePrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID
              completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL accepted))completion NS_SWIFT_UI_ACTOR;
- (void)evaluateInPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID
                    contextID:(NSString *)contextID script:(NSString *)script
                   completion:(void (NS_SWIFT_UI_ACTOR ^)(NSString * _Nullable))completion NS_SWIFT_UI_ACTOR;
- (BOOL)findInPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID
             requestID:(NSString *)requestID text:(NSString *)text forward:(BOOL)forward;
- (void)stopFindingInPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID;
- (BOOL)performPrivatePageZoomAction:(NSString *)action tabID:(NSString *)tabID
                            windowID:(NSString *)windowID contextID:(NSString *)contextID;
- (nullable NSWindow *)windowForPrivateWindowID:(NSString *)windowID contextID:(NSString *)contextID;
- (nullable NSView *)hostViewForPrivateWindowID:(NSString *)windowID contextID:(NSString *)contextID;
- (nullable NSView *)viewForPrivateTabID:(NSString *)tabID windowID:(NSString *)windowID contextID:(NSString *)contextID;
- (void)closePrivateWindowID:(NSString *)windowID contextID:(NSString *)contextID
                  completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL))completion NS_SWIFT_UI_ACTOR;
- (BOOL)releasePrivateContextID:(NSString *)contextID;
/// How many downloads run in the private windows of a context. An engine that does not tell it
/// counts as none.
- (void)countDownloadsForPrivateContextID:(NSString *)contextID
                               completion:(void (NS_SWIFT_UI_ACTOR ^)(NSInteger))completion
    NS_SWIFT_UI_ACTOR NS_SWIFT_NAME(countDownloads(inPrivateContextID:completion:));
- (void)cancelDownloadsForPrivateContextID:(NSString *)contextID
    NS_SWIFT_UI_ACTOR NS_SWIFT_NAME(cancelDownloads(inPrivateContextID:));
@end

/// Returns YES when `event` is a Chromium CommandDispatcher redispatched key event
/// targeting a hidden browser window that AppKit routed to `receiver` as keyWindow.
/// Forwards `preSendEvent:` to that dispatcher so `_eventHandled` is updated and the
/// host window stops `-sendEvent:` before RenderWidgetHostViewCocoa inserts a duplicate.
FOUNDATION_EXPORT BOOL ARCShaarShouldDropRedispatchedKeyEvent(NSWindow *receiver, NSEvent *event);

/// Returns YES when Chromium's hidden BrowserNativeWidgetWindow attempts to order
/// onscreen (anything other than NSWindowOut). Shaar hosts all tabs in ShaarPageHostWindow
/// and must never surface Chromium's chrome-framed browser window.
FOUNDATION_EXPORT BOOL ARCShaarShouldSuppressHiddenBrowserOrder(NSWindowOrderingMode place);

/// Pre-warms the closing-window order deferral hook on the host window class so the
/// first close does not pay an Objective-C method cache flush during order-out.
FOUNDATION_EXPORT void ARCPrepareClosingWindowOrderDeferral(NSWindow *window) NS_SWIFT_UI_ACTOR;

/// Orders out immediately. Run the returned notification after WindowServer removal,
/// before ending the first page. A window ordered back in reports its own visibility.
FOUNDATION_EXPORT void (^ _Nullable ARCOrderOutClosingWindow(NSWindow *window))(void) NS_SWIFT_UI_ACTOR;

/// Gives every key press to `handler` before AppKit has it. YES means that the key is used up.
/// AppKit drops keys before it asks event monitors while a window goes into fullscreen.
FOUNDATION_EXPORT void ARCHandleKeysBeforeAppKit(
    Class applicationClass, BOOL (NS_SWIFT_UI_ACTOR ^handler)(NSEvent *event));

/// Keeps Shaar behind another app that the person has gone to. A page may bring its tab forward
/// for five seconds after a click. Chromium then activates the app for its hidden browser window,
/// unless that window says that it does not depend on the app being active.
///
/// Chromium activates Shaar in the same way after a click on a website's notification. The person
/// asks for Shaar with that click, so it still comes forward.
@interface ARCActivationGuard : NSObject
/// Whether the person has just left Shaar or the last input was from an AI agent, and no
/// notification was used since.
@property(nonatomic, readonly) BOOL keepsShaarBehind;
/// Whether the person clicked a website notification within the activation window.
@property(nonatomic, readonly) BOOL hasRecentNotificationClick;
- (instancetype)initWithClock:(NSTimeInterval (^)(void))clock
                    isInFront:(BOOL (^)(void))isInFront NS_DESIGNATED_INITIALIZER;
- (void)watchApplicationWithCenter:(NSNotificationCenter *)center;
- (void)guardWindowClass:(nullable Class)windowClass;
- (void)watchNotificationDelegateClass:(nullable Class)delegateClass;
- (void)recordAgentInput;
- (void)clearAgentInput;
- (void)setHasActiveAgentTabs:(BOOL)hasActiveAgentTabs;
@end

FOUNDATION_EXPORT ARCActivationGuard *_Nullable ARCShaarActivationGuard(void);

/// Returns YES when a borderless top-level Chromium status surface (such as the
/// screen-sharing notification bar at NSStatusWindowLevel) must not become key or
/// main window, so browser shortcuts and page typing stay with the browser window.
FOUNDATION_EXPORT BOOL ARCShaarShouldSuppressStatusSurfaceFocus(NSWindow *window);

/// Runs cleanup on the current thread and invokes onExit exactly once, enforcing a hard timeout
/// cap on a background watchdog queue so stalled teardown never hangs process exit.
FOUNDATION_EXPORT void ARCRunWithHardCap(
    NSTimeInterval timeoutSeconds, dispatch_block_t cleanup, dispatch_block_t onExit);

NS_ASSUME_NONNULL_END
