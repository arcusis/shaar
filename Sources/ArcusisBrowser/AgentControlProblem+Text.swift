// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore

  extension AgentControlProblem {
    /// What Settings says in place of the switch.
    var text: String {
      switch self {
      case .locked:
        SettingsL10n.string(
          "AI control is off because the Keychain is locked. Unlock your Mac and try again.")
      case .refused(let code):
        SettingsL10n.format(
          "AI control is off because macOS did not open its saved settings (error %@). Nothing was changed. Try again.",
          .string(String(code)))
      case .damaged:
        SettingsL10n.string(
          "AI control is off because its saved settings are damaged. They stay as they are until you choose to start again. Starting again also forgets which agents you stopped."
        )
      case .newer:
        SettingsL10n.string(
          "AI control is off because a newer version of Shaar saved its settings. Update Shaar to use it."
        )
      case .inTheWay(let place):
        SettingsL10n.format(
          "AI control is off because a folder is in the place of its saved settings: %@. Move this folder away and try again.",
          .string(place))
      case .cannotLock(let place):
        SettingsL10n.format(
          "The change was not saved because another program is using this file: %@. Close other copies of Shaar and try again. If that does not help, delete this file.",
          .string(place))
      case .notAvailable:
        SettingsL10n.string(
          "AI control is off because this copy of Shaar cannot use the protected Keychain of macOS."
        )
      }
    }
  }

  extension AgentControlStore {
    var unsavedChangesText: String? {
      guard hasUnsavedChanges else { return nil }
      return SettingsL10n.string(
        "The last change could not be saved. It counts until you quit Shaar. If it still cannot be saved then, AI control is off at the next start."
      )
    }
  }
#endif
