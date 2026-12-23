// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Looks until the condition holds, and says whether it did. A slow machine only makes the wait
/// longer: it gives up after the limit, but not before 100 looks. With all tests waiting for the
/// main actor, one look can take more than ten seconds. Use a fixed wait only before a check that
/// something has not happened.
/// The condition is not `async` on purpose: a plain closure would then leave the main actor.
@MainActor
public func eventually(
  within limit: Duration = .seconds(30), _ condition: () throws -> Bool
) async rethrows -> Bool {
  let deadline = ContinuousClock.now + limit
  var looks = 0
  while try !condition() {
    looks += 1
    guard looks < 100 || ContinuousClock.now < deadline, !Task.isCancelled else { return false }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return true
}
