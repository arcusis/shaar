// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Looks until the condition holds, and says whether it did. A slow machine only makes the wait
/// longer. Use a fixed wait only before a check that something has not happened.
/// The condition is not `async` on purpose: a plain closure would then leave the main actor.
@MainActor
public func eventually(
  within limit: Duration = .seconds(30), _ condition: () throws -> Bool
) async rethrows -> Bool {
  let deadline = ContinuousClock.now + limit
  while try !condition() {
    guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return true
}
