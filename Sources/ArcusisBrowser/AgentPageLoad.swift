// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  @MainActor
  enum AgentPatience {
    /// Looks until something is so. False if the time is up.
    static func wait(
      _ patience: Duration, until isSo: @MainActor () throws -> Bool
    ) async throws -> Bool {
      let end = ContinuousClock.now + patience
      while !(try isSo()) {
        guard .now < end else { return false }
        try await Task.sleep(for: .milliseconds(50))
      }
      return true
    }
  }
#endif
