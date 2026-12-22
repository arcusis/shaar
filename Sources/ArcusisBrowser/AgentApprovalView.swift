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

    @State private var questionHeight: CGFloat = 0
    @State private var buttonsHeight: CGFloat = 0

    var body: some View {
      VStack(spacing: 0) {
        ScrollView {
          question
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { questionHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: Bool.self) { scroll in
          scroll.contentSize.height > 0 && scroll.visibleRect.maxY >= scroll.contentSize.height - 1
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
        Text(texts.hint(model.obstacle))
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .opacity(model.isReady ? 0 : 1)
          .accessibilityHidden(model.isReady)
        Button(texts.dontAllow, role: .cancel, action: model.deny)
          .keyboardShortcut(.cancelAction)
        // Never the default button: Return must not say yes.
        Button(texts.allow(model.request), action: onAllow)
          .disabled(!model.isReady)
      }
      .controlSize(.large)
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
        texts.launcher(client).map { Text($0) }
      }
      .fixedSize(horizontal: false, vertical: true)
      AgentCard {
        AgentProfileLine(profile: request.profile, texts: texts)
        Text(texts.profileReach)
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let extensions = texts.globalExtensions(request.globalExtensions) {
        AgentNote(text: extensions, symbol: "puzzlepiece.extension.fill")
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
      VStack(alignment: .leading, spacing: 4) {
        client.ownLabel.map { Text(texts.ownLabel($0)) }
        ForEach([client.signingID, client.programPath].compactMap { $0 }, id: \.self) {
          AgentCodeText(text: $0)
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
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
      VStack(alignment: .leading, spacing: 6) {
        Text(texts.caller(request.client))
          .fixedSize(horizontal: false, vertical: true)
        AgentProfileLine(profile: request.profile, texts: texts)
      }
      AgentCard { place }
      if hasContent { AgentCard { content } }
      if let warning = texts.carriesAway(request) {
        AgentNote(text: warning, symbol: "arrow.up.forward.square")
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
      if let site = request.address.site {
        AgentCodeText(text: site).font(.headline)
      }
      if let rest = request.address.rest {
        AgentCodeText(text: rest).font(.callout.monospaced()).foregroundStyle(.secondary)
      }
      if let title = request.tabTitle {
        Text(texts.tab(title)).font(.callout).foregroundStyle(.secondary)
      }
      if request.needsPage || request.allowsTakeOver {
        HStack(spacing: 8) {
          if request.needsPage { Button(texts.showPage, action: onShowPage) }
          if request.allowsTakeOver { Button(texts.takeOver, action: onTakeOver) }
        }
      }
    }

    private var hasContent: Bool {
      !request.target.isEmpty || request.hasNamelessTarget || !request.files.isEmpty
        || request.savePath != nil
    }

    @ViewBuilder private var content: some View {
      if request.hasNamelessTarget {
        Text(texts.nameless(request.target)).fontWeight(.semibold)
        Text(texts.lookFirst).font(.callout).foregroundStyle(.secondary)
      }
      Group {
        texts.element(request.target).map { Text($0).fontWeight(.semibold) }
        request.target.surroundings.map { Text(texts.surroundings($0)) }
        request.target.key.map { Text(texts.key($0)) }
        request.target.text.map { Text(texts.text($0)) }
        request.savePath.map { Text(texts.savePath($0)) }
        if !request.files.isEmpty { files }
      }
      .fixedSize(horizontal: false, vertical: true)
    }

    private var files: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(texts.files(request.files.count)).fontWeight(.semibold)
        ForEach(Array(request.files.enumerated()), id: \.offset) { _, file in
          VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline) {
              AgentCodeText(text: file.name)
              Text(texts.size(file))
                .foregroundStyle(.secondary)
            }
            AgentCodeText(text: file.folder).font(.caption).foregroundStyle(.secondary)
          }
        }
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

  private struct AgentNote: View {
    let text: String
    let symbol: String

    var body: some View {
      Label {
        Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: symbol).foregroundStyle(.orange).accessibilityHidden(true)
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
  }

  /// A path, an address or an identifier. It reads from left to right in every language.
  private struct AgentCodeText: View {
    let text: String

    var body: some View {
      Text(text)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.layoutDirection, .leftToRight)
    }
  }
#endif
