// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser

@MainActor
struct AlertHelperRegistrationTests {
  private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private var framework: URL { root.appending(path: "Chromium Framework.framework") }
  private var version: URL { framework.appending(path: "Versions/159") }
  private var helper: URL { version.appending(path: "Helpers/Shaar Helper (Aperitif Alerts).app") }

  private func installHelper(identifier: String = "com.arcusis.shaar.helper.aperitif.alerts") throws
  {
    let contents = helper.appending(path: "Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: framework.appending(path: "Versions/Current").path, withDestinationPath: "159")
    let info = try PropertyListSerialization.data(
      fromPropertyList: ["CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL"],
      format: .xml, options: 0)
    try info.write(to: contents.appending(path: "Info.plist"))
  }

  @Test(arguments: [Int32(0), -1])
  func refreshesOnlyTheBundledAlertHelperOnce(status: Int32) throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try installHelper()
    var calls = 0
    NativeBrowserHost.registerAlertHelper(in: framework) { url, update in
      calls += 1
      #expect(url.path == helper.resolvingSymlinksInPath().path)
      #expect(update)
      return status
    }
    #expect(calls == 1)
  }

  private func expectNoRegistration() {
    NativeBrowserHost.registerAlertHelper(in: framework) { _, _ in
      Issue.record("Unexpected alert helper registration")
      return 0
    }
  }

  @Test func skipsMissingAndMisidentifiedHelpers() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    expectNoRegistration()
    try installHelper(identifier: "com.arcusis.shaar.helper.aperitif.renderer")
    expectNoRegistration()
  }

  @Test func ignoresAHelperOutsideTheFramework() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try installHelper()
    let outside = root.appending(path: helper.lastPathComponent)
    try FileManager.default.moveItem(at: helper, to: outside)
    try FileManager.default.createSymbolicLink(at: helper, withDestinationURL: outside)
    expectNoRegistration()
  }
}
