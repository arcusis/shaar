// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The frame that setup and New Profile share: progress at the top, one step, buttons at the bottom.
struct OnboardingFrame<Step: Hashable, Content: View, Leading: View, Trailing: View>: View {
  let step: Step
  let progress: OnboardingProgress
  @ViewBuilder let content: Content
  @ViewBuilder let leading: Leading
  @ViewBuilder let trailing: Trailing
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(spacing: 0) {
      header
      content
        .id(step)
        .transition(reduceMotion ? .identity : .opacity)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      Divider()
      footer
    }
    .ignoresSafeArea(.container, edges: .top)
    .background(Color(nsColor: .windowBackgroundColor))
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: step)
  }

  /// Moves the window. Everywhere else a click belongs to the controls.
  private var header: some View {
    progress
      .frame(maxWidth: .infinity, minHeight: OnboardingMetrics.headerHeight)
      .contentShape(Rectangle())
      .gesture(WindowDragGesture())
  }

  private var footer: some View {
    HStack(spacing: 12) {
      leading
      Spacer(minLength: 12)
      trailing
    }
    .controlSize(.large)
    .padding(.horizontal, OnboardingMetrics.footerMargin)
    .padding(.vertical, 16)
  }
}

enum OnboardingMetrics {
  static let headerHeight: CGFloat = 52
  static let margin: CGFloat = 40
  static let footerMargin: CGFloat = 24
  static let cardRadius: CGFloat = 12
}

/// How far the person is. VoiceOver reads it as one value.
struct OnboardingProgress: View {
  /// From 1.
  let number: Int
  let count: Int
  var language = BrowserLanguage.currentLaunchLanguage

  static func label(
    number: Int, count: Int, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.format(
      "Step %d of %d", table: "Settings", language: language,
      arguments: [.integer(number), .integer(count)])
  }

  var body: some View {
    HStack(spacing: 6) {
      ForEach(1...count, id: \.self) { item in
        Capsule()
          .fill(item <= number ? Color.accentColor : Color.secondary.opacity(0.3))
          .opacity(item < number ? 0.5 : 1)
          .frame(width: item == number ? 24 : 8, height: 5)
      }
    }
    .accessibilityRepresentation {
      ProgressView(value: Double(number), total: Double(count))
        .accessibilityLabel(Self.label(number: number, count: count, language: language))
    }
  }
}

/// The title of a step and the sentence below it. VoiceOver starts to read here when it appears.
struct OnboardingHeading: View {
  static let traits: AccessibilityTraits = .isHeader

  let title: String
  var message = ""
  var alignment = HorizontalAlignment.leading
  var font = Font.title.weight(.semibold)
  @AccessibilityFocusState private var isRead: Bool

  var body: some View {
    VStack(alignment: alignment, spacing: 8) {
      Text(title)
        .font(font)
        .accessibilityAddTraits(Self.traits)
        .accessibilityFocused($isRead)
      if !message.isEmpty {
        Text(message)
          .font(.body)
          .foregroundStyle(.secondary)
      }
    }
    .multilineTextAlignment(alignment == .center ? .center : .leading)
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .top))
    .task(id: title) { isRead = true }
  }
}

/// A quiet surface for something that stands apart from the text around it.
struct OnboardingCard<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: OnboardingMetrics.cardRadius, style: .continuous)
    content
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.primary.opacity(0.04), in: shape)
      .overlay(shape.strokeBorder(Color(nsColor: .separatorColor)))
  }
}

/// A row that is one large button. It shows hover, press and the keyboard focus.
struct OnboardingRowButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    Row(configuration: configuration)
  }

  private struct Row: View {
    let configuration: Configuration
    @State private var isPointedAt = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
      let shape = RoundedRectangle(cornerRadius: OnboardingMetrics.cardRadius, style: .continuous)
      configuration.label
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .background(Color.primary.opacity(strength), in: shape)
        .overlay(shape.strokeBorder(Color(nsColor: .separatorColor)))
        .contentShape([.interaction, .focusEffect], shape)
        .opacity(isEnabled ? 1 : 0.5)
        .onHover { isPointedAt = $0 }
    }

    private var strength: Double {
      if configuration.isPressed { return 0.14 }
      return isPointedAt && isEnabled ? 0.08 : 0.04
    }
  }
}
