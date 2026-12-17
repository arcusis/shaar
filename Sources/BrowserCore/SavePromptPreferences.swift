// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The Settings switch "Offer to save cards and addresses". It is on until the user turns it off.
public enum SavePromptPreferences {
  public static let cardsAndAddressesKey = "settingsOfferToSaveCardsAndAddresses"

  public static func offersCardsAndAddresses(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: cardsAndAddressesKey) as? Bool ?? true
  }

  /// The offers browser and mini windows show. Password offers are never among them.
  public static func browserWindowKinds(
    defaults: UserDefaults = .standard
  ) -> Set<SavePromptRequest.Kind> {
    offersCardsAndAddresses(defaults: defaults) ? SavePromptRequest.Kind.browserWindowOffers : []
  }
}
