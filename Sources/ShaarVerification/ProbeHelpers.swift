// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation

struct ProbeArgumentFailure: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

extension [String] {
  /// The launch argument that follows a flag.
  func requiredValue(after flag: String) throws -> String {
    guard let index = firstIndex(of: flag), indices.contains(index + 1) else {
      throw ProbeArgumentFailure("Missing \(flag).")
    }
    return self[index + 1]
  }
}

/// Polls every 100 ms and looks once more after the last pause.
@MainActor
func waitUntil(seconds: Double, _ condition: () -> Bool) async -> Bool {
  for _ in 0..<Int(seconds * 10) {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(100))
  }
  return condition()
}

extension ARCChromiumRuntime {
  /// The script's result as the engine returns it, in JSON.
  @MainActor
  func scriptResult(in tab: String, _ script: String) async -> String? {
    await withCheckedContinuation { continuation in
      evaluate(inTabID: tab, script: script) {
        continuation.resume(returning: $0)
      }
    }
  }

  /// The script's result, parsed. A single value such as a string or a number is accepted.
  @MainActor
  func scriptValue(in tab: UUID, _ script: String) async -> Any? {
    let json = await scriptResult(in: tab.uuidString, script)
    guard let data = json?.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
  }
}

/// Writes a report file. A failure leaves no file, which the runner reports.
func writeJSON(_ value: [String: Any], to url: URL) {
  guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted])
  else { return }
  try? data.write(to: url, options: .atomic)
}

/// A probe that writes its report whether its checks pass or not.
@MainActor
protocol ReportingProbe {
  var checks: [String] { get }
  func exercise() async throws
  func report(error: Error?) throws
}

extension ReportingProbe {
  func run() async throws -> [String] {
    do {
      try await exercise()
      try report(error: nil)
      return checks
    } catch {
      try? report(error: error)
      throw error
    }
  }
}
