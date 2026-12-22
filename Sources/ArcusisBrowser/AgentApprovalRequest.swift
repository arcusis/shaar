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
    var isSignedApp: Bool {
      !isOurTool && peer.trustTier == .verifiedTeamApp && name != nil && teamID != nil
    }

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
    fileprivate let missing: Int

    init(path: String, byteSize: Int64) {
      let url = URL(fileURLWithPath: path)
      let name = AgentWholeText(url.lastPathComponent)
      let folder = AgentWholeText(url.deletingLastPathComponent().path)
      self.name = name?.text ?? "–"
      self.folder = folder?.text ?? "–"
      self.byteSize = max(0, byteSize)
      missing = (name?.missing ?? 0) + (folder?.missing ?? 0)
    }
  }

  /// The row or the dialog an element belongs to. "Delete" says little without the mail beside it.
  struct AgentTargetSurroundings: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case row, dialog }

    let kind: Kind
    /// `nil` if nothing of it can be seen.
    let text: String?
    /// Whether there is more of it than a question shows. It helps to know what a step is about,
    /// but is not what a yes covers.
    let isLonger: Bool
    /// Whether it lies in a long article, for example a mail, that has neither a heading nor a
    /// name. Then the text does not say which one it is.
    let isInUntitledArticle: Bool

    /// `nil` if there is nothing to say.
    init?(_ kind: Kind, _ text: String?, isInUntitledArticle: Bool = false) {
      let whole = AgentWholeText(text)
      guard whole != nil || isInUntitledArticle else { return nil }
      self.kind = kind
      self.text = whole?.text
      isLonger = (whole?.missing ?? 0) > 0
      self.isInUntitledArticle = isInUntitledArticle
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
    /// The text that would be entered, as a whole.
    fileprivate(set) var entered: AgentEnteredText?
    private let missingOfNames: Int

    init(
      role: String? = nil, label: String? = nil, in surroundings: AgentTargetSurroundings? = nil,
      key: String? = nil, text: String? = nil
    ) {
      self.role = role
      let label = AgentWholeText(label)
      self.label = label?.text
      let saysNoMore =
        surroundings?.text == label?.text && surroundings?.isInUntitledArticle != true
      self.surroundings = saysNoMore ? nil : surroundings
      self.key = AgentShownKey.name(key)
      entered = text.map(AgentEnteredText.init)
      missingOfNames = label?.missing ?? 0
    }

    var text: String? { entered?.text }
    /// Whether there is a text, but nothing of it can be seen.
    var hasBlankText: Bool { entered != nil && text == nil }
    var isEmpty: Bool { self == AgentActionTarget() }
    fileprivate var missing: Int { (entered?.missing ?? 0) + missingOfNames }

    /// A password belongs on no screen, not even in a question.
    fileprivate func withoutText() -> AgentActionTarget {
      var target = self
      target.entered = nil
      return target
    }
  }

  /// "May it do this?", asked for one action.
  struct AgentSensitiveActionRequest: Equatable, Sendable {
    let id: UUID
    let client: AgentClientIdentity
    let profile: AgentApprovalProfileSummary
    let method: AgentMethod
    /// Every reason of the rules, the most important one first.
    let categories: [SensitiveActionCategory]
    let address: AgentShownAddress
    /// What the page calls itself. Nobody proved it, unlike the site.
    let tabTitle: String?
    let target: AgentActionTarget
    /// Whether there is a text that is not shown, because it may be a password.
    let hidesText: Bool
    /// Where a click or a key leads, as a whole. Its words come from the page and may lie.
    let leadsTo: AgentShownAddress?
    /// What a yes covers and what is remembered. Without it, a yes counts once.
    let list: AgentListItems?
    /// The name of the list as the question shows it. The page chose it.
    let listName: String?
    let files: [AgentApprovalFileItem]
    let savePath: String?
    let consecutiveDenials: Int
    /// How much of what a yes would cover is not shown. Then only a no is possible.
    let missing: Int

    init(
      id: UUID,
      client: AgentClientIdentity,
      profile: AgentApprovalProfileSummary,
      method: AgentMethod,
      categories: [SensitiveActionCategory],
      url: URL?,
      tabTitle: String? = nil,
      target: AgentActionTarget = AgentActionTarget(),
      leadsTo: URL? = nil,
      list: AgentListItems? = nil,
      files: [AgentApprovalFileItem] = [],
      savePath: String? = nil,
      consecutiveDenials: Int = 0
    ) {
      self.id = id
      self.client = client
      self.profile = profile
      self.method = method
      self.categories = categories
      address = AgentShownAddress(url, isComplete: method.opensAnAddress)
      self.tabTitle = AgentShownText.clean(tabTitle, limit: 80)
      let isForAPassword = categories.contains(.credentialOrPayment)
      hidesText = isForAPassword && target.entered != nil
      self.target = isForAPassword ? target.withoutText() : target
      self.leadsTo = leadsTo.map { AgentShownAddress($0, isComplete: true) }
      self.list = categories.first == .openListItem ? list : nil
      let listName = AgentWholeText(self.list?.listName)
      self.listName = listName?.text
      self.files = files
      let savePath = AgentWholeText(savePath)
      self.savePath = savePath?.text
      self.consecutiveDenials = consecutiveDenials
      missing =
        self.target.missing + address.missing + (self.leadsTo?.missing ?? 0)
        + (listName?.missing ?? 0) + (savePath?.missing ?? 0)
        + files.map(\.missing).reduce(0, +)
    }

    var category: SensitiveActionCategory { categories.first ?? .unrecognizedControl }

    /// Whoever types a password or a card number should be able to do it alone.
    var allowsTakeOver: Bool { category == .credentialOrPayment }
    var coversAList: Bool { list != nil }
    var leadsToAnotherSite: Bool {
      leadsTo.map { $0.site != address.site || $0.site == nil } ?? false
    }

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

    /// How much of what a yes would cover is not shown.
    var missing: Int {
      guard case .action(let request) = self else { return 0 }
      return request.missing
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
