// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

struct DesktopCaptureListing: Equatable {
  var sources: [DesktopCaptureSource]
  var note: String?
  var error: String?
}

struct DesktopCaptureSettingsAction: Equatable {
  let title: String
  let destination: URL
}

enum DesktopCaptureCatalog {
  static let screenAccessNote =
    "Screen Recording access is unavailable. Check Privacy & Security settings."
  static let screenEnumerationNote = "Screen sources could not be loaded. Try again."
  static let emptySources = "No sharing sources match this request."

  static func settingsAction(for message: String?) -> DesktopCaptureSettingsAction? {
    guard message == screenAccessNote, let destination = MacPermission.screenRecording.settingsURL
    else { return nil }
    return DesktopCaptureSettingsAction(
      title: PanelsL10n.string("Open Settings"), destination: destination)
  }

  static func settingsAction(for listing: DesktopCaptureListing) -> DesktopCaptureSettingsAction? {
    settingsAction(for: listing.note ?? listing.error)
  }

  static func allowedSources(
    _ sources: [DesktopCaptureSource], for request: DesktopCaptureRequest
  ) -> [DesktopCaptureSource] {
    var seen: Set<String> = []
    return sources.filter {
      guard DesktopCaptureSource.kind(forToken: $0.id) == $0.kind, request.allows($0.kind),
        request.offersOwnTab || !$0.isRequestingTab
      else { return false }
      return seen.insert($0.id).inserted
    }
  }

  static func windowName(owner: String?, title: String?) -> String {
    let owner = owner?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let title = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return switch (owner.isEmpty, title.isEmpty) {
    case (false, false): "\(owner) — \(title)"
    case (false, true): owner
    case (true, false): title
    case (true, true): PanelsL10n.string("Window")
    }
  }

  static func tabSources(
    session: BrowserSession, profileID: UUID, requestingTabID: UUID,
    isRunning: (UUID) -> Bool = { _ in true }
  ) -> [DesktopCaptureSource] {
    var requesting: [DesktopCaptureSource] = []
    var others: [DesktopCaptureSource] = []
    var seen: Set<UUID> = []

    for space in session.spaces where space.profileID == profileID {
      for tab in space.tabs
      where NavigationInput.isWebURL(tab.url) && isRunning(tab.id) && seen.insert(tab.id).inserted {
        let source = tabSource(for: tab, requestingTabID: requestingTabID)
        if tab.id == requestingTabID {
          requesting.append(source)
        } else {
          others.append(source)
        }
      }
    }

    if !session.favoritePages.isEmpty {
      var profileByFavoriteID: [UUID: UUID] = [:]
      profileByFavoriteID.reserveCapacity(session.favorites.count)
      for favorite in session.favorites where profileByFavoriteID[favorite.id] == nil {
        profileByFavoriteID[favorite.id] = favorite.profileID
      }
      for page in session.favoritePages
      where profileByFavoriteID[page.favoriteID] == profileID
        && NavigationInput.isWebURL(page.tab.url) && isRunning(page.tab.id)
        && seen.insert(page.tab.id).inserted
      {
        let source = tabSource(for: page.tab, requestingTabID: requestingTabID)
        if page.tab.id == requestingTabID {
          requesting.append(source)
        } else {
          others.append(source)
        }
      }
    }

    return requesting + others
  }

  private static func tabSource(
    for tab: BrowserTab, requestingTabID: UUID
  ) -> DesktopCaptureSource {
    let title = tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = title.isEmpty ? tab.url.host() ?? tab.url.absoluteString : title
    return DesktopCaptureSource(
      id: "tab:\(tab.id.uuidString):0", name: name, kind: .tab,
      isRequestingTab: tab.id == requestingTabID)
  }

  /// The entries that open the picker of macOS stand after the asking tab and before all others.
  static func withSystemChoices(
    _ tabs: [DesktopCaptureSource]
  ) -> [DesktopCaptureSource] {
    let choices = [
      DesktopCaptureSource(
        id: DesktopCaptureSource.anyWindow, name: PanelsL10n.string("Window…"), kind: .window),
      DesktopCaptureSource(
        id: DesktopCaptureSource.anyScreen, name: PanelsL10n.string("Entire Screen…"),
        kind: .display),
    ]
    var requesting: [DesktopCaptureSource] = []
    var others: [DesktopCaptureSource] = []
    others.reserveCapacity(tabs.count)
    for tab in tabs {
      if tab.isRequestingTab {
        requesting.append(tab)
      } else {
        others.append(tab)
      }
    }
    return requesting + choices + others
  }

  static func listing(
    tabs: [DesktopCaptureSource], screens: [DesktopCaptureSource], screenAccessFailed: Bool,
    screenEnumerationFailed: Bool = false
  ) -> DesktopCaptureListing {
    let sources = tabs + screens
    if sources.isEmpty {
      let message: String
      if screenEnumerationFailed {
        message = screenEnumerationNote
      } else {
        message = screenAccessFailed ? screenAccessNote : emptySources
      }
      return DesktopCaptureListing(sources: [], note: nil, error: message)
    }
    return DesktopCaptureListing(
      sources: sources,
      note: screenAccessFailed
        ? screenAccessNote : (screenEnumerationFailed ? screenEnumerationNote : nil),
      error: nil)
  }
}

extension BrowserStore {
  /// The tabs a page may share. A tab that sleeps or was not opened yet has nothing to show.
  func tabsToShare(for request: DesktopCaptureRequest) -> [DesktopCaptureSource] {
    let stores = [self, storeWithMoreTabs?()].compactMap { $0 }
    return stores.flatMap { store in
      DesktopCaptureCatalog.tabSources(
        session: store.session, profileID: request.profileID, requestingTabID: request.tabID,
        isRunning: store.hasRunningPage)
    }
  }

  private func hasRunningPage(_ tabID: UUID) -> Bool {
    !sleepingTabIDs.contains(tabID) && engine?.liveTabs.contains(tabID) != false
  }
}
