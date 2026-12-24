// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import Foundation
import Testing

struct SavePromptPreferencesTests {
  @Test func cardAndAddressOffersAreOnByDefault() throws {
    let settings = try TemporaryDefaults()
    defer { settings.remove() }
    let defaults = settings.defaults

    #expect(SavePromptPreferences.offersCardsAndAddresses(defaults: defaults))
    #expect(SavePromptPreferences.browserWindowKinds(defaults: defaults) == [.card, .address])
  }

  @Test func turningTheSettingOffPersistsAndRemovesCardAndAddressOffers() throws {
    let settings = try TemporaryDefaults()
    defer { settings.remove() }
    let defaults = settings.defaults

    defaults.set(false, forKey: SavePromptPreferences.cardsAndAddressesKey)
    let reopened = try #require(UserDefaults(suiteName: settings.domain))

    #expect(!SavePromptPreferences.offersCardsAndAddresses(defaults: reopened))
    #expect(SavePromptPreferences.browserWindowKinds(defaults: reopened).isEmpty)

    reopened.set(true, forKey: SavePromptPreferences.cardsAndAddressesKey)
    #expect(SavePromptPreferences.browserWindowKinds(defaults: defaults) == [.card, .address])
  }

  @Test func browserWindowsNeverOfferToSavePasswords() throws {
    let settings = try TemporaryDefaults()
    defer { settings.remove() }
    let defaults = settings.defaults

    for enabled in [true, false] {
      defaults.set(enabled, forKey: SavePromptPreferences.cardsAndAddressesKey)
      #expect(!SavePromptPreferences.browserWindowKinds(defaults: defaults).contains(.password))
    }
  }
}
