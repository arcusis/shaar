// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct ExtensionConsentTests {
  @Test func consentSectionTitlesAreVoiceOverHeadings() {
    #expect(ExtensionConsent.headingTraits == .isHeader)
  }

  private func storeWithPage() -> BrowserStore {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://chromewebstore.google.com/example")!))
    return store
  }

  @Test func consentShowsEffectiveHostAccessAndKnownScope() {
    let values = ExtensionConsentPermissions.displayValues(
      permissions: ["storage"], hostPermissions: ["https://example.com/*"], complete: true)
    #expect(values == ["storage", "Site access: https://example.com/*"])
    #expect(!values.contains(ExtensionConsentPermissions.unknownAccess))
  }

  @Test func consentMarksMissingOrIncompleteHostScopeAsUnknown() {
    let missing = ExtensionConsentPermissions.displayValues(
      permissions: [], hostPermissions: nil, complete: false)
    #expect(missing == [ExtensionConsentPermissions.unknownAccess])
    let incomplete = ExtensionConsentPermissions.displayValues(
      permissions: [], hostPermissions: ["<all_urls>"], complete: false)
    #expect(incomplete.contains("Site access: <all_urls>"))
    #expect(incomplete.contains(ExtensionConsentPermissions.unknownAccess))
  }

  @Test func unknownAccessWarningWrapsInFullAtNaturalSheetSize() throws {
    let store = storeWithPage()
    let space = store.session.selectedSpace
    let tab = try #require(space.selectedTabID)
    let source = try #require(space.selectedTab?.url)
    let browserExtension = try #require(
      BrowserExtension(
        id: String(repeating: "a", count: 32), name: "Dark Reader", version: "4.9.100"))
    // Use two permission rows so ScrollView stays at minHeight (75pt) and reproduces the VStack squeeze.
    let install = try #require(
      ExtensionInstallRequest(
        id: "install-unknown", profileID: space.profileID, tabID: tab,
        sourceURL: source, browserExtension: browserExtension, kind: .install,
        permissions: [
          "Read and change all your data on all websites",
          ExtensionConsentPermissions.unknownAccess,
        ]))
    let view = ExtensionConsent(store: store, request: install)
      .environment(\.colorScheme, .light)

    let warningText = PanelsL10n.string(
      "Browser engine did not provide a complete site access list. Extension may access sites not listed above."
    )
    let sheetController = NSHostingController(rootView: view)
    let sheetSize = sheetController.sizeThatFits(in: CGSize(width: 460, height: 768))
    #expect(sheetSize.height < 768)

    // Compare the sheet's height with the warning wrapped vs forced to a single line
    // in the same 460pt sheet width (inner warning width = 460 - 40 outer - 24 inner = 396pt).
    let warningWidth: CGFloat = 396
    let singleLineWarningHeight = NSHostingController(
      rootView: Text(warningText).font(.callout).lineLimit(1)
        .frame(width: warningWidth, alignment: .leading)
    ).sizeThatFits(in: CGSize(width: warningWidth, height: 200)).height
    let wrappedWarningHeight = NSHostingController(
      rootView: Text(warningText).font(.callout).fixedSize(horizontal: false, vertical: true)
        .frame(width: warningWidth, alignment: .leading)
    ).sizeThatFits(in: CGSize(width: warningWidth, height: 200)).height
    #expect(wrappedWarningHeight > singleLineWarningHeight + 12)

    let compactStore = storeWithPage()
    let compactRequest = try #require(
      ExtensionInstallRequest(
        id: "install-known", profileID: space.profileID, tabID: tab,
        sourceURL: source, browserExtension: browserExtension, kind: .install,
        permissions: [
          "Read and change all your data on all websites",
          "Site access: https://example.com/*",
        ]))
    let compactController = NSHostingController(
      rootView: ExtensionConsent(store: compactStore, request: compactRequest)
        .environment(\.colorScheme, .light))
    let compactSize = compactController.sizeThatFits(in: CGSize(width: 460, height: 768))

    // Under tight vertical height (as in macOS sheet layout competing with the ScrollView),
    // the unknown-access warning must keep its full wrapped minimum height instead of shrinking
    // down to one line. Account for the outer VStack's 20pt inter-item spacing added with the card.
    let minSheetHeight = sheetController.sizeThatFits(in: CGSize(width: 460, height: 1)).height
    let minCompactHeight = compactController.sizeThatFits(in: CGSize(width: 460, height: 1)).height
    let warningBlockDelta = minSheetHeight - minCompactHeight
    let outerVStackSpacing: CGFloat = 20
    let chromeWithoutWarningText = NSHostingController(
      rootView: VStack(alignment: .leading, spacing: 8) {
        Label(PanelsL10n.string("Unknown access"), systemImage: "exclamationmark.triangle.fill")
          .font(.headline)
        Text(warningText).font(.callout).lineLimit(1)
        Toggle(PanelsL10n.string("I understand and want to continue"), isOn: .constant(false))
          .font(.callout)
      }
      .padding(12)
      .frame(width: 420, alignment: .leading)
    ).sizeThatFits(in: CGSize(width: 420, height: 400)).height
    let expectedExtra = wrappedWarningHeight - singleLineWarningHeight
    #expect(
      warningBlockDelta >= chromeWithoutWarningText + outerVStackSpacing + expectedExtra - 2,
      "minSheet=\(minSheetHeight) minCompact=\(minCompactHeight) sheet=\(sheetSize) compact=\(compactSize) delta=\(warningBlockDelta) singleBlock=\(chromeWithoutWarningText) extra=\(expectedExtra)"
    )

    // Also measure the orange-tinted warning card directly in an offscreen 460x575 sheet host.
    let hostSize = NSSize(width: 460, height: 575)
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: hostSize)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: hostSize), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.orderOut(nil)
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(hostSize.width), pixelsHigh: Int(hostSize.height),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    var orangeRows = 0
    for y in 0..<bitmap.pixelsHigh {
      var tintedColumns = 0
      for x in 40..<420 {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
        if color.redComponent - color.blueComponent >= 0.03 { tintedColumns += 1 }
      }
      if tintedColumns >= 200 { orangeRows += 1 }
    }
    #expect(
      CGFloat(orangeRows) >= chromeWithoutWarningText + expectedExtra - 2,
      "orangeRows=\(orangeRows) singleBlock=\(chromeWithoutWarningText) extra=\(expectedExtra)")
  }

  private func request(_ store: BrowserStore, id: String = "install1", profile: UUID? = nil) throws
    -> ExtensionInstallRequest
  {
    let space = store.session.selectedSpace
    let tab = try #require(space.selectedTabID)
    let source = try #require(space.selectedTab?.url)
    let browserExtension = try #require(
      BrowserExtension(id: String(repeating: "a", count: 32), name: "Example", version: "1.0"))
    return try #require(
      ExtensionInstallRequest(
        id: id, profileID: profile ?? space.profileID, tabID: tab,
        sourceURL: source, browserExtension: browserExtension,
        kind: .install, permissions: ["Read and change site data"]
      ))
  }

  @Test func cancellationResolvesExactlyOnceAndCannotLaterApprove() throws {
    let store = storeWithPage()
    var decisions: [Bool] = []
    store.onInstallDecision = { _, accepted in decisions.append(accepted) }
    let request = try request(store)
    #expect(store.requestInstallation(request))
    store.resolveInstallation(request.id, accepted: false)
    store.resolveInstallation(request.id, accepted: true)
    #expect(decisions == [false])
    #expect(store.installationRequests.isEmpty)
    #expect(store.sheet == nil)
  }

  @Test func dismissingNativeSheetCancelsItsRequestAndPresentsTheNextOne() throws {
    let store = storeWithPage()
    let first = try request(store)
    let second = try request(store, id: "install2")
    var decisions: [Bool] = []
    store.onInstallDecision = { _, accepted in decisions.append(accepted) }
    #expect(store.requestInstallation(first))
    #expect(store.requestInstallation(second))
    store.sheet = nil
    store.sheetDidDismiss()
    #expect(decisions == [false])
    if case .extensionInstall(let current) = store.sheet {
      #expect(current.id == second.id)
    } else {
      Issue.record("Next consent was not presented")
    }
    store.resolveInstallation(first.id, accepted: true)
    #expect(decisions == [false])
  }

  @Test func switchingProfilesCancelsConsentAndLateApprovalIsIgnored() throws {
    let store = storeWithPage()
    let request = try request(store)
    var decisions: [Bool] = []
    store.onInstallDecision = { _, accepted in decisions.append(accepted) }
    #expect(store.requestInstallation(request))
    store.cycleSpace(by: 1)
    store.resolveInstallation(request.id, accepted: true)
    #expect(decisions == [false])
    #expect(store.installationRequests.isEmpty)
  }

  @Test func pageNavigationInvalidatesTheOriginalConsent() throws {
    let store = storeWithPage()
    let request = try request(store)
    var decisions: [Bool] = []
    store.onInstallDecision = { _, accepted in decisions.append(accepted) }
    #expect(store.requestInstallation(request))
    store.nativeTabChanged(
      request.tabID, url: URL(string: "https://example.com/other")!, title: "Other")
    store.resolveInstallation(request.id, accepted: true)
    #expect(decisions == [false])
  }

  @Test func queuedConsentDoesNotReplaceSpaceEditorOrApproveUnseenRequest() throws {
    let store = storeWithPage()
    let request = try request(store)
    store.spaceEditor = .create
    var decisions: [Bool] = []
    store.onInstallDecision = { _, accepted in decisions.append(accepted) }
    #expect(store.requestInstallation(request))
    #expect(store.spaceEditor == .create)
    store.resolveInstallation(request.id, accepted: true)
    #expect(decisions == [false])
    #expect(store.spaceEditor == .create)
  }

  @Test func onlyPresentedRequestCanApproveAndQueuePreservesBothRequests() throws {
    let store = storeWithPage()
    let first = try request(store)
    let second = try request(store, id: "install2")
    var decisions: [String] = []
    store.onInstallDecision = { id, accepted in decisions.append("\(id):\(accepted)") }
    #expect(store.requestInstallation(first))
    #expect(store.requestInstallation(second))
    #expect(!store.requestInstallation(first))
    store.spaceEditor = .create
    #expect(store.spaceEditor == nil)
    store.resolveInstallation(first.id, accepted: true)
    store.presentNextConsent()
    store.resolveInstallation(second.id, accepted: false)
    #expect(decisions == ["install1:true", "install2:false"])
    #expect(store.installationRequests.isEmpty)
  }

  @Test func unknownProfileNeverGetsAConsentSheet() throws {
    let store = storeWithPage()
    let foreign = try request(store, profile: UUID())
    #expect(!store.requestInstallation(foreign))
    #expect(store.sheet == nil)
  }
}
