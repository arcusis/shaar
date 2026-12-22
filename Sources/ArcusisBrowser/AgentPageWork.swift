// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  /// Work on a page away from the main thread. A page can be so large that the windows of Shaar would
  /// stand still meanwhile.
  enum AgentPageWork {
    @concurrent static func run<Value: Sendable>(
      _ work: @Sendable () throws -> Value
    ) async rethrows -> Value {
      try work()
    }
  }
#endif
