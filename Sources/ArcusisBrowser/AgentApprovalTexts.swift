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

  /// What a page or a program wrote, below a few words of Shaar that say what it is. It never stands
  /// in a sentence of Shaar: it has a place and a look of its own, and is read out on its own.
  struct AgentForeignText: Equatable, Sendable {
    let caption: String
    let lines: [String]

    init(_ caption: String, _ lines: String...) {
      self.caption = caption
      self.lines = lines
    }

    init(_ caption: String, lines: [String]) {
      self.caption = caption
      self.lines = lines
    }
  }

  /// Every sentence of the approval window. A name that nobody proved is never part of one.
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
      if client.isSignedApp {
        return ShellL10n.string("Allow an app to control Shaar?", language: language)
      }
      return ShellL10n.string(
        "Allow an unverified program to control Shaar?", language: language)
    }

    /// What Shaar knows about the program.
    func proof(_ client: AgentClientIdentity) -> String {
      if client.isOurTool {
        return ShellL10n.string("Shaar checked that this is its own tool.", language: language)
      }
      if client.isSignedApp {
        return ShellL10n.string(
          "Signed by a developer known to Apple. This is not Shaar's own tool.",
          language: language)
      }
      return client.name == nil
        ? ShellL10n.string(
          "Shaar can't check who made this program, and it has no name.", language: language)
        : ShellL10n.string("Shaar can't check who made this program.", language: language)
    }

    /// Only our tool is started by others. `nil` if it has a starter with a name.
    func unknownLauncher(_ client: AgentClientIdentity) -> String? {
      guard client.isOurTool, client.launcherName == nil else { return nil }
      return ShellL10n.string("Shaar couldn't check what started it.", language: language)
    }

    /// The program in a few words, for the question about one action.
    func caller(_ client: AgentClientIdentity) -> String {
      if client.isOurTool {
        return ShellL10n.string("Shaar's command line tool", language: language)
      }
      if client.isSignedApp {
        return ShellL10n.string("An app signed by a developer known to Apple", language: language)
      }
      return client.name == nil
        ? ShellL10n.string("An unverified program without a name", language: language)
        : ShellL10n.string("An unverified program", language: language)
    }

    /// What the program or its starter is called. Nobody checked these names.
    func names(_ client: AgentClientIdentity) -> [AgentForeignText] {
      if client.isOurTool {
        let caption = ShellL10n.string(
          "Started from (Shaar can't check this name)", language: language)
        return client.launcherName.map { [AgentForeignText(caption, $0)] } ?? []
      }
      guard let name = client.name else { return [] }
      guard client.isSignedApp, let team = client.teamID else {
        return [AgentForeignText(ShellL10n.string("It calls itself", language: language), name)]
      }
      return [
        AgentForeignText(ShellL10n.string("App", language: language), name),
        AgentForeignText(ShellL10n.string("Developer team", language: language), team),
      ]
    }

    func details(_ client: AgentClientIdentity) -> [AgentForeignText] {
      let own = client.ownLabel.map {
        AgentForeignText(
          ShellL10n.string("The program says about itself", language: language), $0)
      }
      let identifier = client.signingID.map {
        AgentForeignText(ShellL10n.string("Identifier", language: language), $0)
      }
      let file = client.programPath.map {
        AgentForeignText(ShellL10n.string("Program file", language: language), $0)
      }
      return [own, identifier, file].compactMap(\.self)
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

    func globalExtensions(_ names: [String?]) -> AgentForeignText? {
      guard !names.isEmpty else { return nil }
      let unnamed = ShellL10n.string("An extension without a name", language: language)
      return AgentForeignText(
        ShellL10n.string(
          "These extensions work in all profiles, so data of your other profiles can reach it too:",
          language: language),
        lines: names.map { $0 ?? unnamed })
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
      let key = titleNamesTheReason(request) ? titleKey(request) : nil
      return ShellL10n.format(key ?? titleKey(for: request.method), site, language: language)
    }

    private func titleNamesTheReason(_ request: AgentSensitiveActionRequest) -> Bool {
      request.method != .closeTab && titleKey(request) != nil
    }

    /// `nil` if the kind of action says less than the method.
    private func titleKey(_ request: AgentSensitiveActionRequest) -> String? {
      switch request.category {
      case .send: "Send something on %@?"
      case .purchase: "Buy or pay for something on %@?"
      case .delete: "Delete something on %@?"
      case .credentialOrPayment: "Use a password or payment field on %@?"
      case .fileUpload: "Upload files to %@?"
      case .openListItem: titleKey(forItemsOf: request.list)
      case .crossOriginNav, .privilegedSideEffect, .unlabeledControl, .unrecognizedControl,
        .pageShortcut:
        nil
      }
    }

    private func titleKey(forItemsOf list: AgentListItems?) -> String {
      switch list?.kind {
      case nil: "Use an item of a list on %@?"
      case .row: "Open items in the list on %@?"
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
      case .closeTab: "Close a tab on %@?"
      default: "Do something on %@?"
      }
    }

    /// Every reason that the title does not say.
    func warnings(_ request: AgentSensitiveActionRequest) -> [String] {
      let reasons =
        titleNamesTheReason(request) ? request.categories.dropFirst() : request.categories[...]
      return reasons.compactMap(warningKey).map { ShellL10n.string($0, language: language) }
    }

    private func warningKey(_ reason: SensitiveActionCategory) -> String? {
      switch reason {
      case .send: "This can send something."
      case .purchase: "This can buy or pay for something."
      case .delete: "This can delete something."
      case .credentialOrPayment: "This is about a password or a payment."
      case .fileUpload: "This can upload files."
      // Reading one site and then writing to another is how something private gets out.
      case .crossOriginNav: "This can carry something the program read on another site."
      case .privilegedSideEffect: "This can change settings or give others access."
      case .unlabeledControl, .unrecognizedControl, .openListItem, .pageShortcut: nil
      }
    }

    func tab(_ title: String) -> AgentForeignText {
      AgentForeignText(ShellL10n.string("Tab", language: language), title)
    }

    /// Everything a yes covers, as the page or the program wrote it.
    func content(_ request: AgentSensitiveActionRequest) -> [AgentForeignText] {
      let target = request.target
      let texts: [(caption: String, text: String?)] = [
        (elementKey(target.role), target.label),
        (
          target.surroundings?.kind == .dialog ? "In the dialog" : "In the row",
          target.surroundings?.text
        ),
        ("Name of the list", request.listName),
        ("Key to press", target.key),
        ("Text to enter", target.text),
        ("Save as", request.savePath),
      ]
      return texts.compactMap { caption, text in
        text.map { AgentForeignText(ShellL10n.string(caption, language: language), $0) }
      }
    }

    private func elementKey(_ role: String?) -> String {
      switch role {
      case "button": "Button"
      case "link": "Link"
      case "textbox", "searchbox", "combobox": "Field"
      default: "On the page"
      }
    }

    /// What Shaar has to say about the texts above.
    func remarks(_ request: AgentSensitiveActionRequest) -> [String] {
      [
        longerText(request), untitledText(request), missingText(request), unseenText(request),
      ].compactMap(\.self)
    }

    /// Why there is no text to see although one would be entered.
    func missingText(_ request: AgentSensitiveActionRequest) -> String? {
      if request.hidesText {
        return ShellL10n.string(
          "The text is not shown, because this field is for a password or a payment.",
          language: language)
      }
      guard request.target.hasBlankText else { return nil }
      return ShellL10n.string(
        "The text is empty, or nothing of it can be seen.", language: language)
    }

    func longerText(_ request: AgentSensitiveActionRequest) -> String? {
      guard let surroundings = request.target.surroundings, surroundings.isLonger else {
        return nil
      }
      return surroundings.kind == .row
        ? ShellL10n.string("This row is longer than what is shown here.", language: language)
        : ShellL10n.string("This dialog is longer than what is shown here.", language: language)
    }

    func untitledText(_ request: AgentSensitiveActionRequest) -> String? {
      guard request.target.surroundings?.isInUntitledArticle == true else { return nil }
      return ShellL10n.string(
        "The entry around it has no title. Look at the page to see which one it is.",
        language: language)
    }

    /// What is typed although nobody sees it in the text above.
    func unseenText(_ request: AgentSensitiveActionRequest) -> String? {
      guard let count = request.target.entered?.unseen, count > 0 else { return nil }
      return ShellL10n.plural(
        "%d characters in this text can't be seen.", count: count, language: language)
    }

    func leadsTo(_ request: AgentSensitiveActionRequest) -> String {
      request.leadsToAnotherSite
        ? ShellL10n.string("This leads to another site:", language: language)
        : ShellL10n.string("This leads to:", language: language)
    }

    func nameless(_ target: AgentActionTarget) -> String {
      target.role == "button"
        ? ShellL10n.string("A button without a name", language: language)
        : ShellL10n.string("Something without a name", language: language)
    }

    var lookFirst: String {
      ShellL10n.string("Look at the page before you allow it.", language: language)
    }

    func files(_ count: Int) -> String {
      ShellL10n.plural("%d files from your Mac", count: count, language: language)
    }

    func file(_ file: AgentApprovalFileItem) -> AgentForeignText {
      AgentForeignText(
        ShellL10n.format("File, %@", size(file), language: language), file.name, file.folder)
    }

    func scope(_ request: AgentSensitiveActionRequest) -> String {
      guard let list = request.list else {
        return ShellL10n.string("Applies once, and only to this.", language: language)
      }
      return ShellL10n.format(
        "Applies to every list with this name on %@ until Shaar quits. Numbers in the name do not count. Anything else still asks.",
        AgentShownAddress(URL(string: list.site), isComplete: false).site ?? list.site,
        language: language)
    }

    /// Read out before a foreign text. Nobody hears where a box begins.
    func readOut(_ foreign: String) -> String {
      ShellL10n.format("Not from Shaar: %@", foreign, language: language)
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

    func size(_ file: AgentApprovalFileItem) -> String {
      PanelsL10n.byteCount(file.byteSize, language: language)
    }

    /// Why "Allow" is not ready.
    func hint(_ obstacle: AgentApprovalModel.Obstacle?) -> String {
      switch obstacle {
      case .notInFullView, .covered(.elsewhere):
        ShellL10n.string("Move this window so that you can see all of it.", language: language)
      case .covered(.app):
        ShellL10n.string(
          "Another app covers this question. Move this window or the other one:",
          language: language)
      case .covered(.shaar):
        ShellL10n.string(
          "Another window of Shaar covers this question. Move this window or the other one.",
          language: language)
      case .covered(.unknown):
        ShellL10n.string(
          "Shaar can't check whether something covers this question, so you can only say no.",
          language: language)
      case .tooLong(let missing):
        ShellL10n.plural(
          "%d more characters can't be shown here, so you can only say no.", count: missing,
          language: language)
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
