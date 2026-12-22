// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol

  extension ShellL10n {
    fileprivate static func string(_ key: String, language: BrowserLanguage) -> String {
      BrowserLocalization.string(key, table: "Shell", language: language)
    }

    fileprivate static func format(
      _ key: String, _ value: String, language: BrowserLanguage
    ) -> String {
      BrowserLocalization.format(
        key, table: "Shell", language: language, arguments: [.string(value)])
    }

    fileprivate static func plural(
      _ key: String, count: Int, language: BrowserLanguage
    ) -> String {
      BrowserLocalization.plural(key, count: count, table: "Shell", language: language)
    }
  }

  /// Every sentence of the approval window. A name that nobody proved is always between quotation
  /// marks and never the subject of a sentence that speaks for Shaar.
  struct AgentApprovalTexts {
    var language = BrowserLanguage.currentLaunchLanguage

    func windowTitle(_ request: AgentApprovalRequest) -> String {
      switch request {
      case .initial(let request): title(request)
      case .action(let request): title(request)
      }
    }

    // MARK: - Who asks

    /// The question whether a program may control Shaar.
    func title(_ request: AgentInitialApprovalRequest) -> String {
      let client = request.client
      if client.isOurTool {
        return ShellL10n.string(
          "Allow Shaar's command line tool to control Shaar?", language: language)
      }
      if client.isSignedApp, let name = client.name {
        return ShellL10n.format(
          "Allow the app “%@” to control Shaar?", name, language: language)
      }
      return ShellL10n.string(
        "Allow an unverified program to control Shaar?", language: language)
    }

    /// What Shaar knows about the program.
    func proof(_ client: AgentClientIdentity) -> String {
      if client.isOurTool {
        return ShellL10n.string("Shaar checked that this is its own tool.", language: language)
      }
      if client.isSignedApp, client.name != nil, let team = client.teamID {
        return ShellL10n.format(
          "Signed by the developer team “%@”. This is not Shaar's own tool.", team,
          language: language)
      }
      guard let name = client.name else {
        return ShellL10n.string(
          "Shaar can't check who made this program, and it has no name.", language: language)
      }
      return ShellL10n.format(
        "Shaar can't check who made this program. It calls itself “%@”.", name,
        language: language)
    }

    /// Only our tool is started by others. `nil` for any other program.
    func launcher(_ client: AgentClientIdentity) -> String? {
      guard client.isOurTool else { return nil }
      guard let name = client.launcherName else {
        return ShellL10n.string("Shaar couldn't check what started it.", language: language)
      }
      return ShellL10n.format(
        "Started from “%@”. Shaar can't check this name.", name, language: language)
    }

    /// The program in a few words, for the question about one action.
    func caller(_ client: AgentClientIdentity) -> String {
      if client.isOurTool { return toolAsCaller(client) }
      guard let name = client.name else {
        return ShellL10n.string("An unverified program without a name", language: language)
      }
      if client.isSignedApp {
        return ShellL10n.format("The app “%@”", name, language: language)
      }
      return ShellL10n.format(
        "An unverified program that calls itself “%@”", name, language: language)
    }

    private func toolAsCaller(_ client: AgentClientIdentity) -> String {
      guard let launcher = client.launcherName else {
        return ShellL10n.string("Shaar's command line tool", language: language)
      }
      return ShellL10n.format(
        "Shaar's command line tool, started from “%@”", launcher, language: language)
    }

    func ownLabel(_ label: String) -> String {
      ShellL10n.format("The program says about itself: “%@”", label, language: language)
    }

    // MARK: - What it would get

    func profile(_ profile: AgentApprovalProfileSummary) -> String {
      ShellL10n.format("Profile “%@”", profile.name, language: language)
    }

    var profileReach: String {
      ShellL10n.string(
        "It can use the pages of this profile and everything you are signed in to there.",
        language: language)
    }

    func globalExtensions(_ names: [String?]) -> String? {
      guard !names.isEmpty else { return nil }
      let unnamed = ShellL10n.string("An extension without a name", language: language)
      return ShellL10n.format(
        "These extensions work in all profiles, so data of your other profiles can reach it too: %@",
        names.map { $0 ?? unnamed }.joined(separator: ", "), language: language)
    }

    func earlierDenials(_ count: Int) -> String? {
      guard count > 0 else { return nil }
      return ShellL10n.plural(
        "You said no %d times in a row to questions like this.", count: count, language: language)
    }

    func title(_ level: AgentPermissionLevel) -> String {
      switch level {
      case .read: ShellL10n.string("Read only", language: language)
      case .ask: ShellL10n.string("Ask before sensitive actions", language: language)
      case .full: ShellL10n.string("Full control", language: language)
      }
    }

    func explanation(_ level: AgentPermissionLevel) -> String {
      switch level {
      case .read:
        ShellL10n.string("It can read pages, but not click or type.", language: language)
      case .ask:
        ShellL10n.string(
          "It can use pages, and asks before it sends, buys or deletes something.",
          language: language)
      case .full:
        ShellL10n.string("It can act in this profile without asking you.", language: language)
      }
    }

    func title(_ lifetime: AgentApprovalLifetime) -> String {
      switch lifetime {
      case .untilQuit: ShellL10n.string("Until Shaar quits", language: language)
      case .always: ShellL10n.string("Always", language: language)
      }
    }

    /// Our tool has one permission, whoever starts it. The user has to know that before the yes.
    func sharing(_ client: AgentClientIdentity, _ lifetime: AgentApprovalLifetime) -> String? {
      guard client.isOurTool else { return nil }
      switch lifetime {
      case .untilQuit:
        return ShellL10n.string(
          "Until Shaar quits, every program that uses this tool has the same permission.",
          language: language)
      case .always:
        return ShellL10n.string(
          "Every program that uses this tool has the same permission, also after a restart, until you take it back in Settings.",
          language: language)
      }
    }

    // MARK: - What it would do

    func title(_ request: AgentSensitiveActionRequest) -> String {
      let site =
        request.address.site
        ?? ShellL10n.string("an unknown site", language: language)
      return ShellL10n.format(
        titleKey(request) ?? titleKey(for: request.method), site, language: language)
    }

    /// `nil` if the kind of action says less than the method.
    private func titleKey(_ request: AgentSensitiveActionRequest) -> String? {
      if request.method == .closeTab { return "Close a tab on %@?" }
      switch request.category {
      case .send: return "Send something on %@?"
      case .purchase: return "Buy or pay for something on %@?"
      case .delete: return "Delete something on %@?"
      case .credentialOrPayment: return "Use a password or payment field on %@?"
      case .fileUpload: return "Upload files to %@?"
      case .openListItem: return titleKey(forItems: request.listItemKind)
      case .crossOriginNav, .privilegedSideEffect, .unlabeledControl, .unrecognizedControl,
        .pageShortcut:
        return nil
      }
    }

    private func titleKey(forItems kind: AgentListItems.Kind?) -> String {
      switch kind {
      case .row, nil: "Open items in the list on %@?"
      case .option: "Choose options in the list on %@?"
      case .link: "Open the links of the list on %@?"
      }
    }

    private func titleKey(for method: AgentMethod) -> String {
      switch method {
      case .click: "Click on a page of %@?"
      case .press: "Press a key on a page of %@?"
      case .fill: "Enter text on %@?"
      case .open, .windowsCreate: "Open an address on %@?"
      case .downloadGet, .downloadWait: "Save a download from %@?"
      default: "Do something on %@?"
      }
    }

    /// Reading one site and then writing to another is how something private gets out.
    func carriesAway(_ request: AgentSensitiveActionRequest) -> String? {
      guard request.category == .crossOriginNav else { return nil }
      return ShellL10n.string(
        "This can carry something the program read on another site.", language: language)
    }

    func tab(_ title: String) -> String {
      ShellL10n.format("Tab: “%@”", title, language: language)
    }

    /// `nil` if the element has no name.
    func element(_ target: AgentActionTarget) -> String? {
      guard let label = target.label else { return nil }
      return ShellL10n.format(elementKey(target.role), label, language: language)
    }

    private func elementKey(_ role: String?) -> String {
      switch role {
      case "button": "Button: “%@”"
      case "link": "Link: “%@”"
      case "textbox", "searchbox", "combobox": "Field: “%@”"
      default: "On the page: “%@”"
      }
    }

    func surroundings(_ surroundings: AgentTargetSurroundings) -> String {
      let key =
        switch surroundings.kind {
        case .row: "In the row: “%@”"
        case .dialog: "In the dialog: “%@”"
        }
      return ShellL10n.format(key, surroundings.text, language: language)
    }

    func nameless(_ target: AgentActionTarget) -> String {
      target.role == "button"
        ? ShellL10n.string("A button without a name", language: language)
        : ShellL10n.string("Something without a name", language: language)
    }

    var lookFirst: String {
      ShellL10n.string("Look at the page before you allow it.", language: language)
    }

    func key(_ key: String) -> String {
      ShellL10n.format("Key: “%@”", key, language: language)
    }

    func text(_ text: String) -> String {
      ShellL10n.format("Text: “%@”", text, language: language)
    }

    func files(_ count: Int) -> String {
      ShellL10n.plural("%d files from your Mac", count: count, language: language)
    }

    func savePath(_ path: String) -> String {
      ShellL10n.format("Save as: “%@”", path, language: language)
    }

    func scope(_ request: AgentSensitiveActionRequest) -> String {
      request.coversAList
        ? ShellL10n.string(
          "Applies to this list until Shaar quits. Other lists and anything else still ask.",
          language: language)
        : ShellL10n.string("Applies once, and only to this.", language: language)
    }

    // MARK: - Headings and buttons

    var levels: String { ShellL10n.string("What it may do", language: language) }
    var lifetimes: String { ShellL10n.string("For how long", language: language) }
    var details: String { ShellL10n.string("Details", language: language) }
    var showPage: String { ShellL10n.string("Show Page", language: language) }
    var takeOver: String { ShellL10n.string("Take Over", language: language) }
    var dontAllow: String { ShellL10n.string("Don't Allow", language: language) }

    func allow(_ request: AgentApprovalRequest) -> String {
      if case .action(let request) = request, !request.coversAList {
        return ShellL10n.string("Allow Once", language: language)
      }
      return ShellL10n.string("Allow", language: language)
    }

    /// Marked as one piece, or a Hebrew line shows "42 kB" as "kB 42".
    func size(_ file: AgentApprovalFileItem) -> String {
      "\u{2068}\(PanelsL10n.byteCount(file.byteSize, language: language))\u{2069}"
    }

    /// Why "Allow" is not ready.
    func hint(_ obstacle: AgentApprovalModel.Obstacle?) -> String {
      switch obstacle {
      case .notInFullView:
        ShellL10n.string("Move this window so that you can see all of it.", language: language)
      case .endNotSeen:
        ShellL10n.string("Scroll to the end before you allow this.", language: language)
      case .pageNotSeen:
        ShellL10n.string("Show the page before you allow this.", language: language)
      case .pageHidden:
        ShellL10n.string(
          "This question hides the page. Move it aside, make the window of the page smaller, or leave full screen.",
          language: language)
      case .notInFront, nil:
        ShellL10n.string("Read this before you allow it.", language: language)
      }
    }
  }
#endif
