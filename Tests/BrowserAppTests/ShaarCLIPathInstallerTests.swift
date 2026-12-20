// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Darwin
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Test @MainActor func aiAgentsSettingsSectionRequiresDeveloperIDChannelAndEngineSupport() {
  #expect(!DistributionChannel.appStore.includesAIControl)
  #expect(DistributionChannel.developerID.includesAIControl)
  #expect(!BrowserSettingsAIAgentsConfiguration().aiAgentsEngineSupported)

  #expect(
    !BrowserSettingsView.showsAIAgentsSection(
      channelIncludesAIControl: true, engineSupported: false))
  #expect(
    !BrowserSettingsView.showsAIAgentsSection(
      channelIncludesAIControl: false, engineSupported: true))
  #expect(
    !BrowserSettingsView.showsAIAgentsSection(
      channelIncludesAIControl: false, engineSupported: false))
  #expect(
    BrowserSettingsView.showsAIAgentsSection(
      channelIncludesAIControl: true, engineSupported: true))

  #expect(
    !BrowserSettingsSection.visibleSections(for: .appStore, engineSupported: true).contains(
      .aiAgents))
  #expect(
    !BrowserSettingsSection.visibleSections(for: .developerID, engineSupported: false).contains(
      .aiAgents))
  #expect(!BrowserSettingsSection.visibleSections(for: .developerID).contains(.aiAgents))
  #expect(
    BrowserSettingsSection.visibleSections(for: .developerID, engineSupported: true).contains(
      .aiAgents))

  #expect(
    BrowserSettingsSection.resolvedSection(.aiAgents, for: .developerID, engineSupported: false)
      == .general)
  #expect(
    BrowserSettingsSection.resolvedSection(.aiAgents, for: .appStore, engineSupported: true)
      == .general)
  #expect(
    BrowserSettingsSection.resolvedSection(.aiAgents, for: .developerID, engineSupported: true)
      == .aiAgents)
}

#if !SHAAR_APPSTORE
  import ShaarAgentProtocol

  private struct TemporaryCLIFixture {
    let rootURL: URL
    let homeURL: URL
    let bundleURL: URL
    let bundleCLIURL: URL
    let usrLocalBinURL: URL
    let homebrewBinURL: URL
    let etcPathsURL: URL
    let etcPathsDirURL: URL

    init() throws {
      rootURL =
        FileManager.default.temporaryDirectory
        .appending(path: "shaar-cli-installer-\(UUID().uuidString)", directoryHint: .isDirectory)
        .standardizedFileURL
      homeURL = rootURL.appending(path: "home", directoryHint: .isDirectory)
      bundleURL = rootURL.appending(path: "Applications/Shaar.app", directoryHint: .isDirectory)
      bundleCLIURL = bundleURL.appending(path: "Contents/MacOS/shaar")
      usrLocalBinURL = rootURL.appending(path: "usr-local-bin", directoryHint: .isDirectory)
      homebrewBinURL = rootURL.appending(path: "opt-homebrew-bin", directoryHint: .isDirectory)
      etcPathsURL = rootURL.appending(path: "etc/paths")
      etcPathsDirURL = rootURL.appending(path: "etc/paths.d", directoryHint: .isDirectory)

      try FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(
        at: bundleCLIURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.createDirectory(
        at: etcPathsDirURL, withIntermediateDirectories: true)
      try createExecutable(at: bundleCLIURL)
    }

    func cleanup() {
      try? FileManager.default.removeItem(at: rootURL)
    }

    func createExecutable(at url: URL) throws {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    var localBinCLIPath: String {
      homeURL.appending(path: ".local/bin/shaar").standardizedFileURL.path
    }

    var usrLocalCLIPath: String {
      usrLocalBinURL.appending(path: "shaar").standardizedFileURL.path
    }

    var homebrewCLIPath: String {
      homebrewBinURL.appending(path: "shaar").standardizedFileURL.path
    }

    func makeInstaller(
      bundleURL: URL? = nil,
      candidates: [ShaarCLIPathCandidate]? = nil,
      environmentPATH: String? = "/usr/bin:/bin",
      loginShell: String? = "/bin/zsh",
      allowTemporaryBundlePathForTesting: Bool = true,
      fileSystem: any ShaarCLIFileSystem = POSIXShaarCLIFileSystem()
    ) -> ShaarCLIPathInstaller {
      let defaultCandidates = [
        ShaarCLIPathCandidate(path: usrLocalCLIPath, requiresExistingDirectory: true),
        ShaarCLIPathCandidate(path: homebrewCLIPath, requiresExistingDirectory: true),
        ShaarCLIPathCandidate(
          path: localBinCLIPath, requiresExistingDirectory: false,
          relativeDirectoryComponents: [".local", "bin"]),
      ]
      return ShaarCLIPathInstaller(
        bundleURL: bundleURL ?? self.bundleURL,
        homeDirectoryURL: homeURL,
        candidates: candidates ?? defaultCandidates,
        environmentPATH: environmentPATH,
        etcPathsFile: etcPathsURL.path,
        etcPathsDirectory: etcPathsDirURL.path,
        loginShell: loginShell,
        allowTemporaryBundlePathForTesting: allowTemporaryBundlePathForTesting,
        fileSystem: fileSystem)
    }
  }

  /// Wraps `POSIXShaarCLIFileSystem` to inject a `renameItem` failure and verify temp cleanup.
  private struct FailingRenameFileSystem: ShaarCLIFileSystem {
    private let base = POSIXShaarCLIFileSystem()

    private struct FailingRenameDirectory: ShaarCLIDirectoryOperations {
      let inner: any ShaarCLIDirectoryOperations
      var directoryPath: String { inner.directoryPath }
      func entry(named name: String) -> ShaarCLIPathEntry { inner.entry(named: name) }
      func createSymlink(named name: String, toDestination target: String) throws {
        try inner.createSymlink(named: name, toDestination: target)
      }
      func renameItem(from sourceName: String, to destinationName: String) throws {
        let from = URL(fileURLWithPath: directoryPath).appending(path: sourceName).path
        let to = URL(fileURLWithPath: directoryPath).appending(path: destinationName).path
        throw ShaarCLIPathInstallerError.renameFailed(from: from, to: to, errnoCode: EIO)
      }
      func unlinkItem(named name: String) throws {
        try inner.unlinkItem(named: name)
      }
    }

    func entry(atPath path: String) -> ShaarCLIPathEntry { base.entry(atPath: path) }
    func isExecutableRegularFile(atPath path: String) -> Bool {
      base.isExecutableRegularFile(atPath: path)
    }
    func isWritableDirectory(atPath path: String) -> Bool {
      base.isWritableDirectory(atPath: path)
    }
    func withExistingDirectory<T>(
      atPath directoryPath: String, requireWritable: Bool,
      _ body: (any ShaarCLIDirectoryOperations) throws -> T
    ) throws -> T {
      try base.withExistingDirectory(
        atPath: directoryPath, requireWritable: requireWritable
      ) { dir in
        try body(FailingRenameDirectory(inner: dir))
      }
    }
    func withOwnedSubdirectory<T>(
      under baseDirectoryPath: String, components: [String], createIfMissing: Bool,
      requireWritable: Bool,
      _ body: (any ShaarCLIDirectoryOperations) throws -> T
    ) throws -> T {
      try base.withOwnedSubdirectory(
        under: baseDirectoryPath, components: components, createIfMissing: createIfMissing,
        requireWritable: requireWritable
      ) { dir in
        try body(FailingRenameDirectory(inner: dir))
      }
    }
    func readRegularFile(atPath path: String, maxBytes: Int) -> String? {
      base.readRegularFile(atPath: path, maxBytes: maxBytes)
    }
    func listDirectory(atPath path: String) -> [String] { base.listDirectory(atPath: path) }
  }

  /// Controlled async installer for testing overlapping `installCLI()` / `refreshCLIStatus()` calls.
  private actor ControlledCLIInstaller: ShaarCLIPathInstalling {
    var inspectResult: ShaarCLIInspection
    var installResult: ShaarCLIInspection
    var removeError: (any Error)?
    private var installGate: CheckedContinuation<Void, Never>?
    private var waitingInstallStarted: CheckedContinuation<Void, Never>?
    private var installStarted = false

    init(
      inspectResult: ShaarCLIInspection,
      installResult: ShaarCLIInspection,
      removeError: (any Error)? = nil
    ) {
      self.inspectResult = inspectResult
      self.installResult = installResult
      self.removeError = removeError
    }

    func waitUntilInstallStarts() async {
      if installStarted { return }
      await withCheckedContinuation { continuation in
        waitingInstallStarted = continuation
      }
    }

    func resumeInstall() {
      installGate?.resume()
      installGate = nil
    }

    func inspect() async -> ShaarCLIInspection {
      inspectResult
    }

    func install() async throws -> ShaarCLIInspection {
      installStarted = true
      waitingInstallStarted?.resume()
      waitingInstallStarted = nil
      await withCheckedContinuation { continuation in
        installGate = continuation
      }
      inspectResult = installResult
      return installResult
    }

    func remove() async throws -> ShaarCLIInspection {
      if let removeError {
        throw removeError
      }
      return inspectResult
    }
  }

  @Suite struct ShaarCLIPathInstallerTests {
    @Test func installCreatesAtomicSymlinkAndPrefersWritableCandidatesInOrder() async throws {
      let fixture = try TemporaryCLIFixture()
      defer { fixture.cleanup() }

      // Neither usr-local-bin nor opt-homebrew-bin exists yet -> falls back to ~/.local/bin.
      let fallbackInstaller = fixture.makeInstaller()
      let initial = await fallbackInstaller.inspect()
      #expect(initial.status == .notInstalled)
      #expect(!initial.hasRemovableShaarSymlink)

      let installed = try await fallbackInstaller.install()
      #expect(installed.status == .installed(path: fixture.localBinCLIPath))
      #expect(installed.hasRemovableShaarSymlink)
      #expect(installed.needsLocalBinPathHint)
      #expect(installed.shellPathSnippet == #"export PATH="$HOME/.local/bin:$PATH""#)

      let fs = POSIXShaarCLIFileSystem()
      #expect(
        fs.entry(atPath: fixture.localBinCLIPath) == .symlink(target: fixture.bundleCLIURL.path))
      let leftovers = fs.listDirectory(
        atPath: fixture.homeURL.appending(path: ".local/bin").path
      ).filter { $0.hasPrefix(".shaar.") }
      #expect(leftovers.isEmpty)

      // Remove, then create writable /opt/homebrew/bin equivalent -> installer picks it first.
      let removed = try await fallbackInstaller.remove()
      #expect(removed.status == .notInstalled)

      try FileManager.default.createDirectory(
        at: fixture.homebrewBinURL, withIntermediateDirectories: true)
      let homebrewInstalled = try await fallbackInstaller.install()
      #expect(homebrewInstalled.status == .installed(path: fixture.homebrewCLIPath))
      #expect(!homebrewInstalled.needsLocalBinPathHint)
      #expect(
        fs.entry(atPath: fixture.homebrewCLIPath) == .symlink(target: fixture.bundleCLIURL.path))
    }

    @Test func reinstallUpdatesOutdatedSymlinkCleanly() async throws {
      let fixture = try TemporaryCLIFixture()
      defer { fixture.cleanup() }

      try FileManager.default.createDirectory(
        at: fixture.usrLocalBinURL, withIntermediateDirectories: true)
      let firstInstaller = fixture.makeInstaller()
      let installed = try await firstInstaller.install()
      #expect(installed.status == .installed(path: fixture.usrLocalCLIPath))

      let movedBundle = fixture.rootURL.appending(
        path: "Applications/ShaarMoved.app", directoryHint: .isDirectory)
      let movedCLI = movedBundle.appending(path: "Contents/MacOS/shaar")
      try fixture.createExecutable(at: movedCLI)

      let movedInstaller = fixture.makeInstaller(bundleURL: movedBundle)
      let outdated = await movedInstaller.inspect()
      #expect(
        outdated.status
          == .outdated(path: fixture.usrLocalCLIPath, currentTarget: fixture.bundleCLIURL.path))

      let updated = try await movedInstaller.install()
      #expect(updated.status == .installed(path: fixture.usrLocalCLIPath))
      #expect(
        POSIXShaarCLIFileSystem().entry(atPath: fixture.usrLocalCLIPath)
          == .symlink(target: movedCLI.standardizedFileURL.path))
    }

    @Test func renameFailureCleansUpTemporarySymlink() async throws {
      let fixture = try TemporaryCLIFixture()
      defer { fixture.cleanup() }

      try FileManager.default.createDirectory(
        at: fixture.usrLocalBinURL, withIntermediateDirectories: true)
      let staleTarget = "/Applications/OldShaar.app/Contents/MacOS/shaar"
      #expect(Darwin.symlink(staleTarget, fixture.usrLocalCLIPath) == 0)

      let installer = fixture.makeInstaller(fileSystem: FailingRenameFileSystem())
      do {
        _ = try await installer.install()
        Issue.record("Expected rename failure to throw")
      } catch ShaarCLIPathInstallerError.renameFailed {
        // Expected.
      }

      let fs = POSIXShaarCLIFileSystem()
      let leftovers = fs.listDirectory(atPath: fixture.usrLocalBinURL.path)
        .filter { $0.hasPrefix(".shaar.") }
      #expect(leftovers.isEmpty)
      #expect(fs.entry(atPath: fixture.usrLocalCLIPath) == .symlink(target: staleTarget))
    }

    @Test func foreignRegularFileIsNeverOverwrittenOrRemoved() async throws {
      let fixture = try TemporaryCLIFixture()
      defer { fixture.cleanup() }

      try FileManager.default.createDirectory(
        at: fixture.usrLocalBinURL, withIntermediateDirectories: true)
      let foreignData = Data("foreign-binary-contents".utf8)
      try foreignData.write(to: URL(fileURLWithPath: fixture.usrLocalCLIPath))

      let installer = fixture.makeInstaller()
      #expect(await installer.inspect().status == .conflict(path: fixture.usrLocalCLIPath))

      let afterInstall = try await installer.install()
      #expect(afterInstall.status == .conflict(path: fixture.usrLocalCLIPath))
      #expect(try Data(contentsOf: URL(fileURLWithPath: fixture.usrLocalCLIPath)) == foreignData)

      let afterRemove = try await installer.remove()
      #expect(afterRemove.status == .conflict(path: fixture.usrLocalCLIPath))
      #expect(try Data(contentsOf: URL(fileURLWithPath: fixture.usrLocalCLIPath)) == foreignData)
    }

    @Test func relativeNonBundleAndTemporarySymlinksAreRefusedAsConflicts() async throws {
      let fixture = try TemporaryCLIFixture()
      defer { fixture.cleanup() }

      try FileManager.default.createDirectory(
        at: fixture.usrLocalBinURL, withIntermediateDirectories: true)

      // Strict target validation unit checks.
      #expect(!ShaarCLIPathInstaller.isShaarManagedTarget("../Contents/MacOS/shaar"))
      #expect(!ShaarCLIPathInstaller.isShaarManagedTarget("/Contents/MacOS/shaar"))
      #expect(
        !ShaarCLIPathInstaller.isShaarManagedTarget("/Applications/Shaar.app/Contents/MacOS/shaar/")
      )
      #expect(!ShaarCLIPathInstaller.isShaarManagedTarget("/opt/not-a-bundle/Contents/MacOS/shaar"))
      #expect(
        !ShaarCLIPathInstaller.isShaarManagedTarget("/Applications/.app/Contents/MacOS/shaar"))
      #expect(!ShaarCLIPathInstaller.isShaarManagedTarget("/tmp/Evil.app/Contents/MacOS/shaar"))
      #expect(
        !ShaarCLIPathInstaller.isShaarManagedTarget("/private/tmp/Evil.app/Contents/MacOS/shaar"))
      #expect(!ShaarCLIPathInstaller.isShaarManagedTarget("/var/tmp/Evil.app/Contents/MacOS/shaar"))
      #expect(
        !ShaarCLIPathInstaller.isShaarManagedTarget(
          "/var/folders/aa/bb/Evil.app/Contents/MacOS/shaar"))
      #expect(
        !ShaarCLIPathInstaller.isShaarManagedTarget(
          "/Volumes/Shaar/Shaar.app/Contents/MacOS/shaar"))
      #expect(
        !ShaarCLIPathInstaller.isShaarManagedTarget(
          "/private/var/folders/aa/bb/T/AppTranslocation/1234/d/Shaar.app/Contents/MacOS/shaar"))
      #expect(
        ShaarCLIPathInstaller.isShaarManagedTarget("/Applications/Shaar.app/Contents/MacOS/shaar"))

      for target in [
        "../Contents/MacOS/shaar",
        "/opt/other-tool/Contents/MacOS/shaar",
        fixture.rootURL.appending(path: "other-tool/bin/shaar").path,
      ] {
        _ = Darwin.unlink(fixture.usrLocalCLIPath)
        #expect(Darwin.symlink(target, fixture.usrLocalCLIPath) == 0)

        let installer = fixture.makeInstaller()
        #expect(await installer.inspect().status == .conflict(path: fixture.usrLocalCLIPath))

        let afterInstall = try await installer.install()
        #expect(afterInstall.status == .conflict(path: fixture.usrLocalCLIPath))
        #expect(
          POSIXShaarCLIFileSystem().entry(atPath: fixture.usrLocalCLIPath)
            == .symlink(target: target))

        let afterRemove = try await installer.remove()
        #expect(afterRemove.status == .conflict(path: fixture.usrLocalCLIPath))
        #expect(
          POSIXShaarCLIFileSystem().entry(atPath: fixture.usrLocalCLIPath)
            == .symlink(target: target))
      }
    }

    @Test func symlinkedLocalDirectoryIsRefusedDuringInstall() async throws {
      let fixture = try TemporaryCLIFixture()
      defer { fixture.cleanup() }

      let outsideDir = fixture.rootURL.appending(path: "outside", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
      let localDir = fixture.homeURL.appending(path: ".local").path
      #expect(Darwin.symlink(outsideDir.path, localDir) == 0)

      let installer = fixture.makeInstaller()
      let inspection = await installer.inspect()
      #expect(inspection.status == .conflict(path: fixture.localBinCLIPath))

      let afterInstall = try await installer.install()
      #expect(afterInstall.status == .conflict(path: fixture.localBinCLIPath))
      #expect(
        POSIXShaarCLIFileSystem().entry(
          atPath: outsideDir.appending(path: "bin/shaar").path) == .missing)
    }

    @Test func brokenShaarSymlinkIsDetectedAsOutdatedAndRemovable() async throws {
      let fixture = try TemporaryCLIFixture()
      defer { fixture.cleanup() }

      try FileManager.default.createDirectory(
        at: fixture.usrLocalBinURL, withIntermediateDirectories: true)
      let staleTarget = "/Applications/DeletedShaar.app/Contents/MacOS/shaar"
      #expect(Darwin.symlink(staleTarget, fixture.usrLocalCLIPath) == 0)
      // `fileExists` returns false for broken symlinks; fstatat(AT_SYMLINK_NOFOLLOW) detects it.
      #expect(!FileManager.default.fileExists(atPath: fixture.usrLocalCLIPath))

      let installer = fixture.makeInstaller()
      let inspection = await installer.inspect()
      #expect(
        inspection.status
          == .outdated(path: fixture.usrLocalCLIPath, currentTarget: staleTarget))
      #expect(inspection.hasRemovableShaarSymlink)

      let afterRemove = try await installer.remove()
      #expect(afterRemove.status == .notInstalled)
      #expect(!afterRemove.hasRemovableShaarSymlink)
      #expect(POSIXShaarCLIFileSystem().entry(atPath: fixture.usrLocalCLIPath) == .missing)
    }

    @Test func appTranslocationDiskImageAndTemporaryVolumesRefuseInstall() async throws {
      let fixture = try TemporaryCLIFixture()
      defer { fixture.cleanup() }

      try FileManager.default.createDirectory(
        at: fixture.usrLocalBinURL, withIntermediateDirectories: true)

      let translocatedBundle = URL(
        fileURLWithPath: "/private/var/folders/aa/bb/T/AppTranslocation/1234/d/Shaar.app")
      let translocatedInstaller = fixture.makeInstaller(
        bundleURL: translocatedBundle, allowTemporaryBundlePathForTesting: false)
      let translocatedResult = try await translocatedInstaller.install()
      #expect(
        translocatedResult.status
          == .moveToApplicationsRequired(
            path: translocatedBundle.standardizedFileURL.path, reason: .appTranslocation))
      #expect(POSIXShaarCLIFileSystem().entry(atPath: fixture.usrLocalCLIPath) == .missing)

      let dmgBundle = URL(fileURLWithPath: "/Volumes/Shaar/Shaar.app")
      let dmgInstaller = fixture.makeInstaller(
        bundleURL: dmgBundle, allowTemporaryBundlePathForTesting: false)
      let dmgResult = try await dmgInstaller.install()
      #expect(
        dmgResult.status
          == .moveToApplicationsRequired(
            path: dmgBundle.standardizedFileURL.path, reason: .diskImageVolume))
      #expect(POSIXShaarCLIFileSystem().entry(atPath: fixture.usrLocalCLIPath) == .missing)

      let tempBundle = URL(fileURLWithPath: "/tmp/Shaar.app")
      let tempInstaller = fixture.makeInstaller(
        bundleURL: tempBundle, allowTemporaryBundlePathForTesting: false)
      let tempResult = try await tempInstaller.install()
      #expect(
        tempResult.status
          == .moveToApplicationsRequired(
            path: tempBundle.standardizedFileURL.path, reason: .temporaryLocation))
      #expect(POSIXShaarCLIFileSystem().entry(atPath: fixture.usrLocalCLIPath) == .missing)
    }

    @Test func higherPriorityConflictStillAllowsRemovingLowerPriorityShaarSymlink() async throws {
      let fixture = try TemporaryCLIFixture()
      defer { fixture.cleanup() }

      try FileManager.default.createDirectory(
        at: fixture.usrLocalBinURL, withIntermediateDirectories: true)
      let localBinDir = fixture.homeURL.appending(path: ".local/bin")
      try FileManager.default.createDirectory(at: localBinDir, withIntermediateDirectories: true)

      let foreignBytes = Data("foreign-shaar".utf8)
      try foreignBytes.write(to: URL(fileURLWithPath: fixture.usrLocalCLIPath))
      #expect(Darwin.symlink(fixture.bundleCLIURL.path, fixture.localBinCLIPath) == 0)

      let installer = fixture.makeInstaller()
      let inspection = await installer.inspect()
      #expect(inspection.status == .conflict(path: fixture.usrLocalCLIPath))
      #expect(inspection.hasRemovableShaarSymlink)

      let afterRemove = try await installer.remove()
      #expect(afterRemove.status == .conflict(path: fixture.usrLocalCLIPath))
      #expect(!afterRemove.hasRemovableShaarSymlink)
      #expect(POSIXShaarCLIFileSystem().entry(atPath: fixture.localBinCLIPath) == .missing)
      #expect(try Data(contentsOf: URL(fileURLWithPath: fixture.usrLocalCLIPath)) == foreignBytes)
    }

    @Test func mcpConfigJSONHandlesQuotesBackslashesAndUsesAbsolutePath() async throws {
      let fixture = try TemporaryCLIFixture()
      defer { fixture.cleanup() }

      try FileManager.default.createDirectory(
        at: fixture.usrLocalBinURL, withIntermediateDirectories: true)
      let installer = fixture.makeInstaller()

      let beforeInstall = await installer.inspect()
      let beforeConfig = try parseMCPConfig(beforeInstall.mcpConfigJSON)
      #expect(beforeConfig.command == fixture.bundleCLIURL.path)
      #expect(beforeConfig.command.hasPrefix("/"))
      #expect(beforeConfig.args == ["mcp"])

      let afterInstall = try await installer.install()
      let afterConfig = try parseMCPConfig(afterInstall.mcpConfigJSON)
      #expect(afterConfig.command == fixture.bundleCLIURL.path)
      #expect(afterConfig.command.hasPrefix("/"))
      #expect(afterConfig.args == ["mcp"])

      let trickyPath = #"/Applications/Shaar "Beta" \1.app/Contents/MacOS/shaar"#
      let trickyJSON = ShaarCLIPathInstaller.mcpConfigJSON(executablePath: trickyPath)
      let trickyConfig = try parseMCPConfig(trickyJSON)
      #expect(trickyConfig.command == trickyPath)
      #expect(trickyConfig.args == ["mcp"])
    }

    @Test func pathDetectionRequiresAbsolutePathsAndWordBoundedShellRules() async throws {
      let fixture = try TemporaryCLIFixture()
      defer { fixture.cleanup() }

      let localBinAbsolute = fixture.homeURL.appending(path: ".local/bin").path

      // Not present anywhere -> false, and no dotfiles created.
      let missingInstaller = fixture.makeInstaller(environmentPATH: "/usr/bin:/bin")
      #expect(!missingInstaller.isLocalBinOnPATH())
      #expect(
        !FileManager.default.fileExists(atPath: fixture.homeURL.appending(path: ".zshrc").path))

      // Relative PATH entry does not count.
      let relativeEnvInstaller = fixture.makeInstaller(environmentPATH: ".local/bin:/usr/bin")
      #expect(!relativeEnvInstaller.isLocalBinOnPATH())

      // Exact absolute environment PATH entry counts.
      let envInstaller = fixture.makeInstaller(environmentPATH: "/usr/bin:\(localBinAbsolute)")
      #expect(envInstaller.isLocalBinOnPATH())

      // /etc/paths.d/* ignores unexpanded $HOME and matches literal absolute paths.
      let pathsDEntry = fixture.etcPathsDirURL.appending(path: "local-bin")
      try Data("$HOME/.local/bin\n".utf8).write(to: pathsDEntry)
      #expect(!missingInstaller.isLocalBinOnPATH())
      try Data("\(localBinAbsolute)\n".utf8).write(to: pathsDEntry)
      #expect(missingInstaller.isLocalBinOnPATH())
      try FileManager.default.removeItem(at: pathsDEntry)

      // .zshrc ignores PYTHONPATH and echo lines, and matches real PATH export read-only.
      let zshrc = fixture.homeURL.appending(path: ".zshrc")
      let noisyZshrc = """
        export PYTHONPATH="$HOME/.local/bin:$PYTHONPATH"
        echo 'export PATH="$HOME/.local/bin:$PATH"'
        """
      try Data(noisyZshrc.utf8).write(to: zshrc)
      #expect(!missingInstaller.isLocalBinOnPATH())

      let validZshrc = "export PATH=\"$HOME/.local/bin:$PATH\"\n"
      try Data(validZshrc.utf8).write(to: zshrc)
      #expect(missingInstaller.isLocalBinOnPATH())
      #expect(try String(contentsOf: zshrc, encoding: .utf8) == validZshrc)

      // Bash login shell ignores .zshrc and checks only bash dotfiles; fish checks config.fish.
      let bashInstaller = fixture.makeInstaller(
        environmentPATH: "/usr/bin:/bin", loginShell: "/bin/bash")
      #expect(!bashInstaller.isLocalBinOnPATH())
      let bashrc = fixture.homeURL.appending(path: ".bashrc")
      try Data("export PATH=\"$HOME/.local/bin:$PATH\"\n".utf8).write(to: bashrc)
      #expect(bashInstaller.isLocalBinOnPATH())

      let fishInstaller = fixture.makeInstaller(
        environmentPATH: "/usr/bin:/bin", loginShell: "/opt/homebrew/bin/fish")
      #expect(!fishInstaller.isLocalBinOnPATH())
      let fishConfig = fixture.homeURL.appending(path: ".config/fish/config.fish")
      try FileManager.default.createDirectory(
        at: fishConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("fish_add_path $HOME/.local/bin\n".utf8).write(to: fishConfig)
      #expect(fishInstaller.isLocalBinOnPATH())
    }

    @Test func realpathCatchesSymlinkedContentsAndExistingDirectoryRejectsWorldWritableAndSymlinks()
      throws
    {
      let fixture = try TemporaryCLIFixture()
      defer { fixture.cleanup() }

      // Bundle with Contents symlinked into /tmp must be caught by full-path realpath.
      let fakeApp = fixture.rootURL.appending(
        path: "Applications/Fake.app", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: fakeApp, withIntermediateDirectories: true)
      let tmpTarget = FileManager.default.temporaryDirectory.appending(
        path: "shaar-symlink-contents-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(
        at: tmpTarget.appending(path: "MacOS", directoryHint: .isDirectory),
        withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tmpTarget) }
      #expect(Darwin.symlink(tmpTarget.path, fakeApp.appending(path: "Contents").path) == 0)

      let fakeBinaryPath = fakeApp.appending(path: "Contents/MacOS/shaar").path
      #expect(
        !ShaarCLIPathInstaller.isShaarManagedTarget(
          fakeBinaryPath, allowTemporaryBundlePathForTesting: false))
      #expect(
        ShaarCLIPathInstaller.moveRequiredReason(
          forBundlePath: fakeApp.path, allowTemporaryBundlePathForTesting: false)
          == .temporaryLocation)

      // World-writable directory is refused by withExistingDirectory and isWritableDirectory.
      let worldWritableDir = fixture.rootURL.appending(
        path: "world-writable", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(
        at: worldWritableDir, withIntermediateDirectories: true)
      #expect(Darwin.chmod(worldWritableDir.path, mode_t(0o777)) == 0)
      let fs = POSIXShaarCLIFileSystem()
      #expect(!fs.isWritableDirectory(atPath: worldWritableDir.path))
      #expect(throws: ShaarCLIPathInstallerError.unsafeDirectoryPermissions(worldWritableDir.path))
      {
        try fs.withExistingDirectory(atPath: worldWritableDir.path, requireWritable: true) { _ in }
      }

      // Symlinked parent directory is caught by F_GETPATH in withExistingDirectory.
      let realParent = fixture.rootURL.appending(
        path: "real-parent/bin", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: realParent, withIntermediateDirectories: true)
      let symlinkParent = fixture.rootURL.appending(path: "symlink-parent")
      #expect(
        Darwin.symlink(realParent.deletingLastPathComponent().path, symlinkParent.path) == 0)
      let symlinkedBinPath = symlinkParent.appending(path: "bin").path
      #expect(!fs.isWritableDirectory(atPath: symlinkedBinPath))
      #expect(throws: ShaarCLIPathInstallerError.symlinkDirectoryRefused(symlinkedBinPath)) {
        try fs.withExistingDirectory(atPath: symlinkedBinPath, requireWritable: true) { _ in }
      }
    }

    @Test func unsafeOrSymlinkedHigherPriorityDirectoryDoesNotMaskFallbackWhileInspectingEntries()
      async throws
    {
      // World-writable (0777) empty /usr/local/bin must not report a fake conflict that masks
      // /opt/homebrew/bin; install skips the unsafe directory and installs into homebrew.
      let worldWritableFixture = try TemporaryCLIFixture()
      defer { worldWritableFixture.cleanup() }
      try FileManager.default.createDirectory(
        at: worldWritableFixture.usrLocalBinURL, withIntermediateDirectories: true)
      #expect(Darwin.chmod(worldWritableFixture.usrLocalBinURL.path, mode_t(0o777)) == 0)
      try FileManager.default.createDirectory(
        at: worldWritableFixture.homebrewBinURL, withIntermediateDirectories: true)

      let wwInstaller = worldWritableFixture.makeInstaller()
      #expect(await wwInstaller.inspect().status == .notInstalled)
      let wwInstalled = try await wwInstaller.install()
      #expect(wwInstalled.status == .installed(path: worldWritableFixture.homebrewCLIPath))
      #expect(
        POSIXShaarCLIFileSystem().entry(atPath: worldWritableFixture.usrLocalCLIPath) == .missing)
      #expect(
        await wwInstaller.inspect().status == .installed(path: worldWritableFixture.homebrewCLIPath)
      )

      // Symlinked empty /usr/local/bin must not mask ~/.local/bin, while a real entry inside the
      // symlink target is still inspected as a conflict.
      let symlinkFixture = try TemporaryCLIFixture()
      defer { symlinkFixture.cleanup() }
      let realTargetDir = symlinkFixture.rootURL.appending(
        path: "custom-usr-local-bin", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: realTargetDir, withIntermediateDirectories: true)
      #expect(Darwin.symlink(realTargetDir.path, symlinkFixture.usrLocalBinURL.path) == 0)

      let symInstaller = symlinkFixture.makeInstaller()
      #expect(await symInstaller.inspect().status == .notInstalled)
      let symInstalled = try await symInstaller.install()
      #expect(symInstalled.status == .installed(path: symlinkFixture.localBinCLIPath))
      #expect(
        POSIXShaarCLIFileSystem().entry(atPath: realTargetDir.appending(path: "shaar").path)
          == .missing)

      let foreignFile = realTargetDir.appending(path: "shaar")
      try Data("foreign".utf8).write(to: foreignFile)
      #expect(
        await symInstaller.inspect().status == .conflict(path: symlinkFixture.usrLocalCLIPath))
    }

    @Test func loginShellFromPasswdUsesThreadSafeGetpwuidRAndFallsBackCleanly() async throws {
      let currentUID = Darwin.geteuid()
      let baseline = ShaarCLIPathInstaller.loginShellFromPasswd(uid: currentUID)
      if let baseline {
        #expect(baseline.hasPrefix("/"))
      }

      let concurrentResults = await withTaskGroup(of: String?.self) { group in
        for _ in 0..<16 {
          group.addTask {
            ShaarCLIPathInstaller.loginShellFromPasswd(uid: currentUID)
          }
        }
        var results: [String?] = []
        for await value in group {
          results.append(value)
        }
        return results
      }
      #expect(concurrentResults.count == 16)
      #expect(concurrentResults.allSatisfy { $0 == baseline })

      let nonexistentUID: uid_t = 987_654_321
      #expect(ShaarCLIPathInstaller.loginShellFromPasswd(uid: nonexistentUID) == nil)
      #expect(
        ShaarCLIPathInstaller.currentLoginShell(
          uid: nonexistentUID, environmentShell: "/bin/bash") == "/bin/bash")
      #expect(
        ShaarCLIPathInstaller.currentLoginShell(
          uid: nonexistentUID, environmentShell: "   ") == "/bin/zsh")
      #expect(
        ShaarCLIPathInstaller.currentLoginShell(
          uid: nonexistentUID, environmentShell: nil) == "/bin/zsh")
    }

    @Test func danglingSymlinkTargetsAndSymlinkLoopsFailClosed() throws {
      let fixture = try TemporaryCLIFixture()
      defer { fixture.cleanup() }

      // Dangling symlink pointing into /Volumes/.
      let volumesApp = fixture.rootURL.appending(
        path: "Applications/DanglingVolumes.app", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: volumesApp, withIntermediateDirectories: true)
      #expect(
        Darwin.symlink(
          "/Volumes/UnmountedShaar/Shaar.app/Contents",
          volumesApp.appending(path: "Contents").path) == 0)
      let volumesBinary = volumesApp.appending(path: "Contents/MacOS/shaar").path
      #expect(
        ShaarCLIPathInstaller.resolveCanonicalPath(volumesBinary)
          == "/Volumes/UnmountedShaar/Shaar.app/Contents/MacOS/shaar")
      #expect(
        ShaarCLIPathInstaller.moveRequiredReason(
          forBundlePath: volumesApp.path, allowTemporaryBundlePathForTesting: true)
          == .diskImageVolume)
      #expect(
        !ShaarCLIPathInstaller.isShaarManagedTarget(
          volumesBinary, allowTemporaryBundlePathForTesting: true))

      // Dangling symlink pointing into /AppTranslocation/.
      let translocatedApp = fixture.rootURL.appending(
        path: "Applications/DanglingTranslocated.app", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(
        at: translocatedApp, withIntermediateDirectories: true)
      let translocatedTarget =
        "/private/var/folders/aa/bb/T/AppTranslocation/deadbeef/d/Shaar.app/Contents"
      #expect(
        Darwin.symlink(translocatedTarget, translocatedApp.appending(path: "Contents").path) == 0)
      let translocatedBinary = translocatedApp.appending(path: "Contents/MacOS/shaar").path
      #expect(
        ShaarCLIPathInstaller.moveRequiredReason(
          forBundlePath: translocatedApp.path, allowTemporaryBundlePathForTesting: true)
          == .appTranslocation)
      #expect(
        !ShaarCLIPathInstaller.isShaarManagedTarget(
          translocatedBinary, allowTemporaryBundlePathForTesting: true))

      // Dangling symlink pointing into /tmp/.
      let tmpApp = fixture.rootURL.appending(
        path: "Applications/DanglingTmp.app", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: tmpApp, withIntermediateDirectories: true)
      let missingTmpTarget = "/tmp/nonexistent-shaar-\(UUID().uuidString)/Contents"
      #expect(Darwin.symlink(missingTmpTarget, tmpApp.appending(path: "Contents").path) == 0)
      let tmpBinary = tmpApp.appending(path: "Contents/MacOS/shaar").path
      let resolvedTmpBinary = try #require(ShaarCLIPathInstaller.resolveCanonicalPath(tmpBinary))
      #expect(
        resolvedTmpBinary.hasPrefix("/tmp/") || resolvedTmpBinary.hasPrefix("/private/tmp/"))
      #expect(
        ShaarCLIPathInstaller.moveRequiredReason(
          forBundlePath: tmpApp.path, allowTemporaryBundlePathForTesting: false)
          == .temporaryLocation)
      #expect(
        !ShaarCLIPathInstaller.isShaarManagedTarget(
          tmpBinary, allowTemporaryBundlePathForTesting: false))

      // Symlink loop (ELOOP) must return nil from resolveCanonicalPath and fail closed in moveRequiredReason.
      let loopApp = fixture.rootURL.appending(
        path: "Applications/Loop.app", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: loopApp, withIntermediateDirectories: true)
      #expect(Darwin.symlink("LoopB", loopApp.appending(path: "Contents").path) == 0)
      #expect(Darwin.symlink("Contents", loopApp.appending(path: "LoopB").path) == 0)
      let loopBinary = loopApp.appending(path: "Contents/MacOS/shaar").path
      #expect(ShaarCLIPathInstaller.resolveCanonicalPath(loopBinary) == nil)
      #expect(
        ShaarCLIPathInstaller.moveRequiredReason(
          forBundlePath: loopApp.path, allowTemporaryBundlePathForTesting: true)
          == .temporaryLocation)
      #expect(
        !ShaarCLIPathInstaller.isShaarManagedTarget(
          loopBinary, allowTemporaryBundlePathForTesting: true))
    }

    @Test
    func removeStillCleansLowerPriorityLocalBinWhenHigherPriorityDirIsSymlinkedOrWorldWritable()
      async throws
    {
      // Case 1: Symlinked /usr/local/bin contains a Shaar symlink AND ~/.local/bin/shaar exists.
      let symlinkFixture = try TemporaryCLIFixture()
      defer { symlinkFixture.cleanup() }

      let realUsrLocal = symlinkFixture.rootURL.appending(
        path: "real-usr-local-bin", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: realUsrLocal, withIntermediateDirectories: true)
      #expect(Darwin.symlink(realUsrLocal.path, symlinkFixture.usrLocalBinURL.path) == 0)
      #expect(
        Darwin.symlink(
          symlinkFixture.bundleCLIURL.path, realUsrLocal.appending(path: "shaar").path) == 0)

      let localBinDir = symlinkFixture.homeURL.appending(path: ".local/bin")
      try FileManager.default.createDirectory(at: localBinDir, withIntermediateDirectories: true)
      #expect(Darwin.symlink(symlinkFixture.bundleCLIURL.path, symlinkFixture.localBinCLIPath) == 0)

      let symInstaller = symlinkFixture.makeInstaller()
      do {
        _ = try await symInstaller.remove()
        Issue.record("Expected symlinkDirectoryRefused error from higher-priority dir")
      } catch ShaarCLIPathInstallerError.symlinkDirectoryRefused(let path) {
        #expect(path == symlinkFixture.usrLocalBinURL.path)
      }
      // Lower-priority ~/.local/bin/shaar must NOT be stranded.
      let fs = POSIXShaarCLIFileSystem()
      #expect(fs.entry(atPath: symlinkFixture.localBinCLIPath) == .missing)
      // Symlinked directory's entry must remain untouched.
      #expect(
        fs.entry(atPath: realUsrLocal.appending(path: "shaar").path)
          == .symlink(target: symlinkFixture.bundleCLIURL.path))

      // Case 2: World-writable (0777) /usr/local/bin contains a Shaar symlink AND ~/.local/bin/shaar exists.
      let wwFixture = try TemporaryCLIFixture()
      defer { wwFixture.cleanup() }

      try FileManager.default.createDirectory(
        at: wwFixture.usrLocalBinURL, withIntermediateDirectories: true)
      #expect(Darwin.symlink(wwFixture.bundleCLIURL.path, wwFixture.usrLocalCLIPath) == 0)
      #expect(Darwin.chmod(wwFixture.usrLocalBinURL.path, mode_t(0o777)) == 0)

      let wwLocalBinDir = wwFixture.homeURL.appending(path: ".local/bin")
      try FileManager.default.createDirectory(at: wwLocalBinDir, withIntermediateDirectories: true)
      #expect(Darwin.symlink(wwFixture.bundleCLIURL.path, wwFixture.localBinCLIPath) == 0)

      let wwInstaller = wwFixture.makeInstaller()
      do {
        _ = try await wwInstaller.remove()
        Issue.record("Expected unsafeDirectoryPermissions error from 0777 higher-priority dir")
      } catch ShaarCLIPathInstallerError.unsafeDirectoryPermissions(let path) {
        #expect(path == wwFixture.usrLocalBinURL.path)
      }
      #expect(fs.entry(atPath: wwFixture.localBinCLIPath) == .missing)
      #expect(
        fs.entry(atPath: wwFixture.usrLocalCLIPath)
          == .symlink(target: wwFixture.bundleCLIURL.path))
    }

    @Test func readOnlyEmptyLocalBinReportsNotInstalledInsteadOfFalseConflict() async throws {
      let fixture = try TemporaryCLIFixture()
      let localBinDir = fixture.homeURL.appending(path: ".local/bin")
      defer {
        _ = Darwin.chmod(localBinDir.path, mode_t(0o755))
        fixture.cleanup()
      }

      try FileManager.default.createDirectory(at: localBinDir, withIntermediateDirectories: true)
      #expect(Darwin.chmod(localBinDir.path, mode_t(0o555)) == 0)

      let installer = fixture.makeInstaller()
      let inspection = await installer.inspect()
      #expect(inspection.status == .notInstalled)
      #expect(!inspection.hasRemovableShaarSymlink)

      do {
        _ = try await installer.install()
        Issue.record("Expected directoryNotWritable when installing into 0555 ~/.local/bin")
      } catch ShaarCLIPathInstallerError.directoryNotWritable(let path) {
        #expect(path == localBinDir.standardizedFileURL.path)
      }
    }

    @Test func isShaarManagedTargetRejectsResolvedTargetOutsideBundleBinarySuffix() async throws {
      let fixture = try TemporaryCLIFixture()
      defer { fixture.cleanup() }

      // Bundle whose Contents/MacOS/shaar itself symlinks to /bin/sh must be rejected.
      let decoyApp = fixture.rootURL.appending(
        path: "Applications/Decoy.app", directoryHint: .isDirectory)
      let decoyMacOS = decoyApp.appending(path: "Contents/MacOS", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: decoyMacOS, withIntermediateDirectories: true)
      let decoyCLI = decoyMacOS.appending(path: "shaar")
      #expect(Darwin.symlink("/bin/sh", decoyCLI.path) == 0)

      #expect(
        !ShaarCLIPathInstaller.isShaarManagedTarget(
          decoyCLI.path, allowTemporaryBundlePathForTesting: true))

      try FileManager.default.createDirectory(
        at: fixture.usrLocalBinURL, withIntermediateDirectories: true)
      #expect(Darwin.symlink(decoyCLI.path, fixture.usrLocalCLIPath) == 0)

      let installer = fixture.makeInstaller()
      #expect(await installer.inspect().status == .conflict(path: fixture.usrLocalCLIPath))
      let afterRemove = try await installer.remove()
      #expect(afterRemove.status == .conflict(path: fixture.usrLocalCLIPath))
      #expect(
        POSIXShaarCLIFileSystem().entry(atPath: fixture.usrLocalCLIPath)
          == .symlink(target: decoyCLI.path))

      // Bundle whose Contents symlinks to a non-.app directory must also be rejected.
      let nonAppRoot = fixture.rootURL.appending(
        path: "other-tool/Contents/MacOS", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: nonAppRoot, withIntermediateDirectories: true)
      try fixture.createExecutable(at: nonAppRoot.appending(path: "shaar"))
      let redirectApp = fixture.rootURL.appending(
        path: "Applications/Redirect.app", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: redirectApp, withIntermediateDirectories: true)
      #expect(
        Darwin.symlink(
          fixture.rootURL.appending(path: "other-tool/Contents").path,
          redirectApp.appending(path: "Contents").path) == 0)
      #expect(
        !ShaarCLIPathInstaller.isShaarManagedTarget(
          redirectApp.appending(path: "Contents/MacOS/shaar").path,
          allowTemporaryBundlePathForTesting: true))
    }

    private func parseMCPConfig(_ json: String) throws -> (command: String, args: [String]) {
      let data = try #require(json.data(using: .utf8))
      let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
      let servers = try #require(root["mcpServers"] as? [String: Any])
      let shaar = try #require(servers["shaar"] as? [String: Any])
      let command = try #require(shaar["command"] as? String)
      let args = try #require(shaar["args"] as? [String])
      return (command, args)
    }
  }

  @Suite @MainActor
  struct SettingsAIAgentsModelTests {
    @Test func profilesDefaultOffSyncExternallyAndManageApprovals() throws {
      let personalID = UUID()
      let workID = UUID()
      let approvalA = AIAgentApprovalRecord(
        id: "agent-a",
        agentID: "com.example.agentA",
        displayName: "Agent Alpha",
        trustTier: .verifiedApp,
        profileID: personalID,
        permissionLevel: .readOnly)
      let approvalB = AIAgentApprovalRecord(
        id: "agent-b",
        agentID: "cli-terminal",
        displayName: "Terminal",
        trustTier: .localCLI,
        profileID: workID,
        permissionLevel: .askBeforeSensitive)

      let store = InMemorySettingsAIAgentsStore(approvals: [approvalA, approvalB])
      let pasteboard = NoOpSettingsAIAgentsPasteboard()
      let model = SettingsAIAgentsModel(
        store: store,
        cliInstaller: PassiveShaarCLIPathInstaller(),
        pasteboard: pasteboard,
        profileIDs: [personalID, workID],
        refreshesCLIStatusOnAppear: false)

      // Profiles default to off.
      #expect(!model.isProfileEnabled(personalID))
      #expect(!model.isProfileEnabled(workID))

      // Toggle profile on and verify external store disable is not masked by stale cache.
      model.setProfileEnabled(true, for: personalID)
      #expect(model.isProfileEnabled(personalID))
      try store.setProfileEnabled(false, for: personalID)
      model.syncFromStore(profileIDs: [personalID, workID])
      #expect(!model.isProfileEnabled(personalID))

      // Default durations: verified apps default to Always, shared CLI buckets to Until Shaar quits.
      #expect(approvalA.duration == .always)
      #expect(approvalB.duration == .untilQuit)

      // Switch approval duration.
      model.setApprovalDuration(.untilQuit, for: approvalA.id)
      #expect(
        model.approvedAgents.first(where: { $0.id == approvalA.id })?.duration == .untilQuit)
      model.setApprovalDuration(.always, for: approvalB.id)
      #expect(model.approvedAgents.first(where: { $0.id == approvalB.id })?.duration == .always)

      // Switch permission level.
      model.setPermissionLevel(.fullControl, for: approvalA.id)
      #expect(
        model.approvedAgents.first(where: { $0.id == approvalA.id })?.permissionLevel
          == .fullControl)
      model.setPermissionLevel(.askBeforeSensitive, for: approvalA.id)
      #expect(
        model.approvedAgents.first(where: { $0.id == approvalA.id })?.permissionLevel
          == .askBeforeSensitive)

      // Revoke one approval, then all approvals.
      model.revokeApproval(id: approvalA.id)
      #expect(model.approvedAgents.map(\.id) == [approvalB.id])
      model.revokeAllApprovals()
      #expect(model.approvedAgents.isEmpty)

      // Copy helpers write via injected pasteboard only.
      model.copyShellPathSnippet()
      model.copyMCPConfigJSON()
      #expect(pasteboard.copiedStrings.count == 2)
      #expect(pasteboard.copiedStrings[0] == ShaarCLIPathInstaller.localBinShellSnippet)
      #expect(pasteboard.copiedStrings[1].contains("\"mcp\""))
    }

    @Test func overlappingRefreshAndInstallDoesNotDeadlockAndResetsCopiedState() async {
      let initial = ShaarCLIPathInstaller.passiveInspection()
      let installed = ShaarCLIInspection(
        status: .installed(path: "/usr/local/bin/shaar"),
        bundleCLIPath: initial.bundleCLIPath,
        localBinDirectory: initial.localBinDirectory,
        localBinOnPATH: true,
        hasRemovableShaarSymlink: true,
        shellPathSnippet: initial.shellPathSnippet,
        mcpConfigJSON: ShaarCLIPathInstaller.mcpConfigJSON(executablePath: "/usr/local/bin/shaar"))

      let controller = ControlledCLIInstaller(inspectResult: initial, installResult: installed)
      let model = SettingsAIAgentsModel(
        cliInstaller: controller,
        pasteboard: NoOpSettingsAIAgentsPasteboard(),
        initialInspection: initial)

      model.copyShellPathSnippet()
      model.copyMCPConfigJSON()
      #expect(model.copiedPathHint)
      #expect(model.copiedMCPConfig)

      let installTask = Task { await model.installCLI() }
      await controller.waitUntilInstallStarts()
      #expect(model.isWorkingOnCLI)
      #expect(!model.canInstallCLI)

      // Overlapping refresh while install is active must not steal request ID or deadlock.
      await model.refreshCLIStatus()
      #expect(model.isWorkingOnCLI)

      await controller.resumeInstall()
      await installTask.value

      #expect(!model.isWorkingOnCLI)
      #expect(model.cliInspection.status == .installed(path: "/usr/local/bin/shaar"))
      #expect(model.canRemoveCLI)
      #expect(!model.copiedPathHint)
      #expect(!model.copiedMCPConfig)
    }

    @Test func removeCLIErrorReinspectsPartialStateAndClearsWorkingFlag() async {
      let installed = ShaarCLIInspection(
        status: .installed(path: "/usr/local/bin/shaar"),
        bundleCLIPath: "/Applications/Shaar.app/Contents/MacOS/shaar",
        localBinDirectory: "/var/empty/.local/bin",
        localBinOnPATH: true,
        hasRemovableShaarSymlink: true,
        shellPathSnippet: ShaarCLIPathInstaller.localBinShellSnippet,
        mcpConfigJSON: ShaarCLIPathInstaller.mcpConfigJSON(executablePath: "/usr/local/bin/shaar"))
      let afterPartialRemove = ShaarCLIInspection(
        status: .conflict(path: "/usr/local/bin/shaar"),
        bundleCLIPath: installed.bundleCLIPath,
        localBinDirectory: installed.localBinDirectory,
        localBinOnPATH: true,
        hasRemovableShaarSymlink: false,
        shellPathSnippet: installed.shellPathSnippet,
        mcpConfigJSON: installed.mcpConfigJSON)

      let controller = ControlledCLIInstaller(
        inspectResult: afterPartialRemove,
        installResult: installed,
        removeError: ShaarCLIPathInstallerError.unlinkFailed(
          path: "/usr/local/bin/shaar", errnoCode: EACCES))
      let model = SettingsAIAgentsModel(
        cliInstaller: controller,
        pasteboard: NoOpSettingsAIAgentsPasteboard(),
        initialInspection: installed)

      await model.removeCLI()
      #expect(!model.isWorkingOnCLI)
      #expect(model.cliError == SettingsAIAgentsStrings.cliRemoveFailure)
      #expect(model.cliInspection == afterPartialRemove)
      #expect(!model.canRemoveCLI)
    }

    @Test func mcpCopyDisabledWhenMovedOrUnavailableAndConflictWarningIsolatesPath() {
      let movedInspection = ShaarCLIInspection(
        status: .moveToApplicationsRequired(
          path: "/Volumes/Shaar/Shaar.app", reason: .diskImageVolume),
        bundleCLIPath: "/Volumes/Shaar/Shaar.app/Contents/MacOS/shaar",
        localBinDirectory: "/var/empty/.local/bin",
        localBinOnPATH: false,
        hasRemovableShaarSymlink: false,
        shellPathSnippet: ShaarCLIPathInstaller.localBinShellSnippet,
        mcpConfigJSON: "{}")
      let pasteboard = NoOpSettingsAIAgentsPasteboard()
      let model = SettingsAIAgentsModel(
        pasteboard: pasteboard,
        initialInspection: movedInspection)

      #expect(!model.canCopyMCPConfig)
      model.copyMCPConfigJSON()
      #expect(pasteboard.copiedStrings.isEmpty)

      let warning = SettingsAIAgentsStrings.conflictWarning(path: "/usr/local/bin/shaar")
      #expect(warning.contains("\u{2066}/usr/local/bin/shaar\u{2069}"))
    }

    @Test func extensionAuditDetectsBroadHostPatternsAndSiteAccess() {
      let profileID = UUID()
      let disabledAllURLs = ManagedExtension(
        id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        name: "Disabled Helper",
        version: "1.0",
        description: "Disabled",
        enabled: false,
        mayDisable: true,
        permissions: [],
        hostPermissions: ["<all_urls>"])
      let enabledSchemeWildcard = ManagedExtension(
        id: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        name: "Page Reader",
        version: "1.0",
        description: "Reads pages",
        enabled: true,
        mayDisable: true,
        permissions: [],
        hostPermissions: ["https://*/"])
      let enabledSiteAccess = ManagedExtension(
        id: "cccccccccccccccccccccccccccccccc",
        name: "All Sites Access",
        version: "1.0",
        description: "All sites",
        enabled: true,
        mayDisable: true,
        permissions: [],
        hostPermissions: [],
        siteAccess: ExtensionSiteAccess.onAllSites.rawValue)

      let disabledManager = ExtensionManagerModel(
        profileID: profileID, extensions: [disabledAllURLs])
      #expect(
        !SettingsAIAgentsExtensionAudit.warning(
          for: profileID, extensionManager: disabledManager, sharedExtensions: nil
        ).hasAnyWarning)

      for ext in [enabledSchemeWildcard, enabledSiteAccess] {
        let manager = ExtensionManagerModel(profileID: profileID, extensions: [ext])
        let warning = SettingsAIAgentsExtensionAudit.warning(
          for: profileID, extensionManager: manager, sharedExtensions: nil)
        #expect(warning.hasActiveAllURLsExtensions)
        #expect(!warning.hasActiveGlobalExtensions)
        #expect(warning.message != nil)
      }

      #expect(SettingsAIAgentsExtensionAudit.isBroadHostPattern("http://*/"))
      #expect(SettingsAIAgentsExtensionAudit.isBroadHostPattern("https://*/"))
      #expect(SettingsAIAgentsExtensionAudit.isBroadHostPattern("*://*/"))
      #expect(SettingsAIAgentsExtensionAudit.isBroadHostPattern("<all_urls>"))
    }

    @Test func aiAgentsSettingsPaneAndActivitySlotLayOutWithoutSideEffects() {
      let profileID = UUID()
      let profile = BrowserSettingsProfile(
        id: profileID,
        name: "Work",
        color: ProfileColorChoice(tint: .lavender),
        symbol: "briefcase",
        spaces: [],
        accounts: [
          ConnectedAccount(
            provider: .google, email: "alex@example.com", name: "Alex", photoURL: nil,
            photoData: nil)
        ])
      let store = InMemorySettingsAIAgentsStore(
        enabledProfiles: [profileID],
        approvals: [
          AIAgentApprovalRecord(
            id: "approval-1",
            agentID: "com.example.verified",
            displayName: "Verified Client",
            trustTier: .verifiedApp,
            profileID: profileID,
            permissionLevel: .askBeforeSensitive),
          AIAgentApprovalRecord(
            id: "approval-2",
            agentID: "cli-terminal",
            displayName: "Terminal",
            trustTier: .localCLI,
            profileID: profileID,
            permissionLevel: .readOnly,
            duration: .always),
        ])
      let model = SettingsAIAgentsModel(
        store: store,
        cliInstaller: PassiveShaarCLIPathInstaller(),
        pasteboard: NoOpSettingsAIAgentsPasteboard(),
        profileIDs: [profileID],
        refreshesCLIStatusOnAppear: false)

      let view = BrowserSettingsView(
        profiles: [profile],
        searchEngines: [BrowserSettingsChoice(id: "google", title: "Google")],
        selectedProfileID: .constant(profileID),
        sidebarInitiallyVisible: .constant(true),
        selectedSearchEngine: .constant("google"),
        httpsOnlyModeEnabled: { _ in true },
        onSetHttpsOnlyMode: { _, _ in true },
        initialSection: .aiAgents,
        aiAgentsConfiguration: BrowserSettingsAIAgentsConfiguration(
          aiAgentsEngineSupported: true,
          model: model,
          activityLog: { AnyView(Section("Recent activity") { Text("No activity yet.") }) }))

      let host = NSHostingView(rootView: view)
      host.frame = NSRect(x: 0, y: 0, width: 720, height: 560)
      host.layoutSubtreeIfNeeded()
      #expect(host.bounds.size == NSSize(width: 720, height: 560))
      #expect(host.fittingSize.width >= 600)
      #expect(host.fittingSize.height >= 440)
    }

    @Test func liveModelStartsDisabledUntilRefreshAndSurfacesStorageWarningAndEligibility()
      throws
    {
      let root = FileManager.default.temporaryDirectory.appending(
        path: "shaar-live-settings-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: root) }

      let preferences = BrowserPreferencesStore(fileURL: root.appending(path: "prefs.json"))
      let controlStore = AgentControlStore(
        directoryURL: root.appending(path: "agent-control", directoryHint: .isDirectory),
        keyProvider: InMemoryAgentIntegrityKeyProvider())
      let profileID = UUID()
      let verifiedPeer = AgentPeerKey.verifiedCode(
        teamID: "TEAM123456",
        signingID: "com.example.verified",
        requirementHashHex: String(repeating: "a", count: 64))
      let ephemeralPeer = AgentPeerKey.pairedGrant(grantID: UUID())
      let fixedNow = Date(timeIntervalSince1970: 1_750_000_123)

      try controlStore.grantApproval(
        AgentPersistentApproval(
          peerKey: verifiedPeer,
          profileID: profileID,
          level: .ask,
          displayName: "Verified App",
          lifetime: .untilQuit))
      try controlStore.grantApproval(
        AgentPersistentApproval(
          peerKey: ephemeralPeer,
          profileID: profileID,
          level: .read,
          displayName: "Ephemeral Script",
          lifetime: .untilQuit))

      // Unsupported engine blocks enabling/upgrades, but allows downgrades and revocations.
      let unsupportedStore = LiveSettingsAIAgentsStore(
        preferences: preferences,
        controlStore: controlStore,
        engineSupported: false,
        now: { fixedNow })
      let records = unsupportedStore.approvedAgents()
      let verifiedRecord = try #require(records.first { $0.displayName == "Verified App" })
      let ephemeralRecord = try #require(records.first { $0.displayName == "Ephemeral Script" })
      #expect(verifiedRecord.isEligibleForAlwaysApproval)
      #expect(!ephemeralRecord.isEligibleForAlwaysApproval)
      #expect(ephemeralRecord.allowedDurations == [.untilQuit])
      #expect(ephemeralRecord.pickerDurations == [.untilQuit])

      // An ineligible record that still holds `.always` retains `.always` in pickerDurations
      // so the Picker tag matches and the user can downgrade to `.untilQuit`.
      let legacyIneligibleAlways = AIAgentApprovalRecord(
        id: "legacy-always",
        agentID: "legacy-ephemeral",
        displayName: "Legacy Ephemeral",
        trustTier: .localCLI,
        profileID: profileID,
        permissionLevel: .askBeforeSensitive,
        duration: .always,
        isEligibleForAlwaysApproval: false)
      #expect(legacyIneligibleAlways.allowedDurations == [.untilQuit])
      #expect(legacyIneligibleAlways.pickerDurations == [.untilQuit, .always])

      #expect(throws: Error.self) {
        try unsupportedStore.setProfileEnabled(true, for: profileID)
      }
      #expect(throws: Error.self) {
        try unsupportedStore.setPermissionLevel(.fullControl, for: verifiedRecord.id)
      }
      #expect(throws: Error.self) {
        try unsupportedStore.setApprovalDuration(.always, for: verifiedRecord.id)
      }
      // Downgrade and revoke remain allowed when engine is unsupported.
      try unsupportedStore.setPermissionLevel(.readOnly, for: verifiedRecord.id)
      #expect(
        unsupportedStore.approvedAgents().first { $0.id == verifiedRecord.id }?.permissionLevel
          == .readOnly)

      // Supported engine enables profile, passes `now` on lifetime update, and revokes on disable.
      var approvalsChangedCount = 0
      let supportedStore = LiveSettingsAIAgentsStore(
        preferences: preferences,
        controlStore: controlStore,
        engineSupported: true,
        now: { fixedNow },
        onApprovalsChanged: { approvalsChangedCount += 1 })
      try supportedStore.setProfileEnabled(true, for: profileID)
      #expect(supportedStore.isProfileEnabled(profileID))
      try supportedStore.setApprovalDuration(.always, for: verifiedRecord.id)
      #expect(controlStore.approval(for: verifiedPeer, profileID: profileID)?.updatedAt == fixedNow)

      // Live model using a DMG bundle immediately reports moveToApplicationsRequired and stays disabled until refresh.
      let dmgInstaller = ShaarCLIPathInstaller(
        bundleURL: URL(fileURLWithPath: "/Volumes/Shaar/Shaar.app"),
        homeDirectoryURL: root,
        allowTemporaryBundlePathForTesting: false)
      let liveModel = SettingsAIAgentsModel.live(
        store: supportedStore,
        cliInstaller: dmgInstaller,
        profileIDs: [profileID])
      #expect(!liveModel.hasCompletedInitialCLIRefresh)
      #expect(!liveModel.canInstallCLI)
      #expect(!liveModel.canCopyMCPConfig)
      if case .moveToApplicationsRequired(_, let reason) = liveModel.cliInspection.status {
        #expect(reason == .diskImageVolume)
      } else {
        Issue.record("Expected moveToApplicationsRequired for DMG bundle")
      }

      // Disabling a profile revokes its approvals and refreshes model.approvedAgents.
      liveModel.setProfileEnabled(false, for: profileID)
      #expect(!liveModel.isProfileEnabled(profileID))
      #expect(liveModel.approvedAgents.isEmpty)
      #expect(approvalsChangedCount >= 2)

      // Rejected profile mutation bumps storeRevision and targets profilesSection.
      let unsupportedModel = SettingsAIAgentsModel(
        store: unsupportedStore,
        cliInstaller: PassiveShaarCLIPathInstaller(),
        pasteboard: NoOpSettingsAIAgentsPasteboard(),
        profileIDs: [profileID])
      let revisionBefore = unsupportedModel.storeRevision
      unsupportedModel.setProfileEnabled(true, for: profileID)
      #expect(unsupportedModel.storeRevision > revisionBefore)
      #expect(unsupportedModel.storeError == SettingsAIAgentsStrings.storeUpdateFailure)
      #expect(unsupportedModel.storeErrorSection == .profiles)

      // Storage warning surfaces through model.
      let warnedStore = InMemorySettingsAIAgentsStore(
        storageWarning: "Saved AI control approvals failed integrity verification.")
      let warnedModel = SettingsAIAgentsModel(store: warnedStore)
      #expect(warnedModel.storageWarning == warnedStore.storageWarning)
    }
  }
#endif
