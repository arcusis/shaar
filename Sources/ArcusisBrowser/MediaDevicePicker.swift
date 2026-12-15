// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// Chooses the camera or microphone a site uses. Nil selects the system default; a selected
/// device that is no longer connected shows as the system default.
struct MediaDevicePicker: View {
  let kind: MediaCaptureKind
  let devices: [MediaCaptureDevice]
  let selection: String?
  let select: (String?) -> Void

  var body: some View {
    Picker(selection: Binding(get: { connectedSelection }, set: { select($0) })) {
      Text(PanelsL10n.string("System default")).tag(String?.none)
      ForEach(devices) { device in
        Text(device.name).tag(Optional(device.id))
      }
    } label: {
      Label(kind.title, systemImage: kind.symbol)
    }
    .pickerStyle(.menu)
    .help(kind.pickerHelp)
    .accessibilityLabel(kind.pickerHelp)
  }

  private var connectedSelection: String? {
    devices.contains { $0.id == selection } ? selection : nil
  }
}

extension MediaCaptureKind {
  var title: String {
    switch self {
    case .camera: PanelsL10n.string("Camera")
    case .microphone: PanelsL10n.string("Microphone")
    }
  }

  var symbol: String {
    switch self {
    case .camera: WebsitePermissionKind.camera.symbol
    case .microphone: WebsitePermissionKind.microphone.symbol
    }
  }

  var pickerHelp: String {
    switch self {
    case .camera: PanelsL10n.string("Choose the camera this site uses")
    case .microphone: PanelsL10n.string("Choose the microphone this site uses")
    }
  }
}
