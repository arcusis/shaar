// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// What the rules need to know about all controls of a form together.
  struct AgentFormSummary: Sendable {
    fileprivate(set) var submitButton: Int?
    fileprivate(set) var hasFileInput = false
    fileprivate(set) var hasSecret = false
    fileprivate(set) var hasComposer = false
    fileprivate(set) var hasHiddenInput = false
    fileprivate(set) var hasOverride = false
    fileprivate(set) var textFields = 0
    /// Everything one can fill in.
    fileprivate(set) var fields = 0
    fileprivate(set) var hasFieldForSearch = false
    /// Whether one of the fields does not say that it is for a search.
    fileprivate(set) var hasFieldForOthers = false
    /// The same, and it is no plain text either.
    fileprivate(set) var hasOtherKindOfField = false
  }

  /// What sending the form around an element would do.
  extension AgentPage {
    func addForm(of node: Node, name: String, to facts: inout AgentElementDescriptor) {
      let form = forms.form(of: node.index).map { tree.nodes[$0] }
      let summary = form.flatMap { formSummaries[$0.index] } ?? summary(of: [node])
      let button = node.isSubmitButton ? node : summary.submitButton.map { tree.nodes[$0] }
      let isSearch = isForSearching(node, form)

      facts.owningFormVerified =
        form.map { tree.isComplete && $0.place == .page && forms.isCertain($0.index) } ?? false
      facts.formRole = form?.role ?? (isSearch ? "search" : nil)
      facts.formMethod = form.map { method(of: $0, button) }
      facts.formAction = action(of: form, button)
      facts.hasFileInputInForm = summary.hasFileInput
      facts.hasCredentialFieldInForm = summary.hasSecret
      facts.hasMultilineComposer = summary.hasComposer
      facts.hasHiddenInputsInForm = summary.hasHiddenInput
      facts.hasAnyControlFormActionOrMethodOverride = summary.hasOverride
      facts.formTextFieldCount = summary.textFields
      // Besides the one field for the search.
      facts.hasNonSearchInputsInForm =
        form != nil
        && (summary.fields > 1
          || (isSearch ? summary.hasOtherKindOfField : summary.hasFieldForOthers))
      facts.isSameOriginSearchForm =
        sendsOnlyOneText(facts) && !node.hasAddress
        && (isSearch || saysSearch(name) || summary.hasFieldForSearch)
    }

    /// Worked out once for each form. A page can put thousands of controls into one.
    func summary(of controls: [Node]) -> AgentFormSummary {
      var summary = AgentFormSummary()
      for control in controls {
        if control.isSubmitButton && summary.submitButton == nil {
          summary.submitButton = control.index
        }
        if control.inputType == "file" { summary.hasFileInput = true }
        if isSecret[control.index] { summary.hasSecret = true }
        if control.tag == "textarea" || control.isEditable
          || control.says("true", in: "aria-multiline")
        {
          summary.hasComposer = true
        }
        if control.inputType == "hidden" { summary.hasHiddenInput = true }
        if control.attributes["formaction"] != nil || control.attributes["formmethod"] != nil {
          summary.hasOverride = true
        }
        if control.takesText { summary.textFields += 1 }
        let isForSearch = saysSearch(field: control)
        if isForSearch { summary.hasFieldForSearch = true }
        guard control.isField || Self.typesToFillIn.contains(control.inputType ?? "") else {
          continue
        }
        summary.fields += 1
        if !isForSearch { summary.hasFieldForOthers = true }
        if !isForSearch && control.inputType != "text" { summary.hasOtherKindOfField = true }
      }
      return summary
    }

    private static let typesToFillIn: Set<String> = ["checkbox", "color", "file", "radio", "range"]

    /// Whether the form does nothing but ask the same site for one text.
    private func sendsOnlyOneText(_ facts: AgentElementDescriptor) -> Bool {
      guard facts.owningFormVerified == true, facts.formMethod == "get", let site = tree.origin,
        facts.formAction.flatMap(AgentPageOrigin.of) == site, facts.formTextFieldCount == 1
      else { return false }
      return [
        facts.hasAnyControlFormActionOrMethodOverride, facts.hasCredentialFieldInForm,
        facts.hasMultilineComposer, facts.hasNonSearchInputsInForm, facts.hasFileInputInForm,
        facts.isInAlertDialog, facts.isDestructiveStyled,
      ].allSatisfy { $0 == false }
    }

    /// `submit` for a button that says nothing, but only if a form is there or could be.
    func buttonType(of node: Node) -> String? {
      guard node.tag == "button" else { return nil }
      guard node.isSubmitButton else { return node.words(in: "type").first }
      let isAlone = forms.form(of: node.index) == nil && tree.isComplete
      return isAlone ? "button" : "submit"
    }

    /// The button can say something else than the form.
    private func method(of form: Node, _ button: Node?) -> String {
      let method = button?.words(in: "formmethod").first ?? form.words(in: "method").first
      return method.flatMap { ["dialog", "post"].contains($0) ? $0 : nil } ?? "get"
    }

    private func action(of form: Node?, _ button: Node?) -> String? {
      guard let owner = form ?? button else { return nil }
      let action = button?.attributes["formaction"] ?? form?.attributes["action"]
      if form == nil && action == nil { return nil }
      guard let action, !Self.clean(action).isEmpty else {
        return tree.documents[owner.documentIndex]?.address
      }
      return resolve(action, from: owner)
    }

    // MARK: - Searching

    private func isForSearching(_ node: Node, _ form: Node?) -> Bool {
      let around = [form].compactMap { $0 } + surroundings(of: node)
      return around.contains { $0.tag == "search" || $0.role == "search" }
    }

    private func saysSearch(field: Node) -> Bool {
      if field.inputType == "search" || field.role == "searchbox" { return true }
      let names = ["aria-label", "id", "name", "placeholder"].compactMap { field.attributes[$0] }
      return field.inputType == "text" && saysSearch(names.joined(separator: " "))
    }

    private func saysSearch(_ text: String) -> Bool {
      let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
      return words.contains { ["filter", "find", "lookup", "q", "query", "search"].contains($0) }
    }
  }
#endif
