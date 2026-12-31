// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

struct WebShareSheet: View {
  let request: WebShareRequest
  let store: BrowserStore
  var pasteboard: NSPasteboard = .general
  @State private var anchor = WebShareAnchor()

  private var model: SharePanelModel {
    SharePanelModel(webShare: request, favicon: store.favicon(forPage: request.tabID))
  }

  var body: some View {
    let model = self.model
    SharePanel(
      model: model,
      actions: SharePanelActions(
        copyLink: {
          Self.copy(request, model: model, store: store, pasteboard: pasteboard)
        },
        performTarget: { target in
          Self.performTarget(target, request: request, model: model, store: store, anchor: anchor)
        },
        showMore: {
          Self.finish(
            request, store: store, anchor: anchor, items: model.sharingItems, subject: model.subject
          )
        },
        close: {
          store.resolveWebShare(request.id, outcome: .cancelled)
        }
      )
    )
    .background { WebShareAnchorView(anchor: anchor).allowsHitTesting(false) }
    .background(Color(nsColor: .windowBackgroundColor))
    .onDisappear { anchor.cancel() }
  }

  @MainActor
  static func copy(
    _ request: WebShareRequest, model: SharePanelModel, store: BrowserStore,
    pasteboard: NSPasteboard = .general
  ) {
    guard store.canPresentWebShare(request) else {
      store.resolveWebShare(request.id, outcome: .cancelled)
      return
    }
    let copied: Bool
    if model.hasSharedURL {
      copied = store.copyURL(model.rawURL, to: pasteboard)
    } else {
      pasteboard.clearContents()
      copied = pasteboard.setString(model.copyText, forType: .string)
    }
    store.resolveWebShare(request.id, outcome: copied ? .shared : .cancelled)
  }

  @MainActor
  static func performTarget(
    _ target: ShareQuickTarget,
    request: WebShareRequest,
    model: SharePanelModel,
    store: BrowserStore,
    anchor: WebShareAnchor,
    resolver: @MainActor (ShareQuickTarget, [Any]) -> NSSharingService? = SharePanel.resolveService
  ) {
    guard anchor.presentationGate.begin() else { return }
    guard store.canPresentWebShare(request),
      let service = resolver(target, model.sharingItems)
    else {
      anchor.presentationGate.finish()
      store.resolveWebShare(request.id, outcome: .cancelled)
      return
    }
    let runner = WebShareServiceRunner(service: service, subject: model.subject)
    runner.outcome.onFinish = { [weak anchor] shared in
      anchor?.serviceRunner = nil
      anchor?.presentationGate.finish()
      let outcome: WebShareOutcome = shared ? .shared : .cancelled
      store.resolveWebShare(request.id, outcome: outcome)
    }
    anchor.serviceRunner = runner
    runner.perform(withItems: model.sharingItems)
  }

  /// Shows the system picker only for a visible window. A hidden window cancels.
  @MainActor
  static func finish(
    _ request: WebShareRequest, store: BrowserStore, anchor: WebShareAnchor,
    items: [Any]? = nil, subject: String? = nil
  ) {
    guard anchor.presentationGate.begin() else { return }
    guard store.canPresentWebShare(request) else {
      anchor.presentationGate.finish()
      store.resolveWebShare(request.id, outcome: .cancelled)
      return
    }
    guard let view = anchor.view, view.window?.isVisible == true else {
      anchor.presentationGate.finish()
      store.resolveWebShare(request.id, outcome: .cancelled)
      return
    }
    let picker = WebShareSystemPicker(items: items ?? request.sharingItems, subject: subject)
    picker.outcome.onFinish = { shared in
      anchor.presentationGate.finish()
      let outcome: WebShareOutcome = shared ? .shared : .cancelled
      store.resolveWebShare(request.id, outcome: outcome)
    }
    anchor.picker = picker
    picker.show(from: view)
  }
}

struct WebShareSheetContent: View {
  static let headingTraits: AccessibilityTraits = .isHeader
  let request: WebShareRequest
  let onCancel: () -> Void
  let onShare: () -> Void

  var body: some View {
    SharePanel(
      model: SharePanelModel(webShare: request),
      actions: SharePanelActions(
        copyLink: onShare,
        performTarget: { _ in onShare() },
        showMore: onShare,
        close: onCancel
      )
    )
    .background(Color(nsColor: .windowBackgroundColor))
  }
}

@MainActor
final class WebShareAnchor {
  weak var view: NSView?
  var picker: WebShareSystemPicker?
  var serviceRunner: WebShareServiceRunner?
  var openPanel: (() -> Void)?
  let presentationGate = WebSharePresentationGate()

  func cancel() {
    picker?.close()
    picker = nil
    serviceRunner?.cancel()
    serviceRunner = nil
    presentationGate.finish()
  }
}

@MainActor
final class WebShareServiceRunner: NSObject, @MainActor NSSharingServiceDelegate,
  @MainActor NSCloudSharingServiceDelegate
{
  let service: NSSharingService
  private let subject: String?
  let outcome = WebShareOutcomeGate()

  init(service: NSSharingService, subject: String? = nil) {
    self.service = service
    self.subject = subject
    super.init()
  }

  func perform(withItems items: [Any]) {
    if let subject { service.subject = subject }
    service.delegate = self
    service.perform(withItems: items)
  }

  func cancel() {
    service.delegate = nil
    outcome.finish(false)
  }

  func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
    outcome.finish(true)
  }

  func sharingService(
    _ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error
  ) {
    outcome.finish(false)
  }

  func sharingService(
    _ sharingService: NSSharingService, didCompleteForItems items: [Any], error: Error?
  ) {
    outcome.finish(error == nil)
  }
}

@MainActor
final class WebSharePresentationGate {
  private(set) var isActive = false

  func begin() -> Bool {
    guard !isActive else { return false }
    isActive = true
    return true
  }

  func finish() {
    isActive = false
  }
}

struct WebShareAnchorView: NSViewRepresentable {
  let anchor: WebShareAnchor

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    anchor.view = view
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    anchor.view = nsView
  }
}

@MainActor
final class WebShareSystemPicker: NSObject, @MainActor NSSharingServicePickerDelegate,
  @MainActor NSCloudSharingServiceDelegate
{
  let picker: NSSharingServicePicker
  private let subject: String?
  let outcome = WebShareOutcomeGate()
  private(set) var isClosed = false

  init(items: [Any], subject: String? = nil) {
    picker = NSSharingServicePicker(items: items)
    self.subject = subject
    super.init()
  }

  func show(from view: NSView, rect: NSRect? = nil) {
    picker.delegate = self
    picker.show(relativeTo: rect ?? view.bounds, of: view, preferredEdge: .minY)
  }

  func close() {
    guard !isClosed else { return }
    isClosed = true
    picker.close()
    outcome.finish(false)
  }

  func sharingServicePicker(
    _ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?
  ) {
    outcome.chooseService(available: service != nil)
  }

  func sharingServicePicker(
    _ sharingServicePicker: NSSharingServicePicker, delegateFor service: NSSharingService
  ) -> NSSharingServiceDelegate? {
    if let subject { service.subject = subject }
    return self
  }

  func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
    outcome.finish(true)
  }

  func sharingService(
    _ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error
  ) {
    outcome.finish(false)
  }

  func sharingService(
    _ sharingService: NSSharingService, didCompleteForItems items: [Any], error: Error?
  ) {
    outcome.finish(error == nil)
  }
}

@MainActor
final class WebShareOutcomeGate {
  var onFinish: ((Bool) -> Void)?
  private var isFinished = false

  func chooseService(available: Bool) {
    if !available { finish(false) }
  }

  func finish(_ shared: Bool) {
    guard !isFinished else { return }
    isFinished = true
    onFinish?(shared)
    onFinish = nil
  }
}
