// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import ShaarAgentProtocol
  import SwiftUI

  /// One question, with its buttons always in sight.
  struct AgentApprovalView: View {
    @Bindable var model: AgentApprovalModel
    let texts: AgentApprovalTexts
    let onAllow: () -> Void
    let onShowPage: () -> Void
    /// The height that shows everything without scrolling.
    let onHeightChange: (CGFloat) -> Void
    let onEndInSight: (Bool) -> Void

    private static let margin: CGFloat = 20

    @State private var questionHeight: CGFloat = 0
    @State private var buttonsHeight: CGFloat = 0

    var body: some View {
      VStack(spacing: 0) {
        ScrollView {
          question
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Self.margin)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { questionHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: Bool.self) { scroll in
          // Below the last line is only the margin.
          scroll.contentSize.height > 0
            && scroll.visibleRect.maxY >= scroll.contentSize.height - Self.margin
        } action: { _, isInSight in
          onEndInSight(isInSight)
        }
        Divider()
        buttons
          .padding(.horizontal, 20)
          .padding(.vertical, 14)
          .fixedSize(horizontal: false, vertical: true)
          .onGeometryChange(for: CGFloat.self, of: \.size.height) { buttonsHeight = $0 }
      }
      .onChange(of: questionHeight + buttonsHeight) { _, height in onHeightChange(height + 1) }
      .frame(width: AgentApprovalWindowController.width)
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(\.locale, Locale(identifier: texts.language.localeIdentifier))
      .environment(\.layoutDirection, texts.language.isRightToLeft ? .rightToLeft : .leftToRight)
      // A sentence may begin with a foreign name, which would turn the whole line around.
      .writingDirection(strategy: .layoutBased)
    }

    @ViewBuilder private var question: some View {
      VStack(alignment: .leading, spacing: 14) {
        switch model.request {
        case .initial(let request):
          AgentInitialQuestion(
            request: request, texts: texts, level: $model.level, lifetime: $model.lifetime)
        case .action(let request):
          AgentActionQuestion(
            request: request, texts: texts, onShowPage: onShowPage, onTakeOver: model.takeOver)
        }
        if let denials = texts.earlierDenials(model.request.consecutiveDenials) {
          AgentNote(text: denials, symbol: "hand.raised.fill")
        }
      }
    }

    private var buttons: some View {
      HStack(spacing: 8) {
        hint
          .frame(maxWidth: .infinity, alignment: .leading)
          .opacity(model.isReady ? 0 : 1)
          .accessibilityHidden(model.isReady)
        Button(texts.dontAllow, role: .cancel, action: model.deny)
          .keyboardShortcut(.cancelAction)
        // Never the default button: Return must not say yes.
        if model.canBeAllowed {
          Button(texts.allow(model.request), action: onAllow)
            .disabled(!model.isReady)
        }
      }
      .controlSize(.large)
    }

    private var hint: some View {
      VStack(alignment: .leading, spacing: 4) {
        Text(texts.hint(model.obstacle))
          .font(.caption)
          .foregroundStyle(.secondary)
        if case .covered(.app(let name?)) = model.obstacle {
          AgentForeignLines(lines: [name], texts: texts).font(.caption)
        }
      }
    }
  }

  // MARK: - May it control Shaar?

  private struct AgentInitialQuestion: View {
    let request: AgentInitialApprovalRequest
    let texts: AgentApprovalTexts
    @Binding var level: AgentPermissionLevel
    @Binding var lifetime: AgentApprovalLifetime

    private var client: AgentClientIdentity { request.client }

    var body: some View {
      AgentQuestionTitle(text: texts.title(request), symbol: symbol, color: color)
      VStack(alignment: .leading, spacing: 4) {
        Text(texts.proof(client))
        texts.unknownLauncher(client).map { Text($0) }
      }
      .fixedSize(horizontal: false, vertical: true)
      AgentForeignList(names: texts.names(client), texts: texts)
      AgentCard {
        AgentProfileLine(profile: request.profile, texts: texts)
        Text(texts.profileReach)
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let extensions = texts.globalExtensions(request.globalExtensions) {
        AgentNote(text: extensions.caption, symbol: "puzzlepiece.extension.fill") {
          AgentForeignLines(lines: extensions.lines, texts: texts)
        }
      }
      levels
      lifetimes
      DisclosureGroup(texts.details) { details }
        .font(.callout)
    }

    /// Only our own tool gets the seal.
    private var symbol: String {
      if client.isOurTool { return "checkmark.seal.fill" }
      return client.isSignedApp ? "signature" : "exclamationmark.triangle.fill"
    }

    private var color: Color {
      if client.isOurTool { return .green }
      return client.isSignedApp ? .secondary : .orange
    }

    private var levels: some View {
      AgentSection(title: texts.levels) {
        Picker(texts.levels, selection: $level) {
          ForEach(AgentPermissionLevel.allCases, id: \.self) { level in
            VStack(alignment: .leading, spacing: 1) {
              Text(texts.title(level))
              Text(texts.explanation(level)).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.bottom, 4)
          }
        }
        .pickerStyle(.radioGroup)
        .labelsHidden()
      }
    }

    private var lifetimes: some View {
      AgentSection(title: texts.lifetimes) {
        if request.lifetimes.count > 1 {
          Picker(texts.lifetimes, selection: $lifetime) {
            ForEach(request.lifetimes, id: \.self) { Text(texts.title($0)) }
          }
          .pickerStyle(.radioGroup)
          .labelsHidden()
        } else {
          Text(texts.title(lifetime))
        }
        if let sharing = texts.sharing(client, lifetime) {
          Text(sharing)
            .font(.caption)
            .foregroundStyle(lifetime == .always ? .orange : .secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }

    private var details: some View {
      AgentForeignList(names: texts.details(client), texts: texts)
        .font(.caption)
        .padding(.top, 4)
    }
  }

  // MARK: - May it do this?

  private struct AgentActionQuestion: View {
    let request: AgentSensitiveActionRequest
    let texts: AgentApprovalTexts
    let onShowPage: () -> Void
    let onTakeOver: () -> Void

    var body: some View {
      AgentQuestionTitle(text: texts.title(request), symbol: symbol, color: .orange)
      VStack(alignment: .leading, spacing: 8) {
        Text(texts.caller(request.client))
          .fixedSize(horizontal: false, vertical: true)
        AgentForeignList(names: texts.names(request.client), texts: texts)
        AgentProfileLine(profile: request.profile, texts: texts)
      }
      AgentCard { place }
      if hasContent { AgentCard { content } }
      if let address = request.leadsTo { leads(to: address) }
      ForEach(texts.warnings(request), id: \.self) {
        AgentNote(text: $0, symbol: "exclamationmark.triangle.fill")
      }
      Text(texts.scope(request))
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var symbol: String {
      switch request.category {
      case .send: "paperplane.fill"
      case .purchase: "creditcard.fill"
      case .delete: "trash.fill"
      case .credentialOrPayment: "key.fill"
      case .fileUpload: "square.and.arrow.up.fill"
      case .openListItem: "list.bullet"
      case .pageShortcut: "keyboard"
      case .crossOriginNav: "arrow.up.forward.square"
      case .privilegedSideEffect: "exclamationmark.triangle.fill"
      case .unlabeledControl, .unrecognizedControl: "cursorarrow.click"
      }
    }

    @ViewBuilder private var place: some View {
      AgentAddressText(address: request.address)
      if let title = request.tabTitle {
        AgentForeignList(names: [texts.tab(title)], texts: texts)
      }
      if request.needsPage || request.allowsTakeOver {
        HStack(spacing: 8) {
          if request.needsPage { Button(texts.showPage, action: onShowPage) }
          if request.allowsTakeOver { Button(texts.takeOver, action: onTakeOver) }
        }
      }
    }

    @ViewBuilder private func leads(to address: AgentShownAddress) -> some View {
      if request.leadsToAnotherSite {
        AgentNote(text: texts.leadsTo(request), symbol: "arrow.up.forward.square") {
          AgentAddressText(address: address)
        }
      } else {
        AgentCard {
          Text(texts.leadsTo(request)).font(.callout)
          AgentAddressText(address: address)
        }
      }
    }

    private var hasContent: Bool {
      !request.target.isEmpty || request.hasNamelessTarget || !request.files.isEmpty
        || request.savePath != nil || request.hidesText
    }

    @ViewBuilder private var content: some View {
      if request.hasNamelessTarget {
        Text(texts.nameless(request.target)).fontWeight(.semibold)
        Text(texts.lookFirst).font(.callout).foregroundStyle(.secondary)
      }
      AgentForeignList(names: texts.content(request), texts: texts)
      ForEach(texts.remarks(request), id: \.self) {
        Text($0).font(.callout).fixedSize(horizontal: false, vertical: true)
      }
      if !request.files.isEmpty {
        Text(texts.files(request.files.count)).fontWeight(.semibold)
        AgentForeignList(names: request.files.map(texts.file), texts: texts)
      }
    }
  }

  // MARK: - Pieces

  private struct AgentQuestionTitle: View {
    let text: String
    let symbol: String
    let color: Color

    var body: some View {
      Label {
        Text(text).fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
      }
      .font(.title3.weight(.semibold))
      .accessibilityAddTraits(.isHeader)
    }
  }

  private struct AgentProfileLine: View {
    let profile: AgentApprovalProfileSummary
    let texts: AgentApprovalTexts

    var body: some View {
      HStack(spacing: 8) {
        ProfileBadge(color: profile.color, symbol: profile.symbol, size: 20)
          .accessibilityHidden(true)
        Text(texts.profile(profile))
      }
    }
  }

  private struct AgentSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
        content
      }
    }
  }

  private struct AgentCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
      VStack(alignment: .leading, spacing: 6) { content }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
  }

  private struct AgentNote<Content: View>: View {
    let text: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
      Label {
        VStack(alignment: .leading, spacing: 6) {
          Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
          content
        }
      } icon: {
        Image(systemName: symbol).foregroundStyle(.orange).accessibilityHidden(true)
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
  }

  extension AgentNote where Content == EmptyView {
    init(text: String, symbol: String) {
      self.init(text: text, symbol: symbol) { EmptyView() }
    }
  }

  /// The site, and below it the rest. It reads from left to right in every language.
  private struct AgentAddressText: View {
    let address: AgentShownAddress

    var body: some View {
      Group {
        address.site.map { Text($0).font(.headline) }
        address.rest.map {
          Text($0).font(.callout.monospaced()).foregroundStyle(.secondary)
        }
      }
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .environment(\.layoutDirection, .leftToRight)
    }
  }

  private struct AgentForeignList: View {
    let names: [AgentForeignText]
    let texts: AgentApprovalTexts

    var body: some View {
      ForEach(Array(names.enumerated()), id: \.offset) { _, name in
        VStack(alignment: .leading, spacing: 2) {
          Text(name.caption).font(.caption).foregroundStyle(.secondary)
          AgentForeignLines(lines: name.lines, texts: texts)
        }
      }
    }
  }

  /// What Shaar did not write, in a frame that no text can leave.
  private struct AgentForeignLines: View {
    let lines: [String]
    let texts: AgentApprovalTexts

    /// Marks below a letter would reach the next line without this room, first on a display that is
    /// not a Retina display. `AgentEnteredText` limits how far they may reach.
    private static let room: CGFloat = 6

    var body: some View {
      VStack(alignment: .leading, spacing: Self.room) {
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
          Text(line).accessibilityLabel(texts.readOut(line))
        }
      }
      .lineSpacing(Self.room)
      .fixedSize(horizontal: false, vertical: true)
      .writingDirection(strategy: .contentBased)
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(nsColor: .textBackgroundColor))
      .clipShape(RoundedRectangle(cornerRadius: 5))
      .overlay(
        RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: .separatorColor))
      )
    }
  }
#endif
