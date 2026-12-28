// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation
import Testing

@Suite @MainActor
struct ChromiumPageHostSymbolTests {
  /// Only the version functions run. The remaining exports stand in for the engine's entry
  /// points so we can exercise dlopen and the required-symbol check without starting Chromium.
  private func framework(in root: URL, includeHost: Bool) throws -> URL {
    let framework = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let current = framework.appending(path: "Versions/Current", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
    let source = current.appending(path: "symbols.c")
    let binary = current.appending(path: "Chromium Framework")
    var exports = [
      "engine_create", "engine_run", "engine_request_quit", "engine_release", "profile_open",
      "window_open", "window_close", "window_host_resize", "window_native_window",
      "tab_open", "tab_close", "tab_favicon_png", "tab_host_view", "tab_view_attach",
      "tab_view_detach", "tab_view_focus", "submit",
    ]
    if includeHost { exports.append("window_host_view") }
    let definitions =
      [
        "unsigned shaar_abi_major(void) { return 1; }",
        "unsigned shaar_abi_minor(void) { return 7; }",
      ] + exports.map { "void shaar_\($0)(void) {}" }
    try definitions.joined(separator: "\n").write(to: source, atomically: true, encoding: .utf8)
    let compiler = Process()
    compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    compiler.arguments = ["clang", "-dynamiclib", source.path, "-o", binary.path]
    try compiler.run()
    compiler.waitUntilExit()
    try #require(compiler.terminationStatus == 0)
    return framework
  }

  @Test func lazyLoadingStillRequiresTheHostAndAllowsOptionalFeaturesToBeAbsent() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let incomplete = try framework(in: root, includeHost: false)
    #expect(throws: (any Error).self) { try ARCShaarRuntime(frameworkURL: incomplete) }
    let complete = try framework(in: root, includeHost: true)
    let runtime = try ARCShaarRuntime(frameworkURL: complete)
    #expect(!runtime.supportsNativePrint())
    #expect(!runtime.supportsSavePage())
    #expect(!runtime.supportsSeparatePageWindow())
    #expect(runtime.hostView(forWindowID: "missing") == nil)
  }
}
