// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser

/// Each extension once, with what it does in every profile.
@MainActor struct InstalledExtensionTests {
  private let work = UUID()
  private let family = UUID()
  private let studio = UUID()

  private var profiles: [(id: UUID, name: String)] {
    [(work, "Work"), (family, "Family"), (studio, "Studio")]
  }

  @Test func anExtensionOfSeveralProfilesIsListedOnce() {
    let list = InstalledExtension.list(
      profiles: profiles,
      copies: [work: [copy("Notes")], family: [copy("Notes", enabled: false)]], shared: [])

    #expect(list.map(\.name) == ["Notes"])
    #expect(list[0].places.map(\.state) == [.on, .off, .notInstalled])
    #expect(!list[0].isInAllProfiles)
  }

  @Test func namesAreInTheOrderOfTheLanguage() {
    let list = InstalledExtension.list(
      profiles: profiles, copies: [work: [copy("Zoom"), copy("אב"), copy("apple")]], shared: [],
      language: .hebrew)

    #expect(list.map(\.name) == ["אב", "apple", "Zoom"])
  }

  @Test func aSharedExtensionSaysWhyAProfileHasNoCopy() {
    let row = SharedExtensionSettingsRow(
      id: copy("Notes").id, name: "Notes", version: "1",
      profiles: [
        work: .init(name: "Work", enabled: true, pending: false, failed: false),
        family: .init(name: "Family", enabled: nil, pending: false, failed: false, optedOut: true),
        studio: .init(name: "Studio", enabled: nil, pending: true, failed: false),
      ])
    let list = InstalledExtension.list(
      profiles: profiles, copies: [work: [copy("Notes")]], shared: [row])

    #expect(list[0].isInAllProfiles)
    #expect(list[0].places.map(\.state) == [.on, .removed, .installing])
    #expect(
      list[0].summary(language: .english) == "Removed from Family · Installing in Studio")
  }

  @Test func theSharedListSpeaksForAProfileThatHasNotAnswered() {
    let row = SharedExtensionSettingsRow(
      id: copy("Notes").id, name: "Notes", version: "1",
      profiles: [
        work: .init(name: "Work", enabled: true, pending: false, failed: false),
        family: .init(name: "Family", enabled: false, pending: false, failed: false),
      ])
    let list = InstalledExtension.list(
      profiles: [(work, "Work"), (family, "Family")], copies: [:], shared: [row])

    #expect(list[0].places.map(\.state) == [.on, .off])
  }

  @Test func aSharedExtensionWithoutAnyCopyIsStillListed() {
    let row = SharedExtensionSettingsRow(
      id: copy("Notes").id, name: "Notes", version: "1",
      profiles: [work: .init(name: "Work", enabled: nil, pending: false, failed: true)])
    let list = InstalledExtension.list(profiles: [(work, "Work")], copies: [:], shared: [row])

    #expect(list.map(\.name) == ["Notes"])
    #expect(list[0].places.map(\.state) == [.failed])
  }

  @Test func theSummaryNamesTheProfiles() {
    func summary(_ states: [ExtensionPlace.State], shared: Bool) -> String {
      InstalledExtension(
        id: "a", name: "Notes", version: "1", isInAllProfiles: shared,
        places: zip(profiles, states).map {
          ExtensionPlace(profileID: $0.id, profileName: $0.name, state: $1, mayDisable: true)
        }
      ).summary(language: .english)
    }

    #expect(summary([.on, .on, .on], shared: true) == "On in all profiles")
    #expect(summary([.on, .off, .off], shared: true) == "Off in Family, Studio")
    #expect(summary([.on, .notInstalled, .on], shared: false) == "Only in Work, Studio")
    #expect(summary([.on, .off, .notInstalled], shared: false) == "Only in Work · Off in Family")
    #expect(summary([.off, .notInstalled, .notInstalled], shared: false) == "Off in Work")
    #expect(summary([.on], shared: false) == "On")
    #expect(summary([.off], shared: true) == "Off")
  }

  @Test func theSwitchForAllProfilesCountsOnlyInstalledCopies() {
    let list = InstalledExtension.list(
      profiles: profiles,
      copies: [work: [copy("Notes")], family: [copy("Notes", enabled: false)]], shared: [])

    #expect(list[0].installedPlaces.map(\.profileID) == [work, family])
  }

  private func copy(_ name: String, enabled: Bool = true) -> ManagedExtension {
    let letters = Array("abcdefghijklmnop")
    let id = String(name.unicodeScalars.map { letters[Int($0.value % 16)] })
    return ManagedExtension(
      id: id.padding(toLength: 32, withPad: "a", startingAt: 0), name: name, version: "1",
      description: "", enabled: enabled, mayDisable: true, permissions: [], hostPermissions: [])
  }
}
