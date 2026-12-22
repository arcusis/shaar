// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The seconds of the quickest of several runs. Other work on the machine can only make a run
/// slower, so the quickest one says most about the code.
public func fastestRun(of count: Int = 5, _ work: () throws -> Void) rethrows -> Double {
  let clock = ContinuousClock()
  var fastest = Duration.seconds(Int64.max)
  for _ in 0..<count { fastest = min(fastest, try clock.measure(work)) }
  return Double(fastest.components.seconds) + Double(fastest.components.attoseconds) / 1e18
}
