// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CSQLite
import Foundation
import Testing

@testable import BrowserCore

/// All profiles are invented.
struct BrowserProfileListTests {
  @Test(arguments: [BrowserImportSource.chrome, .edge, .brave])
  func profilesArriveWithNamesInTheOrderOfThePerson(_ source: BrowserImportSource) throws {
    let folder = try ProfileFixture()
    try folder.makeFolders(
      "Default", "Profile 1", "Profile 2", "Profile 10", "Guest Profile", "Profile 5")
    let state = """
      {"profile":{"profiles_order":["Profile 2"],"info_cache":{
        "Profile 10":{"name":"Ten"},"Default":{"name":"Home"},"Profile 1":{"name":" "},
        "Profile 2":{"name":"Work\\nplace"},"Guest Profile":{"name":"Guest"},
        "Profile 5":{"name":"Short","is_ephemeral":true},"Profile 6":{"name":"Deleted"},
        "../Default":{"name":"Outside"},"..":{"name":"Above"},"":{"name":"Empty"}}}}
      """
    try folder.write(Data(state.utf8), to: "Local State")

    let profiles = try BrowserProfileList.read(folder.url, source: source)

    #expect(profiles.map(\.id) == ["Profile 2", "Default", "Profile 1", "Profile 10"])
    #expect(profiles.map(\.name) == ["Work place", "Home", nil, "Ten"])
    #expect(profiles[1].url.lastPathComponent == "Default")
  }

  @Test func aNameThatNobodyChoseCountsOnlyBesideOthers() throws {
    let folder = try ProfileFixture()
    try folder.makeFolders("Default", "Profile 1")
    let first = #""Default":{"name":"Your browser","is_using_default_name":true}"#
    func names(_ profiles: String) throws -> [String?] {
      let state = #"{"profile":{"info_cache":{\#(profiles)}}}"#
      try folder.write(Data(state.utf8), to: "Local State")
      return try BrowserProfileList.read(folder.url, source: .edge).map(\.name)
    }

    #expect(try names(first) == [nil])
    #expect(try names(first + #","Guest Profile":{"name":"Guest"}"#) == [nil])
    #expect(try names(first + #","Profile 1":{"name":"Work"}"#) == ["Your browser", "Work"])
    #expect(try names(#""Default":{"name":"Mine","is_using_default_name":false}"#) == ["Mine"])
  }

  @Test func withoutTheListTheFoldersTell() throws {
    let folder = try ProfileFixture()
    try folder.makeFolders("Profile 11", "Profile 2", "Default", "Profile x", "Crashpad")
    try folder.write(Data("damaged".utf8), to: "Local State")

    let profiles = try BrowserProfileList.read(folder.url, source: .chrome)

    #expect(profiles.map(\.id) == ["Default", "Profile 2", "Profile 11"])
    #expect(profiles.allSatisfy { $0.name == nil })
  }

  @Test func firefoxProfilesComeFromTheListAndFromTheNewerGroups() throws {
    let folder = try ProfileFixture()
    try folder.makeFolders(
      "Profiles/aa.old", "Profiles/bb.release", "Profiles/cc.work", "Profiles/dd.alone",
      "Profiles/ee.lost")
    let list = """
      [Profile1]
      Name=old
      IsRelative=1
      Path=Profiles/aa.old

      [Profile0]
      Name=default-release
      IsRelative=1
      Path=Profiles/bb.release
      StoreID=1234abcd

      [Profile2]
      Name=Elsewhere
      IsRelative=0
      Path=/private/tmp

      [Profile3]
      Name=Above
      IsRelative=1
      Path=../Outside

      [Profile4]
      Name=Alone
      IsRelative=1
      Path=Profiles/dd.alone
      StoreID=../../missing

      [Profile5]
      Name=Lost group
      IsRelative=1
      Path=Profiles/ee.lost
      StoreID=ffff

      [General]
      StartWithLastProfile=1
      no value

      [Install4F96D1932A9F858E]
      Default=Profiles/bb.release
      Locked=1
      """
    try folder.write(Data(list.utf8), to: "profiles.ini")
    try folder.makeFolders("Profile Groups")
    try makeGroup(at: folder.url.appending(path: "Profile Groups/1234abcd.sqlite"))

    let profiles = try BrowserProfileList.read(folder.url, source: .firefox)

    #expect(profiles.map(\.id) == ["bb.release", "cc.work", "aa.old", "dd.alone", "ee.lost"])
    #expect(profiles.map(\.name) == ["Home", "Work", "old", "Alone", "Lost group"])
  }

  @Test func namesThatFirefoxGivesItselfAreNotShown() throws {
    let folder = try ProfileFixture()
    try folder.makeFolders("Profiles/aa.default", "Profiles/bb.own")
    let list = """
      [Profile1]
      Name=default-release
      IsRelative=1
      Path=Profiles/aa.default

      [Profile0]
      Name=Reading
      IsRelative=1
      Path=Profiles/bb.own
      """
    try folder.write(Data(list.utf8), to: "profiles.ini")

    #expect(
      try BrowserProfileList.read(folder.url, source: .firefox).map(\.name) == [nil, "Reading"])
  }

  @Test func linksAreNotFollowed() throws {
    let folder = try ProfileFixture()
    let outside = try ProfileFixture()
    try folder.makeFolders("Profile 1")
    try FileManager.default.createSymbolicLink(
      at: folder.url.appending(path: "Default"), withDestinationURL: outside.url)

    #expect(try BrowserProfileList.read(folder.url, source: .chrome).map(\.id) == ["Profile 1"])
  }

  @Test(arguments: BrowserImportSource.allCases)
  func aFolderWithoutProfilesIsRefused(_ source: BrowserImportSource) throws {
    let folder = try ProfileFixture()
    #expect(throws: BrowserImport.ImportError.self) {
      try BrowserProfileList.read(folder.url, source: source)
    }
    #expect(throws: BrowserImport.ImportError.self) {
      try BrowserProfileList.read(folder.url.appending(path: "missing"), source: source)
    }
  }

  @Test func aRefusalOfMacOSIsToldApart() throws {
    let folder = try ProfileFixture()
    try folder.write(Data("{}".utf8), to: "Local State")
    let file = folder.url.appending(path: "Local State")
    func setRights(_ rights: Int, _ url: URL) throws {
      try FileManager.default.setAttributes([.posixPermissions: rights], ofItemAtPath: url.path)
    }
    try setRights(0, file)
    #expect { try BrowserImportFileReader.read(file) } throws: { Self.isRefusal($0) }
    try setRights(0, folder.url)
    defer { try? setRights(0o700, folder.url) }
    #expect { try BrowserProfileList.read(folder.url, source: .chrome) } throws: {
      Self.isRefusal($0)
    }
    #expect(!Self.isRefusal(BrowserImport.ImportError.unsupported))
  }

  @Test func usualFoldersLieInTheHomeOfTheAccount() throws {
    let chrome = try #require(BrowserProfileList.usualFolder(of: .chrome))
    #expect(chrome.path.hasSuffix("/Library/Application Support/Google/Chrome"))
    #expect(BrowserProfileList.usualFolder(of: .edge)?.lastPathComponent == "Microsoft Edge")
    #expect(BrowserProfileList.usualFolder(of: .brave)?.lastPathComponent == "Brave-Browser")
    #expect(BrowserProfileList.usualFolder(of: .firefox)?.lastPathComponent == "Firefox")
    #expect(BrowserProfileList.usualFolder(of: .arc) == nil)
    #expect(BrowserProfileList.usualFolder(of: .safari) == nil)
  }

  private static func isRefusal(_ error: any Error) -> Bool {
    if case BrowserImport.ImportError.accessDenied = error { return true }
    return false
  }

  private func makeGroup(at url: URL) throws {
    var database: OpaquePointer?
    #expect(sqlite3_open(url.path, &database) == SQLITE_OK)
    defer { sqlite3_close(database) }
    let statements = """
      CREATE TABLE Profiles(id INTEGER PRIMARY KEY, path TEXT, name TEXT);
      INSERT INTO Profiles VALUES
        (1, 'Profiles/bb.release', 'Home'), (2, 'Profiles/cc.work', 'Work'),
        (3, 'Profiles/gone', 'Gone'), (4, NULL, 'Nowhere');
      """
    #expect(sqlite3_exec(database, statements, nil, nil, nil) == SQLITE_OK)
  }
}
