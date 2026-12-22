// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol

  /// The program that asks, as a question may show it.
  ///
  /// It is made only from a checked caller. So a name can never be given out as the one of our own
  /// tool, and what a program says about itself stays apart from what the system says about it.
  struct AgentClientIdentity: Equatable, Sendable {
    let peer: VerifiedAgentPeer

    var isOurTool: Bool { peer.isEligibleForAlwaysApproval }
    var isSignedApp: Bool { !isOurTool && peer.trustTier == .verifiedTeamApp }

    /// `nil` if the system knows no name for it.
    var name: String? {
      guard peer.displayName != AgentPeerVerifier.fallbackDisplayName else { return nil }
      return AgentShownText.clean(peer.displayName)
    }

    /// The program that started our tool. Nobody proved this name.
    var launcherName: String? { AgentShownText.clean(peer.launcherDisplayName) }

    /// What the program calls itself.
    var ownLabel: String? { AgentShownText.clean(peer.reportedHint) }

    var teamID: String? { AgentShownText.clean(peer.teamID) }
    var signingID: String? { AgentShownText.clean(peer.signingID) }
    var programPath: String? { AgentShownText.clean(peer.executablePath, limit: 1_024) }
  }

  /// The profile a question is about.
  struct AgentApprovalProfileSummary: Equatable, Sendable {
    let name: String
    let symbol: String
    let color: SpaceRGBColor?

    init(_ profile: BrowserProfile) {
      name = AgentShownText.clean(profile.name) ?? "–"
      symbol = profile.displaySymbol
      color = profile.customRGB ?? profile.tint.map(SpaceTintRGB.color(for:))
    }
  }

  /// "May this program control Shaar?", asked once for each program and profile.
  struct AgentInitialApprovalRequest: Equatable, Sendable {
    let id: UUID
    let client: AgentClientIdentity
    let profile: AgentApprovalProfileSummary
    /// Extensions that work in all profiles, so that data can pass from one to another.
    let globalExtensions: [String?]
    let consecutiveDenials: Int
    /// The first one is selected, and that is never "always". Only our own tool can get "always",
    /// and only if Shaar is able to keep it.
    let lifetimes: [AgentApprovalLifetime]

    init(
      id: UUID,
      client: AgentClientIdentity,
      profile: AgentApprovalProfileSummary,
      globalExtensions: [String] = [],
      consecutiveDenials: Int = 0,
      canKeepPermissions: Bool
    ) {
      self.id = id
      self.client = client
      self.profile = profile
      self.globalExtensions = globalExtensions.map { AgentShownText.clean($0) }
      self.consecutiveDenials = consecutiveDenials
      lifetimes = client.isOurTool && canKeepPermissions ? [.untilQuit, .always] : [.untilQuit]
    }
  }

  /// One file that would be uploaded.
  struct AgentApprovalFileItem: Equatable, Sendable {
    let name: String
    let folder: String
    let byteSize: Int64

    init(path: String, byteSize: Int64) {
      let url = URL(fileURLWithPath: path)
      name = AgentShownText.clean(url.lastPathComponent, limit: 1_024) ?? "–"
      folder = AgentShownText.clean(url.deletingLastPathComponent().path, limit: 1_024) ?? "–"
      self.byteSize = max(0, byteSize)
    }
  }

  /// The row or the dialog an element belongs to. "Delete" says little without the mail beside it.
  struct AgentTargetSurroundings: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case row, dialog }

    let kind: Kind
    let text: String

    /// `nil` if there is no text to show.
    init?(_ kind: Kind, _ text: String?) {
      guard let text = AgentShownText.clean(text, limit: 160) else { return nil }
      self.kind = kind
      self.text = text
    }
  }

  /// What an action touches on a page, or what it carries.
  struct AgentActionTarget: Equatable, Sendable {
    let role: String?
    let label: String?
    /// `nil` also if it says no more than the label.
    let surroundings: AgentTargetSurroundings?
    /// The key that would be pressed, with its modifiers.
    let key: String?
    /// The text that would be entered.
    let text: String?

    init(
      role: String? = nil, label: String? = nil, in surroundings: AgentTargetSurroundings? = nil,
      key: String? = nil, text: String? = nil
    ) {
      self.role = role
      self.label = AgentShownText.clean(label, limit: 160)
      self.surroundings = surroundings?.text == self.label ? nil : surroundings
      self.key = AgentShownText.clean(key)
      self.text = AgentShownText.clean(text, limit: 2_000)
    }

    var isEmpty: Bool { self == AgentActionTarget() }
  }

  /// "May it do this?", asked for one action.
  struct AgentSensitiveActionRequest: Equatable, Sendable {
    let id: UUID
    let client: AgentClientIdentity
    let profile: AgentApprovalProfileSummary
    let method: AgentMethod
    let category: SensitiveActionCategory
    let address: AgentShownAddress
    /// What the page calls itself. Nobody proved it, unlike the site.
    let tabTitle: String?
    let target: AgentActionTarget
    /// What a yes covers if the question is about the items of a list.
    let listItemKind: AgentListItems.Kind?
    let files: [AgentApprovalFileItem]
    let savePath: String?
    let consecutiveDenials: Int

    init(
      id: UUID,
      client: AgentClientIdentity,
      profile: AgentApprovalProfileSummary,
      method: AgentMethod,
      category: SensitiveActionCategory,
      url: URL?,
      tabTitle: String? = nil,
      target: AgentActionTarget = AgentActionTarget(),
      listItemKind: AgentListItems.Kind? = nil,
      files: [AgentApprovalFileItem] = [],
      savePath: String? = nil,
      consecutiveDenials: Int = 0
    ) {
      self.id = id
      self.client = client
      self.profile = profile
      self.method = method
      self.category = category
      address = AgentShownAddress(url, isComplete: method.opensAnAddress)
      self.tabTitle = AgentShownText.clean(tabTitle, limit: 80)
      self.target = target
      self.listItemKind = listItemKind
      self.files = files
      self.savePath = AgentShownText.clean(savePath, limit: 1_024)
      self.consecutiveDenials = consecutiveDenials
    }

    /// Whoever types a password or a card number should be able to do it alone.
    var allowsTakeOver: Bool { category == .credentialOrPayment }
    var coversAList: Bool { category == .openListItem }

    /// Whether this is about something on a page that has no name.
    var hasNamelessTarget: Bool {
      guard [.click, .fill, .press, .upload].contains(method) else { return false }
      return target.label == nil && (target.key == nil || target.role != nil)
    }
  }

  extension AgentMethod {
    fileprivate var opensAnAddress: Bool { self == .open || self == .windowsCreate }
  }

  /// What the approval window asks.
  enum AgentApprovalRequest: Equatable, Sendable {
    case initial(AgentInitialApprovalRequest)
    case action(AgentSensitiveActionRequest)

    var id: UUID {
      switch self {
      case .initial(let request): request.id
      case .action(let request): request.id
      }
    }

    var consecutiveDenials: Int {
      switch self {
      case .initial(let request): request.consecutiveDenials
      case .action(let request): request.consecutiveDenials
      }
    }
  }

  /// How a question ended. Each one ends once.
  enum AgentApprovalDecision: Equatable, Sendable {
    case approvedInitial(level: AgentPermissionLevel, lifetime: AgentApprovalLifetime)
    case allowedOnce
    case takeOver
    /// The only end that counts as a no of the user.
    case denied
    case expired
    /// The page or the element is not the one the question was about any more.
    case pageChanged
    /// Shaar took the question back, for example because the program is gone.
    case withdrawn

    /// What the program hears. `nil` for a yes.
    var error: AgentControlError? {
      switch self {
      case .approvedInitial, .allowedOnce: nil
      case .takeOver: AgentControlError(.agentStoppedByUser, "The user took over.")
      case .denied: AgentControlError(.confirmationDenied, "The user said no.")
      case .expired: AgentControlError(.confirmationExpired, "The user did not answer.")
      case .pageChanged:
        AgentControlError(.targetMutated, "The page changed before the user answered.")
      case .withdrawn:
        AgentControlError(.confirmationExpired, "The question was withdrawn without an answer.")
      }
    }
  }
#endif
