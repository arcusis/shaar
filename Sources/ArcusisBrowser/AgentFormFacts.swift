// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// What sending the form around an element would do.
  extension AgentPage {
    func addForm(of node: Node, name: String, to facts: inout AgentElementDescriptor) {
      let form = forms.form(of: node.index).map { tree.nodes[$0] }
      let controls = form.map { controls(of: $0) } ?? [node]
      let button = node.isSubmitButton ? node : controls.first(where: \.isSubmitButton)
      let isSearch = isForSearching(node, form)

      facts.owningFormVerified =
        form.map { tree.isComplete && $0.place == .page && forms.isCertain($0.index) } ?? false
      facts.formRole = form?.role ?? (isSearch ? "search" : nil)
      facts.formMethod = form.map { method(of: $0, button) }
      facts.formAction = action(of: form, button)
      facts.hasFileInputInForm = controls.contains { $0.inputType == "file" }
      facts.hasCredentialFieldInForm = controls.contains { isSecret[$0.index] }
      facts.hasMultilineComposer = controls.contains {
        $0.tag == "textarea" || $0.isEditable || $0.says("true", in: "aria-multiline")
      }
      facts.hasHiddenInputsInForm = controls.contains { $0.inputType == "hidden" }
      facts.hasAnyControlFormActionOrMethodOverride = controls.contains {
        $0.attributes["formaction"] != nil || $0.attributes["formmethod"] != nil
      }
      facts.formTextFieldCount = controls.count(where: \.takesText)
      facts.hasNonSearchInputsInForm = form != nil && hasOtherFields(controls, isSearch: isSearch)
      facts.isSameOriginSearchForm =
        sendsOnlyOneText(facts) && !node.hasAddress
        && (isSearch || saysSearch(name) || controls.contains(where: saysSearch(field:)))
    }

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

    private func controls(of form: Node) -> [Node] {
      (forms.controls[form.index] ?? []).map { tree.nodes[$0] }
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

    /// Everything one can fill in besides the one field for the search.
    private func hasOtherFields(_ controls: [Node], isSearch: Bool) -> Bool {
      let fields = controls.filter {
        $0.isField || ["checkbox", "color", "file", "radio", "range"].contains($0.inputType)
      }
      return fields.count > 1
        || fields.contains { !($0.inputType == "text" && isSearch || saysSearch(field: $0)) }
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
