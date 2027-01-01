// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// Why a request never reaches the user. The raw value is for logs.
enum ConsentRejection: String {
  case notConsent = "not a consent request"
  case pageCrashed = "page crashed"
  case pageChanged = "page or profile is no longer selected"
  case queueFull = "too many waiting requests"
  case alreadyQueued = "already waiting"
}

extension BrowserStore {
  var installationRequests: [ExtensionInstallRequest] {
    consentRequests.compactMap {
      if case .extensionInstall(let request) = $0 { return request }
      return nil
    }
  }

  var websitePermissionRequests: [WebsitePermissionRequest] {
    consentRequests.compactMap {
      if case .websitePermission(let request) = $0 { return request }
      return nil
    }
  }

  var leaveQuestions: [JavaScriptDialogRequest] {
    consentRequests.compactMap {
      if case .javascriptDialog(let request) = $0, request.kind == .beforeUnload { return request }
      return nil
    }
  }

  var externalAppRequests: [ExternalAppRequest] {
    consentRequests.compactMap {
      if case .externalApp(let request) = $0 { return request }
      return nil
    }
  }

  var deviceChooserRequests: [DeviceChooserRequest] {
    consentRequests.compactMap {
      if case .deviceChooser(let request) = $0 { return request }
      return nil
    }
  }

  @discardableResult
  func requestInstallation(_ request: ExtensionInstallRequest) -> Bool {
    enqueueConsent(.extensionInstall(request))
  }

  func resolveInstallation(_ id: String, accepted: Bool) {
    resolveConsent("install-\(id)", accepted: accepted)
  }

  @discardableResult
  func requestWebsitePermission(_ request: WebsitePermissionRequest) -> Bool {
    enqueueConsent(.websitePermission(request))
  }

  @discardableResult
  func requestDesktopCapture(_ request: DesktopCaptureRequest) -> Bool {
    if request.isBoundToDocument { return enqueueConsent(.desktopCapture(request)) }
    guard request.matches(session),
      permissionFrames[request.tabID] == nil || permissionFrames[request.tabID] == request.frameID,
      permissionFrameOrigins[request.tabID] == nil
        || permissionFrameOrigins[request.tabID] == request.requestingOrigin,
      rendererFailures[request.tabID] == nil
    else { return false }
    guard enqueueConsent(.desktopCapture(request)) else { return false }
    rememberPermissionFrame(
      request.tabID, frameID: request.frameID, origin: request.requestingOrigin)
    return true
  }

  @discardableResult
  func requestWebShare(_ request: WebShareRequest) -> Bool {
    guard webShareRequestIsCurrent(request) else { return false }
    return enqueueConsent(.webShare(request))
  }

  private func webShareRequestIsCurrent(_ request: WebShareRequest) -> Bool {
    guard let frameID = permissionFrames[request.tabID],
      let origin = permissionFrameOrigins[request.tabID],
      request.matches(session, frameID: frameID, origin: origin)
    else { return false }
    return true
  }

  func canPresentWebShare(_ request: WebShareRequest) -> Bool {
    sheet?.id == request.sheetID
      && presentedConsentID == request.sheetID
      && webShareRequestIsCurrent(request)
      && rendererFailures[request.tabID] == nil
  }

  @discardableResult
  func requestPrint(_ request: PrintRequest) -> Bool {
    guard printRequestIsCurrent(request) else { return false }
    return enqueueConsent(.print(request))
  }

  @discardableResult
  func requestJavaScriptDialog(_ request: JavaScriptDialogRequest) -> Bool {
    guard request.matches(session) else { return false }
    return enqueueConsent(.javascriptDialog(request))
  }

  func resolveJavaScriptDialog(_ id: String, accepted: Bool, input: String?) {
    let sheetID = "javascript-dialog-\(id)"
    guard let request = consentRequests.first(where: { $0.id == sheetID }),
      case .javascriptDialog(let dialog) = request
    else { return }
    let presented = sheet?.id == sheetID && presentedConsentID == sheetID
    consentRequests.removeAll { $0.id == sheetID }
    if presentedConsentID == sheetID { presentedConsentID = nil }
    if presented { sheet = nil }
    let isCurrent =
      presented && dialog.matches(session)
      && rendererFailures[dialog.tabID] == nil
    let allowed = isCurrent && accepted
    if dialog.kind == .beforeUnload && !allowed { pageStays(dialog.tabID) }
    // The engine answers Leave for this prompt and every other one of the quit, and dismisses them.
    if allowed && dialog.isUpdateRelaunch && onInstallUpdateAnyway?() == true {
      presentNextConsent()
      return
    }
    onJavaScriptDialogDecision?(id, allowed, allowed ? input : nil)
    presentNextConsent()
  }

  /// Answers Leave to every open question of this profile, also to those that wait unseen. The
  /// user has already confirmed that everything of the profile goes.
  func leavePages(ofProfile profileID: UUID) {
    let questions = leaveQuestions.filter { $0.profileID == profileID }
    let sheetIDs = Set(questions.map(\.sheetID))
    consentRequests.removeAll { sheetIDs.contains($0.id) }
    if let presented = presentedConsentID, sheetIDs.contains(presented) {
      presentedConsentID = nil
      sheet = nil
    }
    for question in questions { onJavaScriptDialogDecision?(question.id, true, nil) }
    presentNextConsent()
  }

  /// The user kept the page, or its question ended without an answer.
  func pageStays(_ id: UUID) {
    requestedTabCloses.remove(id)
    onPageStays?(id)
  }

  /// Takes a dialog away that was answered elsewhere. A page that is left stays on its way out.
  func dismissJavaScriptDialog(_ id: String, leavesPage: Bool = false) {
    let sheetID = "javascript-dialog-\(id)"
    guard let request = consentRequests.first(where: { $0.id == sheetID }),
      case .javascriptDialog(let dialog) = request
    else { return }
    consentRequests.removeAll { $0.id == sheetID }
    if presentedConsentID == sheetID {
      presentedConsentID = nil
      sheet = nil
    }
    if dialog.kind == .beforeUnload && !leavesPage { pageStays(dialog.tabID) }
    presentNextConsent()
  }

  private func printRequestIsCurrent(_ request: PrintRequest) -> Bool {
    guard let frameID = permissionFrames[request.tabID],
      let origin = permissionFrameOrigins[request.tabID]
    else { return false }
    return request.matches(session, frameID: frameID, origin: origin)
  }

  func cancelPrintsInvalidatedByFrame(for tabID: UUID) {
    let staleIDs = consentRequests.compactMap { request -> String? in
      guard case .print(let printRequest) = request,
        printRequest.tabID == tabID,
        !printRequestIsCurrent(printRequest)
      else { return nil }
      return request.id
    }
    for id in staleIDs {
      resolveConsent(id, accepted: false)
    }
  }

  func resolvePrint(_ id: String, accepted: Bool) {
    let sheetID = "print-\(id)"
    guard let request = consentRequests.first(where: { $0.id == sheetID }),
      case .print(let printRequest) = request
    else { return }
    let presented = sheet?.id == sheetID && presentedConsentID == sheetID
    consentRequests.removeAll { $0.id == sheetID }
    if presentedConsentID == sheetID { presentedConsentID = nil }
    if presented { sheet = nil }
    let allow =
      presented && accepted
      && printRequestIsCurrent(printRequest)
      && rendererFailures[printRequest.tabID] == nil
    onPrintDecision?(id, allow)
    presentNextConsent()
  }

  func resolveWebShare(_ id: String, outcome: WebShareOutcome) {
    let sheetID = "web-share-\(id)"
    guard let request = consentRequests.first(where: { $0.id == sheetID }),
      case .webShare(let share) = request
    else { return }
    let presented = sheet?.id == sheetID && presentedConsentID == sheetID
    consentRequests.removeAll { $0.id == sheetID }
    if presentedConsentID == sheetID { presentedConsentID = nil }
    if presented { sheet = nil }
    let accepted =
      presented
      && outcome == .shared
      && webShareRequestIsCurrent(share)
      && rendererFailures[share.tabID] == nil
    onWebShareDecision?(id, accepted ? .shared : .cancelled)
    presentNextConsent()
  }

  func resolveDesktopCapture(_ id: String, sourceID: String?, sharesSound: Bool = false) {
    let sheetID = "desktop-capture-\(id)"
    guard let request = consentRequests.first(where: { $0.id == sheetID }),
      case .desktopCapture(let capture) = request
    else { return }
    let presented = sheet?.id == sheetID && presentedConsentID == sheetID
    consentRequests.removeAll { $0.id == sheetID }
    if presentedConsentID == sheetID { presentedConsentID = nil }
    if presented { sheet = nil }
    var validSource: String?
    if let sourceID,
      DesktopCaptureSource.isValidToken(sourceID),
      desktopCaptureSources[id]?.contains(sourceID) == true,
      let sourceKind = DesktopCaptureSource.kind(forToken: sourceID), capture.allows(sourceKind)
    {
      validSource = sourceID
    }
    let valid =
      presented
      && desktopCaptureRequestIsCurrent(capture)
      && rendererFailures[capture.tabID] == nil
    onDesktopCaptureDecision?(id, valid ? validSource : nil, sharesSound)
    desktopCaptureSources[id] = nil
    presentNextConsent()
  }

  func setDesktopCaptureSources(_ sourceIDs: [String], for id: String) {
    guard consentRequests.contains(where: { $0.id == "desktop-capture-\(id)" }),
      sourceIDs.allSatisfy(DesktopCaptureSource.isValidToken)
    else { return }
    desktopCaptureSources[id] = Set(sourceIDs)
  }

  func dismissDesktopCapture(_ id: String) {
    let sheetID = "desktop-capture-\(id)"
    guard consentRequests.contains(where: { $0.id == sheetID }) else { return }
    consentRequests.removeAll { $0.id == sheetID }
    desktopCaptureSources[id] = nil
    if presentedConsentID == sheetID {
      presentedConsentID = nil
      if sheet?.id == sheetID { sheet = nil }
    }
    presentNextConsent()
  }

  func cancelDesktopCaptures(for tabID: UUID) {
    let requestIDs = consentRequests.compactMap { request -> String? in
      guard case .desktopCapture(let capture) = request, capture.tabID == tabID else { return nil }
      return capture.id
    }
    for requestID in requestIDs {
      resolveDesktopCapture(requestID, sourceID: nil)
    }
  }

  func rememberPermissionFrame(_ tabID: UUID, frameID: String, origin: URL? = nil) {
    permissionFrames[tabID] = frameID
    permissionFrameOrigins[tabID] = origin
    cancelWebSharesInvalidatedByFrame(for: tabID)
    cancelDesktopCapturesInvalidatedByFrame(for: tabID)
    cancelPrintsInvalidatedByFrame(for: tabID)
  }

  func forgetPermissionFrame(_ tabID: UUID, matching frameID: String?) {
    guard permissionFrames[tabID] == frameID else { return }
    let usedByAcceptedShare = consentRequests.contains { request in
      guard case .webShare(let share) = request else { return false }
      return share.tabID == tabID && share.frameID == frameID
    }
    let usedByPendingPrint = consentRequests.contains { request in
      guard case .print(let print) = request else { return false }
      return print.tabID == tabID && print.frameID == frameID
    }
    guard !usedByAcceptedShare, !usedByPendingPrint else { return }
    permissionFrames[tabID] = nil
    permissionFrameOrigins[tabID] = nil
    cancelWebSharesInvalidatedByFrame(for: tabID)
    cancelDesktopCapturesInvalidatedByFrame(for: tabID)
  }

  func cancelWebSharesInvalidatedByFrame(for tabID: UUID) {
    let staleIDs = consentRequests.compactMap { request -> String? in
      guard case .webShare(let share) = request,
        share.tabID == tabID,
        !webShareRequestIsCurrent(share)
      else { return nil }
      return share.id
    }
    for id in staleIDs {
      resolveWebShare(id, outcome: .cancelled)
    }
  }

  private func cancelDesktopCapturesInvalidatedByFrame(for tabID: UUID) {
    let staleIDs = consentRequests.compactMap { request -> String? in
      guard case .desktopCapture(let capture) = request, capture.tabID == tabID,
        !capture.isBoundToDocument, !desktopCaptureRequestIsCurrent(capture)
      else { return nil }
      return capture.id
    }
    for id in staleIDs {
      resolveDesktopCapture(id, sourceID: nil)
    }
  }

  func websitePermissionIsCurrent(_ request: WebsitePermissionRequest) -> Bool {
    guard request.matches(session), rendererFailures[request.tabID] == nil else { return false }
    guard let frameID = request.frameID, !request.isBoundToDocument else { return true }
    return permissionFrames[request.tabID] == frameID
  }

  private func desktopCaptureRequestIsCurrent(_ request: DesktopCaptureRequest) -> Bool {
    if request.isBoundToDocument { return request.matches(session) }
    guard let frameID = permissionFrames[request.tabID],
      let origin = permissionFrameOrigins[request.tabID]
    else { return false }
    return request.matches(session, frameID: frameID, origin: origin)
  }

  func resolveWebsitePermission(_ id: String, accepted: Bool) {
    resolveWebsitePermission(id, decision: accepted ? .allow : .dismiss)
  }

  func resolveWebsitePermission(_ id: String, decision: WebsitePermissionDecision) {
    let sheetID = "permission-\(id)"
    guard let request = consentRequests.first(where: { $0.id == sheetID }),
      case .websitePermission(let permission) = request
    else { return }
    let presented = sheet?.id == sheetID && presentedConsentID == sheetID
    consentRequests.removeAll { $0.id == sheetID }
    if presentedConsentID == sheetID { presentedConsentID = nil }
    if presented { sheet = nil }
    let effective: WebsitePermissionDecision =
      presented && websitePermissionIsCurrent(permission) ? decision : .dismiss
    onWebsitePermissionDecision?(permission.id, effective)
    presentNextConsent()
  }

  @discardableResult
  func requestExternalApp(_ request: ExternalAppRequest) -> Bool {
    enqueueConsent(.externalApp(request))
  }

  func externalAppRequestIsCurrent(_ request: ExternalAppRequest) -> Bool {
    guard case .externalApp(let presented) = sheet, presented == request else { return false }
    return presentedConsentID == sheet?.id && request.canOpen && request.matches(session)
      && rendererFailures[request.tabID] == nil && externalAppRequests.contains(request)
  }

  func resolveExternalApp(_ id: String, accepted: Bool) {
    resolveConsent("external-\(id)", accepted: accepted)
  }

  @discardableResult
  func requestDeviceChooser(_ request: DeviceChooserRequest) -> Bool {
    enqueueConsent(.deviceChooser(request))
  }

  @discardableResult
  func requestHTTPAuth(_ request: HTTPAuthRequest) -> Bool {
    enqueueConsent(.httpAuth(request))
  }

  func resolveHTTPAuth(_ request: HTTPAuthRequest, username: String?, password: String?) {
    let sheetID = request.sheetID
    guard consentRequests.contains(where: { $0.id == sheetID }) else { return }
    let presented = sheet?.id == sheetID && presentedConsentID == sheetID
    consentRequests.removeAll { $0.id == sheetID }
    if presentedConsentID == sheetID { presentedConsentID = nil }
    if presented { sheet = nil }
    let accepted = presented && request.matches(session) && username != nil && password != nil
    onHTTPAuthDecision?(request, accepted ? username : nil, accepted ? password : nil)
    presentNextConsent()
  }

  func dismissHTTPAuth(_ id: String) {
    let sheetID = "http-auth-\(id)"
    guard consentRequests.contains(where: { $0.id == sheetID }) else { return }
    consentRequests.removeAll { $0.id == sheetID }
    if presentedConsentID == sheetID {
      presentedConsentID = nil
      if sheet?.id == sheetID { sheet = nil }
    }
    presentNextConsent()
  }

  func dismissHTTPAuth(forTabID tabID: UUID) {
    let ids = consentRequests.compactMap { request -> String? in
      guard case .httpAuth(let auth) = request, auth.tabID == tabID else { return nil }
      return auth.sheetID
    }
    guard !ids.isEmpty else { return }
    consentRequests.removeAll { ids.contains($0.id) }
    if let presentedConsentID, ids.contains(presentedConsentID) {
      self.presentedConsentID = nil
      if sheet?.id == presentedConsentID { sheet = nil }
    }
    presentNextConsent()
  }

  func resolveDeviceChooser(_ id: String, optionID: String?) {
    let sheetID = "chooser-\(id)"
    guard let request = consentRequests.first(where: { $0.id == sheetID }),
      case .deviceChooser(let chooser) = request
    else { return }
    let presented = sheet?.id == sheetID && presentedConsentID == sheetID
    consentRequests.removeAll { $0.id == sheetID }
    if presentedConsentID == sheetID { presentedConsentID = nil }
    if presented { sheet = nil }
    onDeviceChooserDecision?(
      chooser, grantedDeviceOptionID(chooser, optionID: optionID, presented: presented))
    presentNextConsent()
  }

  func updateDeviceChooser(_ request: DeviceChooserRequest) -> Bool {
    guard let index = consentRequests.firstIndex(where: { $0.id == request.sheetID }),
      case .deviceChooser(let current) = consentRequests[index],
      current.matches(session), request.matches(session), current.transport == request.transport,
      current.origin == request.origin
    else { return false }
    consentRequests[index] = .deviceChooser(request)
    if sheet?.id == request.sheetID { sheet = .deviceChooser(request) }
    return true
  }

  func dismissDeviceChooserFromEngine(_ id: String) {
    let sheetID = "chooser-\(id)"
    guard consentRequests.contains(where: { $0.id == sheetID }) else { return }
    consentRequests.removeAll { $0.id == sheetID }
    if presentedConsentID == sheetID {
      presentedConsentID = nil
      if sheet?.id == sheetID { sheet = nil }
    }
    presentNextConsent()
  }

  private func grantedDeviceOptionID(
    _ chooser: DeviceChooserRequest, optionID: String?, presented: Bool
  ) -> String? {
    guard presented, chooser.matches(session), rendererFailures[chooser.tabID] == nil,
      chooser.canGrant, let optionID
    else { return nil }
    guard chooser.options.contains(where: { $0.optionID == optionID }) else { return nil }
    return optionID
  }

  @discardableResult
  func requestSavePrompt(_ request: SavePromptRequest) -> Bool {
    guard let request = request.boundToCurrentPage(in: session, inPrivateWindow: isPrivate) else {
      return false
    }
    if savePrompt?.id == request.id { return savePrompt == request }
    guard savePrompt == nil, request.matches(session, inPrivateWindow: isPrivate) else {
      return false
    }
    guard let pageURL = session.selectedPage?.tab.url,
      let cleanedPageURL = cleanedSavePromptPageURL(pageURL)
    else { return false }
    dismissCommand()
    dismissPageFind()
    savePromptPageURL = cleanedPageURL
    savePrompt = request
    return true
  }

  func resolveSavePrompt(_ id: String, decision: SavePromptRequest.Decision) {
    guard let request = savePrompt, request.id == id else { return }
    savePrompt = nil
    savePromptPageURL = nil
    let matches = request.matches(session, inPrivateWindow: isPrivate)
    onSavePromptDecision?(id, request.decision(decision, matchesSession: matches))
  }

  /// A Save click on another tab would reach Chromium as a silent dismiss.
  /// Leaving the requesting tab consumes the offer immediately.
  func dismissSavePromptIfSelectionLeft(_ previous: BrowserSession) {
    guard !dismissingSavePrompt, let prompt = savePrompt else { return }
    let selected = session.selectedPage?.tab.id
    guard selected != previous.selectedPage?.tab.id, prompt.tabID != selected else { return }
    dismissingSavePrompt = true
    resolveSavePrompt(prompt.id, decision: .ignore)
    dismissingSavePrompt = false
  }

  func dismissSavePromptIfPageChanged(_ tabID: UUID) {
    guard !dismissingSavePrompt, let prompt = savePrompt, prompt.tabID == tabID else { return }
    let currentPageURL = session.page(forTabID: tabID)?.tab.url
    let currentPageMatches = currentPageURL.flatMap(cleanedSavePromptPageURL) == savePromptPageURL
    guard !prompt.matches(session, inPrivateWindow: isPrivate) || !currentPageMatches else {
      return
    }
    dismissingSavePrompt = true
    resolveSavePrompt(prompt.id, decision: .ignore)
    dismissingSavePrompt = false
  }

  private func cleanedSavePromptPageURL(_ url: URL) -> URL? {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return nil
    }
    components.user = nil
    components.password = nil
    components.query = nil
    components.fragment = nil
    return components.url
  }

  /// Clears a prompt Chromium already finished. Does not send another decision.
  func dismissSavePrompt(_ id: String) {
    guard savePrompt?.id == id else { return }
    savePrompt = nil
    savePromptPageURL = nil
  }

  /// True while another sheet covers the window and an install request waits behind it.
  var installWaitsBehindSheet: Bool {
    guard let sheet else { return false }
    return installationRequests.contains { BrowserSheet.extensionInstall($0).id != sheet.id }
  }

  func consentRejection(for request: BrowserSheet) -> ConsentRejection? {
    guard request.isConsent, let tab = request.tabID else { return .notConsent }
    if rendererFailures[tab] != nil { return .pageCrashed }
    if !request.stays(in: session) { return .pageChanged }
    // Counted for each tab, so that tabs in the background never keep out the one in front.
    let isFull = consentRequests.count(where: { $0.tabID == tab }) >= 10
    if isFull && !request.asksToLeave { return .queueFull }
    if consentRequests.contains(where: { $0.id == request.id }) { return .alreadyQueued }
    return nil
  }

  private func enqueueConsent(_ request: BrowserSheet) -> Bool {
    guard consentRejection(for: request) == nil else { return false }
    consentRequests.append(request)
    guard request.matches(session) else { return true }
    dismissCommand()
    dismissPageFind()
    presentNextConsent()
    return true
  }

  func resolveConsent(_ id: String, accepted: Bool) {
    guard let request = consentRequests.first(where: { $0.id == id }) else { return }
    let presented = sheet?.id == id && presentedConsentID == id
    let allow: Bool
    switch request {
    case .externalApp(let external):
      allow = accepted && externalAppRequestIsCurrent(external)
    case .websitePermission(let permission):
      allow = accepted && presented && websitePermissionIsCurrent(permission)
    default:
      allow =
        accepted && presented && request.matches(session)
        && request.tabID.map { rendererFailures[$0] == nil } == true
    }
    consentRequests.removeAll { $0.id == id }
    if presentedConsentID == id { presentedConsentID = nil }
    if presented { sheet = nil }
    switch request {
    case .extensionInstall(let request): onInstallDecision?(request.id, allow)
    case .websitePermission(let request):
      onWebsitePermissionDecision?(request.id, allow ? .allow : .dismiss)
    case .desktopCapture(let request):
      desktopCaptureSources[request.id] = nil
      onDesktopCaptureDecision?(request.id, nil, false)
    case .webShare(let request): onWebShareDecision?(request.id, .cancelled)
    case .print(let request): onPrintDecision?(request.id, false)
    case .javascriptDialog(let request):
      if request.kind == .beforeUnload { pageStays(request.tabID) }
      onJavaScriptDialogDecision?(request.id, request.kind == .alert, nil)
    case .externalApp(let request): onExternalAppDecision?(request.id, allow)
    case .deviceChooser(let request): onDeviceChooserDecision?(request, nil)
    case .httpAuth(let request): onHTTPAuthDecision?(request, nil, nil)
    case .space, .downloads, .folder, .recentlyClosed, .library, .bookmarkEditor, .browserImport:
      break
    }
    presentNextConsent()
  }

  private var nextConsent: BrowserSheet? {
    consentRequests.first { $0.matches(session) }
  }

  func presentNextConsent() {
    guard !isCheckingLeaveQuestion else { return }
    while sheet == nil, let request = nextConsent {
      if case .javascriptDialog(let dialog) = request, dialog.kind == .beforeUnload {
        // Returning the window can lay out SwiftUI synchronously. A published sheet
        // would take the keyboard before we know whether this window may have it.
        isCheckingLeaveQuestion = true
        let allowed = mayShowLeaveQuestion(dialog.tabID)
        isCheckingLeaveQuestion = false
        guard sheet == nil else { return }
        if nextConsent?.id != request.id { continue }
        guard allowed else { return }
      }
      presentConsent(request)
      return
    }
  }

  private func presentConsent(_ request: BrowserSheet) {
    presentedConsentID = request.id
    sheet = request
    if case .extensionInstall = request {
      presentedSheetWasExtensionInstall = true
      onExtensionInstallSheetPresented?()
    }
    consentDidAppear()
  }

  func consentDidAppear() { consentShownAt = now() }

  /// A question can come up under a click that was meant for the page or for a tab.
  /// A click counts as a yes only after the person had a moment to see the question.
  var consentTakesYes: Bool {
    consentShownAt.map { now() - $0 >= .milliseconds(500) } ?? false
  }

  /// A question that outlives a change of tabs is put away without an answer while another tab
  /// is in front, and comes back with its own tab.
  func showConsentOfTabInFront() {
    if let id = presentedConsentID,
      let request = consentRequests.first(where: { $0.id == id }), !request.matches(session)
    {
      presentedConsentID = nil
      if sheet?.id == id { sheet = nil }
    }
    let isBack = consentRequests.contains { $0.isBoundToDocument && $0.matches(session) }
    if isBack { presentNextConsent() }
  }

  func sheetDidDismiss() {
    // The report of an old sheet can come when the next question is already on screen.
    guard sheet == nil else { return }
    let wasExtensionInstall = presentedSheetWasExtensionInstall
    presentedSheetWasExtensionInstall = false
    if let id = presentedConsentID { resolveConsent(id, accepted: false) }
    presentNextConsent()
    if wasExtensionInstall && sheet == nil {
      onExtensionInstallSheetDismissed?()
    }
  }
}
