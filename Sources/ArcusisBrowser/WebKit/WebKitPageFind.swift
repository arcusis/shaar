// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import WebKit

extension WebKitPage {
  /// Selects the next match. A changed query looks from the current match again.
  func find(_ query: String, forward: Bool, found: @escaping (Bool, CGRect?) -> Void) {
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

  private func selectMatch(
    of query: String, forward: Bool, found: @escaping (Bool, CGRect?) -> Void
  ) {
    let options = WKFindConfiguration()
    options.backwards = !forward
    view.find(query, configuration: options) { [weak self] result in
      guard result.matchFound, let self else {
        found(result.matchFound, nil)
        return
      }
      self.activeSelectionRect { rect in found(true, rect) }
    }
  }

  private func activeSelectionRect(_ completion: @escaping (CGRect?) -> Void) {
    let script = """
      (() => {
        const s = getSelection();
        if (!s || !s.rangeCount) return null;
        const r = s.getRangeAt(0).getBoundingClientRect();
        return [r.x, r.y, r.width, r.height];
      })()
      """
    view.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
      guard case .success(let value) = result,
        let numbers = value as? [Double], numbers.count == 4
      else {
        completion(nil)
        return
      }
      completion(CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]))
    }
  }

  private func changeSelection(_ call: String, then next: @escaping () -> Void) {
    let script = "{ const s = getSelection(); if (s && s.rangeCount) s.\(call)(); }"
    view.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in next() }
  }
}
