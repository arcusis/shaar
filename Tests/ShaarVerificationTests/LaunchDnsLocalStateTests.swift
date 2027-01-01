// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridgeVerification
import Foundation
import XCTest

final class LaunchDnsLocalStateTests: XCTestCase {
  private func prepare(_ initial: [String: Any]? = nil) throws -> [String: Any] {
    let directory = FileManager.default.temporaryDirectory.appending(
      path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "Local State")
    if let initial {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
      try JSONSerialization.data(withJSONObject: initial).write(to: file)
    }
    XCTAssertTrue(ARCProbePrepareLaunchLocalState(directory))
    let data = try Data(contentsOf: file)
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  func testSeedsOnlyMissingResolverChoice() throws {
    let fresh = try prepare()
    XCTAssertEqual(fresh["async_dns"] as? [String: Bool], ["enabled": false])
    let existing = try prepare(["async_dns": ["keep": true]])
    XCTAssertEqual(existing["async_dns"] as? [String: Bool], ["enabled": false, "keep": true])
    for enabled in [true, false] {
      let choice = ["enabled": enabled]
      let state = try prepare(["async_dns": choice])
      XCTAssertEqual(state["async_dns"] as? [String: Bool], choice)
    }
    let malformed = try prepare(["async_dns": "custom"])
    XCTAssertEqual(malformed["async_dns"] as? String, "custom")
  }

  func testLeavesSecureDnsConfigurationAlone() throws {
    for mode in ["automatic", "secure"] {
      let settings = ["mode": mode, "templates": "https://dns.example/dns-query"]
      let state = try prepare(["dns_over_https": settings])
      XCTAssertNil(state["async_dns"])
      XCTAssertEqual(state["dns_over_https"] as? [String: String], settings)
    }
  }

  func testSkipsSeedingForEachPolicyKey() throws {
    let defaults = UserDefaults.standard
    let domain = UserDefaults.argumentDomain
    let original = defaults.volatileDomain(forName: domain)
    defer { defaults.setVolatileDomain(original, forName: domain) }
    let policies: [String: Any] = [
      "BuiltInDnsClientEnabled": false,
      "DnsOverHttpsMode": "secure",
      "DnsOverHttpsTemplates": "https://dns.example/dns-query",
    ]
    for (key, value) in policies {
      var arguments = original
      arguments[key] = value
      defaults.setVolatileDomain(arguments, forName: domain)
      XCTAssertNil(try prepare()["async_dns"], key)
    }
  }
}
