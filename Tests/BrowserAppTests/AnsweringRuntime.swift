// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation

/// The bridge with an engine that writes down what it is asked about open profiles.
@MainActor
final class AnsweringRuntime: ARCShaarRuntime {
  struct Request {
    let profile: String
    let operation: UInt32
    let payload: [String: Any]
  }

  private(set) var requests: [Request] = []
  /// The error, or the answer, for each profile.
  var failures: [String: NSError] = [:]
  var answer: [String: Any] = [:]

  init(openProfiles: [String]) {
    super.init()
    let handle = NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 1))
    let profiles = NSMutableDictionary()
    for profile in openProfiles { profiles[profile] = handle }
    setValue(profiles, forKey: "_shaarProfiles")
  }

  override var keepsHistoryForChosenTime: Bool { true }
  override var clearsRecentHistory: Bool { true }

  @objc(submitProfileID:operation:payload:completion:)
  private func answer(
    profile: String, operation: UInt32, payload: [String: Any],
    completion: ((NSDictionary?, NSError?) -> Void)?
  ) {
    requests.append(Request(profile: profile, operation: operation, payload: payload))
    let failure = failures[profile]
    completion?(failure == nil ? answerFromJSON : nil, failure)
  }

  /// The engine answers with JSON, whose numbers have no Swift type yet.
  private var answerFromJSON: NSDictionary? {
    let json = try? JSONSerialization.data(withJSONObject: answer)
    return json.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
  }
}
