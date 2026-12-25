// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Checks on text that arrives with a request from the engine.
enum EngineRequestText {
  /// A frame token is 32 hexadecimal digits.
  static func isFrameToken(_ value: String) -> Bool {
    guard value.utf8.count == 32 else { return false }
    return value.unicodeScalars.allSatisfy {
      (48...57).contains(Int($0.value)) || (65...70).contains(Int($0.value))
        || (97...102).contains(Int($0.value))
    }
  }

  /// These reorder the letters around them, so shown text could read as something else.
  static func isBidirectionalControl(_ scalar: Unicode.Scalar) -> Bool {
    let value = scalar.value
    return value == 0x061C || value == 0x200E || value == 0x200F
      || (0x202A...0x202E).contains(value) || (0x2066...0x206F).contains(value)
  }
}
