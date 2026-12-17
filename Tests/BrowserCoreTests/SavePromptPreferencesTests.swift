// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

struct SavePromptPreferencesTests {
  @Test func cardAndAddressOffersAreOnByDefault() throws {
    let name = "save-prompt-preferences-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }

    #expect(SavePromptPreferences.offersCardsAndAddresses(defaults: defaults))
    #expect(SavePromptPreferences.browserWindowKinds(defaults: defaults) == [.card, .address])
  }

  @Test func turningTheSettingOffPersistsAndRemovesCardAndAddressOffers() throws {
    let name = "save-prompt-preferences-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }

    defaults.set(false, forKey: SavePromptPreferences.cardsAndAddressesKey)
    let reopened = try #require(UserDefaults(suiteName: name))

    #expect(!SavePromptPreferences.offersCardsAndAddresses(defaults: reopened))
    #expect(SavePromptPreferences.browserWindowKinds(defaults: reopened).isEmpty)

    reopened.set(true, forKey: SavePromptPreferences.cardsAndAddressesKey)
    #expect(SavePromptPreferences.browserWindowKinds(defaults: defaults) == [.card, .address])
  }

  @Test func browserWindowsNeverOfferToSavePasswords() throws {
    let name = "save-prompt-preferences-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }

    for enabled in [true, false] {
      defaults.set(enabled, forKey: SavePromptPreferences.cardsAndAddressesKey)
      #expect(!SavePromptPreferences.browserWindowKinds(defaults: defaults).contains(.password))
    }
  }
}
