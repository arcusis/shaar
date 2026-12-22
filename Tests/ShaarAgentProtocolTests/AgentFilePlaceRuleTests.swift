// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import Testing

@testable import ShaarAgentProtocol

@Suite
struct AgentFilePlaceRuleTests {
  private static let rule = AgentFilePlaceRule(
    homeFolder: "/Users/example", temporaryFolder: "/var/folders/ab/cd/T/")

  @Test(arguments: [
    "/Users/example/Documents/report.pdf",
    "/Users/example/report.pdf",
    "/Users/example/Projects/shop/environment.txt",
    "/Users/example/Projects/Library/index.txt",
    "/Users/example/Projects/report..v2.txt",
    "/Users/example/Library/Mobile Documents/com~apple~CloudDocs/report.pdf",
    "/Users/example/Library/CloudStorage/Drive/report.pdf",
    "/Users/Shared/report.pdf",
    "/Volumes/Backup/report.pdf",
    "/tmp/report.pdf",
    "/private/tmp/report.pdf",
    "/var/folders/ab/cd/T/report.pdf",
    "/private/var/folders/ab/cd/T/job/report.pdf",
  ])
  func placesOfPeopleAreOpenForBothUses(path: String) {
    for use in AgentFilePlaceRule.Use.allCases {
      #expect(!Self.rule.refuses(path, for: use), "\(use)")
    }
  }

  @Test(arguments: [
    // Hidden parts, at any depth and everywhere.
    "/Users/example/.ssh/id_ed25519",
    "/Users/example/.pgpass",
    "/Users/example/.password-store/mail.gpg",
    "/Users/example/.local/bin/tool",
    "/Users/example/Projects/shop/.env",
    "/Users/example/Projects/shop/.git/hooks/pre-commit",
    "/Users/example/Library/Mobile Documents/com~apple~CloudDocs/.secrets/a.txt",
    "/Users/example/Library/CloudStorage/Drive/.env",
    "/Volumes/Backup/.ssh/id_ed25519",
    "/tmp/shop/.git/config",
    "/var/folders/ab/cd/T/.env",
    "/Users/example/.\u{301}hidden/a.txt",
    // The library of the user.
    "/Users/example/Library",
    "/Users/example/Library/notes.txt",
    "/Users/example/Library/Keychains/login.db",
    "/Users/example/Library/Application Support/Any App/data.sqlite",
    "/Users/example/Library/Input Methods/a.txt",
    "/Users/example/Library/LaunchAgents/start.plist",
    "/Users/example/Library/Mobile Documents",
    "/Users/example/Library/\u{301}a.txt",
    // The system.
    "/etc/hosts",
    "/private/etc/hosts",
    "/var/db/a.txt",
    "/private/var/at/tabs/sample",
    "/var/folders/ab/cd/C/cache.db",
    "/var/folders/ab/cd/Tools/a.txt",
    "/System/Library/a.txt",
    "/System/Volumes/Data/Users/example/Documents/report.pdf",
    "/Library/Preferences/a.plist",
    "/Applications/Any.app/Contents/Info.plist",
    "/usr/local/bin/tool",
    "/opt/homebrew/bin/tool",
    "/bin/sh",
    "/sbin/mount",
    "/dev/null",
    "/a.txt",
    // Other spellings of the same places.
    "/users/EXAMPLE/library/keychains/login.db",
    "/Users/example/Projects/shop/.ENV",
    "/ETC/hosts",
    "/PRIVATE/ETC/hosts",
    "//etc//hosts",
    "/Users/example/./Library/./notes.txt",
    "/Users/example/Documents/../Library/notes.txt",
    // No full path.
    "",
    "/",
    "Documents/report.pdf",
  ])
  func hiddenPartsAppDataAndTheSystemAreRefusedForBothUses(path: String) {
    for use in AgentFilePlaceRule.Use.allCases {
      #expect(Self.rule.refuses(path, for: use), "\(use)")
    }
  }

  @Test func unicodeFormsOfOneNameAreTheSamePlace() {
    let rule = AgentFilePlaceRule(homeFolder: "/Volumes/Homes/ren\u{E9}", temporaryFolder: "/var/t")
    #expect(rule.refuses("/Volumes/Homes/rene\u{301}/Library/notes.txt", for: .upload))
    #expect(!rule.refuses("/Volumes/Homes/rene\u{301}/Documents/notes.txt", for: .upload))
  }

  @Test func theApplicationsOfTheUserCanBeReadButNotWritten() {
    let path = "/Users/example/Applications/Any.app/Contents/readme.txt"
    #expect(!Self.rule.refuses(path, for: .upload))
    #expect(Self.rule.refuses(path, for: .write))
  }

  @Test(arguments: [
    "server.pem", "server.key", "identity.p12", "identity.PFX", "passwords.kdbx",
    "login.keychain-db", "team.mobileprovision", "AuthKey_SAMPLE.p8", "server.ppk", "release.jks",
    "release.keystore", "old.keychain", "passwords.kdb", "office.ovpn", "backup.gpg", "export.1pux",
    "production.env", "id_rsa", "ID_ED25519", "id_ecdsa_office",
  ])
  func keyAndPasswordFilesAreRefusedOnlyForUploads(name: String) {
    #expect(Self.rule.refuses("/Users/example/Documents/\(name)", for: .upload))
    #expect(!Self.rule.refuses("/Users/example/Documents/\(name)", for: .write))
    #expect(!Self.rule.refuses("/Users/example/Documents/about \(name).txt", for: .upload))
  }

  @Test func theAppDataOfOtherAccountsIsRefused() {
    for use in AgentFilePlaceRule.Use.allCases {
      #expect(Self.rule.refuses("/Users/someone/Library/Keychains/login.db", for: use))
      #expect(Self.rule.refuses("/Users/someone/Library", for: use))
    }
    #expect(Self.rule.refuses("/Users/someone/Applications/Any.app/a.txt", for: .write))
  }

  @Test func nothingIsOpenWhileTheHomeFolderIsNotKnown() {
    let rule = AgentFilePlaceRule(homeFolder: "", temporaryFolder: "/var/t")
    for path in ["/Users/example/Library/Keychains/login.db", "/tmp/a.txt", "/var/t/a.txt"] {
      #expect(rule.refuses(path, for: .upload))
      #expect(rule.refuses(path, for: .write))
    }
  }

  @Test func aHomeFolderOutsideTheUsualPlaceKeepsItsOwnRule() {
    let rule = AgentFilePlaceRule(homeFolder: "/Network/people/sample", temporaryFolder: "/var/t")
    #expect(!rule.refuses("/Network/people/sample/Documents/report.pdf", for: .upload))
    #expect(rule.refuses("/Network/people/sample/Library/notes.txt", for: .upload))
    #expect(rule.refuses("/Network/people/other/report.pdf", for: .upload))
  }

  @Test func aHomeFolderAtTheTopOfTheDiskOpensNothing() {
    let rule = AgentFilePlaceRule(homeFolder: "/", temporaryFolder: "")
    #expect(rule.refuses("/etc/hosts", for: .upload))
    #expect(rule.refuses("/opt/tool", for: .write))
  }

  @Test func theRuleOfThisAccountKnowsItsHomeAndItsTemporaryFolder() {
    let home = NSHomeDirectoryForUser(NSUserName()) ?? ""
    let rule = AgentFilePlaceRule.currentUser
    #expect(rule.refuses("\(home)/Library/notes.txt", for: .upload))
    #expect(!rule.refuses("\(home)/Documents/notes.txt", for: .upload))
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("notes.txt")
    #expect(!rule.refuses(temporary.path, for: .write))
  }

  /// The path is fine when it is judged and a link when it is opened: the second look at the opened
  /// file refuses it.
  @Test func aLinkSwappedInBetweenIsSeenOnTheOpenedFile() throws {
    let base = FileManager.default.temporaryDirectory
      .appendingPathComponent("place-rule-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let files = FileManager.default
    let shared = base.appendingPathComponent("shared", isDirectory: true)
    let secret = base.appendingPathComponent(".secret", isDirectory: true)
    for folder in [shared, secret] {
      try files.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data("text".utf8).write(to: folder.appendingPathComponent("a.txt"))
    }
    let path = shared.appendingPathComponent("a.txt").path
    let rule = AgentFilePlaceRule.currentUser
    #expect(!rule.refuses(path, for: .upload))

    try files.removeItem(at: shared)
    try files.createSymbolicLink(at: shared, withDestinationURL: secret)
    #expect(!rule.refuses(path, for: .upload))

    let descriptor = Darwin.open(path, O_RDONLY | O_CLOEXEC)
    try #require(descriptor >= 0)
    defer { Darwin.close(descriptor) }
    let real = try #require(AgentFilePlaceRule.realPath(of: descriptor))
    #expect(real.hasSuffix("/.secret/a.txt"))
    #expect(rule.refuses(real, for: .upload))
  }
}
