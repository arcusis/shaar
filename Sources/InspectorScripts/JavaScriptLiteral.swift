// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Embeds Swift values in generated JavaScript source.
public enum JavaScriptLiteral {
  /// Encodes a string as a JavaScript string literal. A string always encodes; the empty
  /// literal is only a defensive fallback so callers never need to force-unwrap.
  public static func string(_ value: String) -> String {
    guard let data = try? JSONEncoder().encode(value),
      let literal = String(data: data, encoding: .utf8)
    else { return "\"\"" }
    return literal
  }
}
