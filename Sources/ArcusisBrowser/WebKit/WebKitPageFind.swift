// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import WebKit

extension WebKitPage {
  /// Selects the next match. A changed query looks from the current match again.
  func find(_ query: String, forward: Bool, found: @escaping (Bool) -> Void) {
    guard findQuery != nil, findQuery != query else {
      findQuery = query
      return selectMatch(of: query, forward: forward, found: found)
    }
    findQuery = query
    changeSelection("collapseToStart") { [weak self] in
      self?.selectMatch(of: query, forward: forward, found: found)
    }
  }

  func stopFinding() {
    guard findQuery != nil else { return }
    findQuery = nil
    changeSelection("removeAllRanges") {}
  }

  private func selectMatch(of query: String, forward: Bool, found: @escaping (Bool) -> Void) {
    let options = WKFindConfiguration()
    options.backwards = !forward
    view.find(query, configuration: options) { found($0.matchFound) }
  }

  private func changeSelection(_ call: String, then next: @escaping () -> Void) {
    let script = "{ const s = getSelection(); if (s && s.rangeCount) s.\(call)(); }"
    view.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in next() }
  }
}
