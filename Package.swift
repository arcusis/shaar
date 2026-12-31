// swift-tools-version: 6.2
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import PackageDescription

// Sparkle lives in the app bundle's Frameworks directory.
let bundleFrameworksLinkerSettings: [LinkerSetting] = [
  .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
]

// SHAAR_DISTRIBUTION=appstore builds the Mac App Store variant, which has no Sparkle at all.
// Unset or "developerid" is the self-updating Developer ID build. bundle-app.sh reads the same
// variable, so the binary and the bundle always agree.
let distributionName = ProcessInfo.processInfo.environment["SHAAR_DISTRIBUTION"] ?? "developerid"
if !["developerid", "appstore"].contains(distributionName) {
  fatalError("SHAAR_DISTRIBUTION must be developerid or appstore, not \(distributionName).")
}
let appStoreDistribution = distributionName == "appstore"
var distributionSwiftSettings: [SwiftSetting] = []
var sparklePackages: [Package.Dependency] = [
  .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1")
]
var sparkleProducts: [Target.Dependency] = [.product(name: "Sparkle", package: "Sparkle")]
// The part of the app that answers the tool. The App Store variant is built without it.
var agentControlProducts: [Target.Dependency] = ["ShaarAgentProtocol"]
// The tests of the app also let the code of the tool talk to the app.
var agentControlTestProducts: [Target.Dependency] = [
  "ShaarAgentProtocol", "ShaarCLI", "AgentTestSupport",
]
// The command line tool for AI control. The App Store variant is built without it.
var cliProducts: [Product] = [.executable(name: "shaar", targets: ["ShaarCLI"])]
var cliTargets: [Target] = [
  .executableTarget(
    name: "ShaarCLI",
    dependencies: ["ShaarAgentProtocol"]),
  .testTarget(
    name: "ShaarCLITests", dependencies: ["ShaarAgentProtocol", "ShaarCLI", "AgentTestSupport"]),
]
if appStoreDistribution {
  distributionSwiftSettings.append(.define("SHAAR_APPSTORE"))
  sparklePackages = []
  sparkleProducts = []
  agentControlProducts = []
  agentControlTestProducts = []
  cliProducts = []
  cliTargets = []
}

let appDependencies: [Target.Dependency] =
  ["BrowserCore", "ChromiumBridge", "InspectorScripts", "ShaarEngineABI", "ShaarEngineC"]
  + sparkleProducts
  + agentControlProducts

let verificationBuild =
  ProcessInfo.processInfo.environment["SHAAR_PACKAGE_VERIFICATION_BUILD"] == "1"
var chromiumBridgeCxxSettings: [CXXSetting] = [.unsafeFlags(["-fobjc-arc"])]
if verificationBuild {
  chromiumBridgeCxxSettings.append(.define("SHAAR_VERIFICATION"))
}

let package = Package(
  name: "ArcusisBrowser",
  defaultLocalization: "en",
  platforms: [.macOS("26.0")],
  products: [.executable(name: "ArcusisBrowser", targets: ["Shaar"])] + cliProducts,
  dependencies: sparklePackages,
  targets: [
    .target(
      name: "BrowserCore",
      dependencies: ["CSQLite"],
      exclude: [
        "Resources/Core.xcstrings", "Resources/Bridge.xcstrings", "Resources/Shell.xcstrings",
        "Resources/Settings.xcstrings", "Resources/Panels.xcstrings",
        "Resources/Inspector.xcstrings", "Resources/InspectorDetails.xcstrings",
        "Resources/InspectorTools.xcstrings",
      ],
      resources: [.process("Resources")],
      swiftSettings: distributionSwiftSettings,
      plugins: [.plugin(name: "CompileLocalizations")]),
    .plugin(
      name: "CompileLocalizations", capability: .buildTool(), path: "Plugins/CompileLocalizations"),
    .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),
    .target(
      name: "ChromiumBridge",
      publicHeadersPath: "include",
      cxxSettings: chromiumBridgeCxxSettings,
      linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("Security")]
    ),
    .target(name: "InspectorScripts"),
    .target(name: "ShaarAgentProtocol"),
    .target(name: "ShaarEngineABI"),
    .target(name: "ShaarEngineC", publicHeadersPath: "include"),
    .target(
      name: "ChromiumBridgeVerification",
      dependencies: ["ChromiumBridge"],
      path: "Sources/ChromiumBridgeVerification",
      publicHeadersPath: "include",
      cxxSettings: [.unsafeFlags(["-fobjc-arc"])],
      linkerSettings: [.linkedFramework("AppKit"), .unsafeFlags(["-Xlinker", "-ObjC"])]
    ),
    .target(
      name: "ArcusisBrowser",
      dependencies: appDependencies,
      resources: [.copy("Resources/InspectorAudit")],
      swiftSettings: distributionSwiftSettings),
    .executableTarget(
      name: "Shaar", dependencies: ["ArcusisBrowser"],
      linkerSettings: bundleFrameworksLinkerSettings),
    // Engine probes. They use app internals through @testable import, so release builds of this
    // target need -enable-testing: build it with `bundle-app.sh --with-engine --verification`.
    .executableTarget(
      name: "ShaarVerification",
      dependencies: [
        "ArcusisBrowser", "BrowserCore", "ChromiumBridge", "ChromiumBridgeVerification",
        "ShaarEngineABI", "BrowserTestSupport",
      ],
      linkerSettings: bundleFrameworksLinkerSettings),
    .target(name: "BrowserTestSupport", dependencies: ["BrowserCore"], path: "Tests/TestSupport"),
    .target(
      name: "AgentTestSupport", dependencies: ["ShaarAgentProtocol"],
      path: "Tests/AgentTestSupport"),
    .testTarget(
      name: "BrowserCoreTests", dependencies: ["BrowserCore", "BrowserTestSupport", "CSQLite"],
      resources: [.copy("Fixtures/BrowserImport")],
      swiftSettings: distributionSwiftSettings),
    .testTarget(
      name: "BrowserAppTests",
      dependencies: [
        "ArcusisBrowser", "BrowserCore", "BrowserTestSupport", "ChromiumBridge",
        "ChromiumBridgeVerification", "InspectorScripts", "ShaarEngineABI", "ShaarEngineC",
      ] + agentControlTestProducts,
      resources: [.copy("Snapshots/InspectorAI"), .copy("Fixtures/zerm-link-v1-samples.json")],
      swiftSettings: distributionSwiftSettings),
    .testTarget(
      name: "ShaarVerificationTests",
      dependencies: [
        "ArcusisBrowser", "BrowserCore", "BrowserTestSupport", "ChromiumBridge",
        "ChromiumBridgeVerification", "ShaarEngineC", "ShaarVerification",
      ]),
    .testTarget(name: "ShaarEngineABITests", dependencies: ["ShaarEngineABI"]),
    .testTarget(
      name: "ShaarAgentProtocolTests", dependencies: ["ShaarAgentProtocol", "AgentTestSupport"]),
  ] + cliTargets
)
