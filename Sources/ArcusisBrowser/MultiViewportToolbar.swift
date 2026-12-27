// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct MultiViewportToolbar: View {
  let model: DeveloperViewportModel
  @State private var address = ""
  @FocusState private var editingAddress: Bool

  var body: some View {
    HStack(spacing: 8) {
      Menu {
        ForEach(ViewportMatrix.allCases, id: \.self) { matrix in
          Button(InspectorToolsL10n.string(matrix.rawValue)) { model.start(matrix) }
        }
      } label: {
        Label(InspectorToolsL10n.string(model.matrix.rawValue), systemImage: "rectangle.split.3x1")
      }
      .fixedSize()
      .accessibilityHint(InspectorToolsL10n.string("Replace all viewports"))
      Divider().frame(height: 16)
      TextField(InspectorToolsL10n.string("Open in all viewports"), text: $address)
        .textFieldStyle(.plain)
        .environment(\.layoutDirection, .leftToRight)
        .focused($editingAddress)
        .onChange(of: model.viewports.first?.url, initial: true) { _, url in
          if !editingAddress { address = url ?? "" }
        }
        .onSubmit { model.navigate(address) }
        .disabled(model.viewports.isEmpty)
      Button {
        model.refresh()
      } label: {
        Label(InspectorToolsL10n.string("Refresh previews"), systemImage: "arrow.clockwise")
      }
      .labelStyle(.iconOnly)
      .disabled(model.viewports.isEmpty)
      Menu {
        ForEach(ViewportDevice.allCases, id: \.self) { device in
          Button(device.title) { model.add(device) }
        }
      } label: {
        Label(InspectorToolsL10n.string("Add viewport"), systemImage: "plus")
      }
      .labelStyle(.iconOnly)
      .disabled(!model.canAdd)
    }
    .controlSize(.small)
    .disabled(model.busy)
    .padding(.horizontal, 12)
    .frame(height: 36)
    .glassEffect(.regular, in: .rect(cornerRadius: 12))
  }
}

extension ViewportDevice {
  var title: String {
    switch self {
    case .iphone15Pro: InspectorToolsL10n.string("iPhone 15 Pro")
    case .ipad: InspectorToolsL10n.string("iPad")
    case .pixel8: InspectorToolsL10n.string("Pixel 8")
    case .desktop: InspectorToolsL10n.string("Desktop · 1280")
    case .desktop1440: InspectorToolsL10n.string("Desktop · 1440")
    }
  }
}
