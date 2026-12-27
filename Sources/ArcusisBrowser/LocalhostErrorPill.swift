// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

struct LocalhostErrorPill: View {
  let state: LocalhostErrorPillState
  let reduceMotion: Bool
  var language: BrowserLanguage = .currentLaunchLanguage

  var body: some View {
    Group {
      if state.count > 0 {
        HStack(spacing: 6) {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .accessibilityHidden(true)
          Text(
            BrowserLocalization.format(
              "Local errors: %d", table: "Panels", language: language,
              arguments: [.integer(state.count)])
          )
          .font(.caption.weight(.medium))
          .monospacedDigit()
          .lineLimit(1)
          Button(action: state.dismiss) {
            Image(systemName: "xmark")
              .font(.caption.weight(.semibold))
              .frame(width: 24, height: 24)
              .contentShape(Circle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(
            PanelsL10n.string("Dismiss local development errors", language: language)
          )
          .help(PanelsL10n.string("Dismiss local development errors", language: language))
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.primary.opacity(0.12)) }
        .transition(reduceMotion ? .identity : .opacity)
      }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: state.count > 0)
  }
}
