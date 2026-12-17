// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Testing

@testable import ArcusisBrowser
@testable import ShaarVerification

@Suite struct ExtensionUpdateProbeEvidenceTests {
  private let id = String(repeating: "a", count: 32)

  private func installed(_ version: String) -> [ManagedExtension] {
    [
      ManagedExtension(
        id: id, name: "Shaar extension update probe", version: version, description: "",
        enabled: false, mayDisable: true, permissions: [], hostPermissions: [])
    ]
  }

  @Test func passesOnlyOnceTheExpectedVersionIsInstalled() {
    #expect(
      ExtensionUpdateProbeEvidence.evaluate(
        installed: [], extensionID: id, expectedVersion: "2.0", windowsHidden: true) == .waiting)
    #expect(
      ExtensionUpdateProbeEvidence.evaluate(
        installed: installed("1.0"), extensionID: id, expectedVersion: "2.0", windowsHidden: true)
        == .waiting)
    #expect(
      ExtensionUpdateProbeEvidence.evaluate(
        installed: installed("2.0"), extensionID: id, expectedVersion: "2.0", windowsHidden: true)
        == .passed)
  }

  @Test func aVisibleWindowFailsTheProbe() {
    #expect(
      ExtensionUpdateProbeEvidence.evaluate(
        installed: installed("2.0"), extensionID: id, expectedVersion: "2.0", windowsHidden: false)
        == .failed("A window became visible during the probe."))
  }
}
