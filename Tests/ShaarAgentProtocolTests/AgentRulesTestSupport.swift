// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

/// The three answers the rules can give about an action under "ask".
enum AgentRuleAnswer { case harmless, asks, refused }

/// Shortcuts to ask the rules about an element for which every fact was collected.
enum AgentRules {
  typealias Classifier = AgentSensitiveActionClassifier

  static let site = "https://site.example"

  static func answer(_ assessment: SensitiveActionAssessment) -> AgentRuleAnswer {
    if assessment.requiresHardRefusal { return .refused }
    return assessment.isSensitive ? .asks : .harmless
  }

  static func button(_ label: String) -> AgentElementDescriptor {
    AgentElementDescriptor(tagName: "button", inputType: "button", accessibleName: label)
      .withAllFacts
  }

  static func link(_ label: String, to href: String) -> AgentElementDescriptor {
    AgentElementDescriptor(tagName: "a", accessibleName: label, href: href).withAllFacts
  }

  static func textField(
    _ label: String, autocomplete: String? = nil
  ) -> AgentElementDescriptor {
    AgentElementDescriptor(
      tagName: "input", inputType: "text", autocomplete: autocomplete, accessibleName: label
    ).withAllFacts
  }

  /// The only text field of a form that sends a GET request to the same site.
  static func searchField(_ label: String) -> AgentElementDescriptor {
    AgentElementDescriptor(
      tagName: "input", inputType: "search", accessibleName: label, name: "search",
      formAction: "/w/index.php", formMethod: "get", isSameOriginSearchForm: true,
      hasHiddenInputsInForm: true, owningFormVerified: true, formTextFieldCount: 1
    ).withAllFacts
  }

  static func click(
    _ element: AgentElementDescriptor, on site: String = site,
    session: AgentSessionKnowledge = .nothingRead
  ) -> AgentRuleAnswer {
    answer(Classifier.assessClick(element, currentOrigin: site, session: session))
  }

  static func fill(
    _ element: AgentElementDescriptor, with value: String = "x",
    session: AgentSessionKnowledge = .nothingRead
  ) -> AgentRuleAnswer {
    answer(Classifier.assessFill(element, value: value, currentOrigin: site, session: session))
  }

  static func press(
    _ key: String, _ modifiers: Set<String> = [], on element: AgentElementDescriptor?,
    session: AgentSessionKnowledge = .nothingRead
  ) -> AgentRuleAnswer {
    answer(
      Classifier.assessPress(
        key: key, modifiers: modifiers, element: element, currentOrigin: "https://mail.google.com",
        session: session))
  }

  /// `afterReading` means that the agent has read `AgentRules.site`.
  static func open(
    _ address: String, from site: String? = nil, afterReading: Bool = false
  ) throws -> AgentRuleAnswer {
    let url = try #require(URL(string: address))
    let session = AgentSessionKnowledge(readSites: afterReading ? [self.site] : [])
    return answer(
      Classifier.assessNavigation(
        from: site, to: url, session: session, blockedLoopbackPorts: [9222]))
  }
}
extension AgentElementDescriptor {
  /// The same element after every fact about it was collected. A fact the test did not set gets
  /// its harmless value, so that a question can only come from what the test did set.
  var withAllFacts: AgentElementDescriptor {
    var element = self
    let yesNoFacts: [WritableKeyPath<AgentElementDescriptor, Bool?>] = [
      \.hasBeenPasswordField, \.hasFileInputInForm, \.hasCredentialFieldInForm,
      \.hasMultilineComposer, \.isInAlertDialog, \.isDestructiveStyled,
      \.isCrossOriginSensitiveFrame, \.isSameOriginSearchForm, \.hasNonSearchInputsInForm,
      \.hasHiddenInputsInForm, \.isContentEditable, \.owningFormVerified,
      \.hasAnyControlFormActionOrMethodOverride, \.containsOtherControl, \.isInDialog, \.isInList,
    ]
    for fact in yesNoFacts where element[keyPath: fact] == nil {
      element[keyPath: fact] = false
    }
    element.nameMatchesVisibleText = element.nameMatchesVisibleText ?? true
    element.adjacentSingleCharNumericCount = element.adjacentSingleCharNumericCount ?? 0
    return element
  }
}
