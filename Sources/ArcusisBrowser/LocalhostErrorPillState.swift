// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Observation

/// Keep only request identifiers. Never render page-controlled text or URLs in browser chrome.
@MainActor @Observable
final class LocalhostErrorPillState {
  private(set) var count = 0
  @ObservationIgnored var lease: TabPanelLeaseCenter.Lease?
  @ObservationIgnored private var localRequests: Set<String> = []

  func receive(_ event: TabPanelEvent) {
    let data = event.details
    switch event.kind {
    case .exception: break
    case .request:
      guard let id = data.requestID, let address = data.url else { return }
      localRequests.remove(id)
      if Self.isLocal(address), localRequests.count < 512 { localRequests.insert(id) }
      return
    case .response:
      guard let status = data.status, (500..<600).contains(status),
        data.url.map(Self.isLocal) ?? (data.requestID.map(localRequests.contains) == true)
      else { return }
      if let id = data.requestID { localRequests.remove(id) }
    case .failed:
      guard let id = data.requestID, localRequests.remove(id) != nil,
        data.text != "net::ERR_ABORTED"
      else { return }
    case .finished:
      if let id = data.requestID { localRequests.remove(id) }
      return
    case .dropped:
      localRequests.removeAll()
      return
    default: return
    }
    count += 1
  }

  private static func isLocal(_ address: String) -> Bool {
    guard let url = URL(string: address) else { return false }
    return DevelopmentPage.detect(url: url).isDevelopmentPage
  }

  func dismiss() { count = 0 }

  func reset() {
    dismiss()
    localRequests.removeAll()
  }

  isolated deinit { lease?.cancel() }
}
