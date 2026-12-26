// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Observation

/// The capsule observes only the total. Page content belongs inside the user-opened popover.
@MainActor @Observable
final class LocalhostErrorPillState {
  struct Incident: Identifiable {
    enum Kind { case exception, error, warning, request }
    var id = UUID()
    let kind: Kind
    let message: String
    var stack: [TabPanelEvent.Details.Frame] = []
    var requestID: String?
    var status: Int?
    var method: String?
    var url: String?
    var occurrences = 1

    var details: String {
      ([message] + stack.map { "\($0.function) \($0.source)" }).joined(separator: "\n")
    }
  }

  private(set) var count = 0
  private(set) var incidents: [Incident] = []
  @ObservationIgnored var lease: TabPanelLeaseCenter.Lease?
  @ObservationIgnored private var localRequests: [String: (url: String, method: String?)] = [:]

  func receive(_ event: TabPanelEvent) {
    let data = event.details
    switch event.kind {
    case .exception, .consoleCall:
      let kind: Incident.Kind
      if event.kind == .exception {
        kind = .exception
      } else {
        switch data.level {
        case "error": kind = .error
        case "warn", "warning": kind = .warning
        default: return
        }
      }
      record(
        .init(
          kind: kind, message: data.text ?? InspectorToolsL10n.string("Unknown script error"),
          stack: data.stack ?? []))
    case .request:
      guard let id = data.requestID, let address = data.url else { return }
      localRequests[id] = nil
      if Self.isLocal(address), localRequests.count < 512 {
        localRequests[id] = (DeveloperPageModel.redactedReportPageURL(address), data.method)
      }
    case .response, .failed:
      let pending = data.requestID.flatMap { localRequests[$0] }
      let status: Int?
      if event.kind == .response {
        guard let code = data.status, (500..<600).contains(code) else { return }
        status = Int(code)
      } else {
        guard pending != nil else { return }
        status = nil
      }
      if let id = data.requestID { localRequests[id] = nil }
      guard data.text != "net::ERR_ABORTED", let address = data.url ?? pending?.url,
        Self.isLocal(address)
      else { return }
      let url = DeveloperPageModel.redactedReportPageURL(address)
      let method = data.method ?? pending?.method
      let summary = [method, url, status.map(String.init) ?? data.text].compactMap { $0 }
        .joined(separator: " ")
      record(
        .init(
          kind: .request, message: summary, stack: data.stack ?? [],
          requestID: data.requestID, status: status, method: method, url: url))
    case .finished:
      if let id = data.requestID { localRequests[id] = nil }
    case .dropped:
      localRequests.removeAll()
    default: return
    }
  }

  private func record(_ incident: Incident) {
    count += 1
    var latest = incident
    if let index = incidents.firstIndex(where: {
      $0.message == incident.message && $0.stack.first == incident.stack.first
    }) {
      let previous = incidents.remove(at: index)
      latest.id = previous.id
      latest.occurrences = previous.occurrences + 1
    } else if incidents.count == 30 {
      incidents.removeFirst()
    }
    incidents.append(latest)
  }

  private static func isLocal(_ address: String) -> Bool {
    guard let url = URL(string: address) else { return false }
    return DevelopmentPage.detect(url: url).isDevelopmentPage
  }

  func dismiss() {
    count = 0
    incidents.removeAll()
  }

  func reset() {
    dismiss()
    localRequests.removeAll()
  }

  isolated deinit { lease?.cancel() }
}
