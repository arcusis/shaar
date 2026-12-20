// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import CryptoKit
  import Foundation
  import ShaarAgentProtocol

  /// Interaction types verified against a live element probe before dispatch.
  enum AgentInteractionKind: String, Codable, Sendable {
    case click
    case fill
    case press
    case scroll
    case upload

    var requiresUnoccludedHitTest: Bool {
      switch self {
      case .click, .fill, .upload: true
      case .press, .scroll: false
      }
    }

    var refusesSensitiveTarget: Bool {
      switch self {
      case .click, .fill, .press: true
      case .scroll, .upload: false
      }
    }
  }

  /// Viewport-relative geometry of a snapshotted or probed DOM element.
  struct AgentElementRect: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var centerX: Double { x + (width / 2) }
    var centerY: Double { y + (height / 2) }

    var isNonEmpty: Bool {
      x.isFinite && y.isFinite && width.isFinite && height.isFinite && width > 1 && height > 1
    }

    /// Verifies that a live element has not drifted significantly from its snapshotted geometry.
    func isWithinBounds(
      of original: AgentElementRect, maxCenterDrift: Double = 24, maxSizeRatioDelta: Double = 0.5
    ) -> Bool {
      guard isNonEmpty, original.isNonEmpty else { return false }
      let dx = abs(centerX - original.centerX)
      let dy = abs(centerY - original.centerY)
      if dx > maxCenterDrift || dy > maxCenterDrift { return false }
      let widthRatio = abs(width - original.width) / max(original.width, 1)
      let heightRatio = abs(height - original.height) / max(original.height, 1)
      return widthRatio <= maxSizeRatioDelta && heightRatio <= maxSizeRatioDelta
    }
  }

  /// Immutable fingerprint recorded for each `@eN` reference in a page snapshot.
  struct AgentElementFingerprint: Codable, Equatable, Sendable {
    let role: String
    let tag: String
    let name: String
    let inputType: String?
    let autocomplete: String?
    let href: String?
    let formAction: String?
    let formMethod: String?
    let formRole: String?
    let buttonType: String?
    let hasFileInputInForm: Bool
    let hasCredentialFieldInForm: Bool
    let hasMultilineComposer: Bool
    let isInAlertDialog: Bool
    let isDestructiveStyled: Bool
    let hasNonSearchInputsInForm: Bool
    let isSameOriginSearchForm: Bool
    let isSensitive: Bool
    let origin: String
    let frameOrigin: String
    let rect: AgentElementRect
    let siblingIndex: Int
    let domPath: String
    let semanticHash: String

    init(
      role: String, tag: String, name: String, inputType: String? = nil,
      autocomplete: String? = nil, href: String? = nil, formAction: String? = nil,
      formMethod: String? = nil, formRole: String? = nil, buttonType: String? = nil,
      hasFileInputInForm: Bool = false, hasCredentialFieldInForm: Bool = false,
      hasMultilineComposer: Bool = false, isInAlertDialog: Bool = false,
      isDestructiveStyled: Bool = false, hasNonSearchInputsInForm: Bool = false,
      isSameOriginSearchForm: Bool = false, isSensitive: Bool = false,
      origin: String, frameOrigin: String? = nil, rect: AgentElementRect, siblingIndex: Int = 0,
      domPath: String = "", semanticHash: String? = nil
    ) {
      let cleanRole = role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let cleanTag = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let cleanName = AgentSnapshotScript.sanitizeAccessibleLabel(name)
      let cleanInputType = Self.normalizeOptional(inputType, lowercase: true)
      let cleanAutocomplete = Self.normalizeOptional(autocomplete, lowercase: true)
      let cleanHref = Self.normalizeOptional(href, lowercase: false)
      let cleanFormAction = Self.normalizeOptional(formAction, lowercase: false)
      let cleanFormMethod = Self.normalizeOptional(formMethod, lowercase: true)
      let cleanFormRole = Self.normalizeOptional(formRole, lowercase: true)
      let cleanButtonType = Self.normalizeOptional(buttonType, lowercase: true)
      let resolvedFrameOrigin = frameOrigin ?? origin
      self.role = cleanRole
      self.tag = cleanTag
      self.name = cleanName
      self.inputType = cleanInputType
      self.autocomplete = cleanAutocomplete
      self.href = cleanHref
      self.formAction = cleanFormAction
      self.formMethod = cleanFormMethod
      self.formRole = cleanFormRole
      self.buttonType = cleanButtonType
      self.hasFileInputInForm = hasFileInputInForm
      self.hasCredentialFieldInForm = hasCredentialFieldInForm
      self.hasMultilineComposer = hasMultilineComposer
      self.isInAlertDialog = isInAlertDialog
      self.isDestructiveStyled = isDestructiveStyled
      self.hasNonSearchInputsInForm = hasNonSearchInputsInForm
      self.isSameOriginSearchForm = isSameOriginSearchForm
      self.isSensitive = isSensitive
      self.origin = origin
      self.frameOrigin = resolvedFrameOrigin
      self.rect = rect
      self.siblingIndex = siblingIndex
      self.domPath = domPath
      self.semanticHash =
        semanticHash
        ?? AgentSnapshotScript.computeSemanticHash(
          role: cleanRole, tag: cleanTag, name: cleanName, inputType: cleanInputType,
          href: cleanHref, formAction: cleanFormAction, buttonType: cleanButtonType,
          origin: origin, frameOrigin: resolvedFrameOrigin, isSensitive: isSensitive)
    }

    /// Converts this snapshot fingerprint into an `AgentElementDescriptor` for policy classification
    /// (including `AgentSensitiveActionClassifier.isStrictBenignSearchContext`).
    func makeElementDescriptor() -> AgentElementDescriptor {
      AgentElementDescriptor(
        tagName: tag,
        role: role.isEmpty ? nil : role,
        inputType: inputType,
        autocomplete: autocomplete,
        hasBeenPasswordField: isSensitive && inputType == "password",
        accessibleName: name.isEmpty ? nil : name,
        href: href,
        formAction: formAction,
        formMethod: formMethod,
        formRole: formRole,
        hasFileInputInForm: hasFileInputInForm,
        hasCredentialFieldInForm: hasCredentialFieldInForm,
        hasMultilineComposer: hasMultilineComposer,
        isInAlertDialog: isInAlertDialog,
        isDestructiveStyled: isDestructiveStyled,
        isCrossOriginSensitiveFrame: frameOrigin != origin,
        isSameOriginSearchForm: isSameOriginSearchForm,
        hasNonSearchInputsInForm: hasNonSearchInputsInForm
      )
    }

    private static func normalizeOptional(_ value: String?, lowercase: Bool) -> String? {
      guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
        !trimmed.isEmpty
      else { return nil }
      return lowercase ? trimmed.lowercased() : trimmed
    }
  }

  /// A snapshot-scoped element handle bound to monotonic `(documentSequence, snapshotGeneration)`.
  struct AgentSnapshotRef: Codable, Equatable, Sendable {
    let ref: String
    let tabID: UUID
    let documentSequence: UInt64
    let snapshotGeneration: UInt64
    let fingerprint: AgentElementFingerprint
  }

  /// Live DOM verification payload captured right before executing any ref-targeted action.
  struct AgentRefLiveProbe: Codable, Equatable, Sendable {
    let connected: Bool
    let origin: String
    let frameOrigin: String
    let role: String
    let tag: String
    let name: String
    let inputType: String?
    let autocomplete: String?
    let href: String?
    let formAction: String?
    let formMethod: String?
    let formRole: String?
    let buttonType: String?
    let hasFileInputInForm: Bool
    let hasCredentialFieldInForm: Bool
    let hasMultilineComposer: Bool
    let isInAlertDialog: Bool
    let isDestructiveStyled: Bool
    let hasNonSearchInputsInForm: Bool
    let isSameOriginSearchForm: Bool
    let isSensitive: Bool
    let rect: AgentElementRect
    let siblingIndex: Int
    let domPath: String
    let occluded: Bool
    let occludingTag: String?

    init(
      connected: Bool, origin: String, frameOrigin: String? = nil, role: String, tag: String,
      name: String, inputType: String? = nil, autocomplete: String? = nil, href: String? = nil,
      formAction: String? = nil, formMethod: String? = nil, formRole: String? = nil,
      buttonType: String? = nil, hasFileInputInForm: Bool = false,
      hasCredentialFieldInForm: Bool = false, hasMultilineComposer: Bool = false,
      isInAlertDialog: Bool = false, isDestructiveStyled: Bool = false,
      hasNonSearchInputsInForm: Bool = false, isSameOriginSearchForm: Bool = false,
      isSensitive: Bool = false, rect: AgentElementRect, siblingIndex: Int = 0,
      domPath: String = "", occluded: Bool = false, occludingTag: String? = nil
    ) {
      self.connected = connected
      self.origin = origin
      self.frameOrigin = frameOrigin ?? origin
      self.role = role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      self.tag = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      self.name = AgentSnapshotScript.sanitizeAccessibleLabel(name)
      self.inputType = Self.normalizeOptional(inputType, lowercase: true)
      self.autocomplete = Self.normalizeOptional(autocomplete, lowercase: true)
      self.href = Self.normalizeOptional(href, lowercase: false)
      self.formAction = Self.normalizeOptional(formAction, lowercase: false)
      self.formMethod = Self.normalizeOptional(formMethod, lowercase: true)
      self.formRole = Self.normalizeOptional(formRole, lowercase: true)
      self.buttonType = Self.normalizeOptional(buttonType, lowercase: true)
      self.hasFileInputInForm = hasFileInputInForm
      self.hasCredentialFieldInForm = hasCredentialFieldInForm
      self.hasMultilineComposer = hasMultilineComposer
      self.isInAlertDialog = isInAlertDialog
      self.isDestructiveStyled = isDestructiveStyled
      self.hasNonSearchInputsInForm = hasNonSearchInputsInForm
      self.isSameOriginSearchForm = isSameOriginSearchForm
      self.isSensitive = isSensitive
      self.rect = rect
      self.siblingIndex = siblingIndex
      self.domPath = domPath
      self.occluded = occluded
      self.occludingTag = occludingTag
    }

    var semanticHash: String {
      AgentSnapshotScript.computeSemanticHash(
        role: role, tag: tag, name: name, inputType: inputType, href: href,
        formAction: formAction, buttonType: buttonType, origin: origin,
        frameOrigin: frameOrigin, isSensitive: isSensitive)
    }

    private static func normalizeOptional(_ value: String?, lowercase: Bool) -> String? {
      guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
        !trimmed.isEmpty
      else { return nil }
      return lowercase ? trimmed.lowercased() : trimmed
    }
  }

  /// Tracks monotonic `(documentSequence, snapshotGeneration)` and validates `@eN` refs
  /// against stale generations, cross-navigation reuse, semantic/action mutations, geometry drift,
  /// list shifts, sensitive-field targeting, and pointer occlusion.
  struct AgentRefRegistry: Sendable {
    private struct TabState: Sendable {
      var documentSequence: UInt64 = 1
      var snapshotGeneration: UInt64 = 0
      var refs: [String: AgentSnapshotRef] = [:]
    }

    private var tabs: [UUID: TabState] = [:]

    func documentSequence(for tabID: UUID) -> UInt64 {
      tabs[tabID]?.documentSequence ?? 1
    }

    func snapshotGeneration(for tabID: UUID) -> UInt64 {
      tabs[tabID]?.snapshotGeneration ?? 0
    }

    /// Invalidates every active ref for `tabID` on document navigation or reload.
    @discardableResult
    mutating func recordNavigation(tabID: UUID) -> UInt64 {
      var state = tabs[tabID] ?? TabState()
      state.documentSequence &+= 1
      state.refs.removeAll(keepingCapacity: false)
      tabs[tabID] = state
      return state.documentSequence
    }

    /// Removes all tracked ref state for a closed tab.
    mutating func removeTab(_ tabID: UUID) {
      tabs.removeValue(forKey: tabID)
    }

    /// Allocates the next monotonic `(documentSequence, snapshotGeneration)` for `tabID`.
    mutating func nextSnapshotIdentifiers(for tabID: UUID)
      -> (documentSequence: UInt64, snapshotGeneration: UInt64)
    {
      var state = tabs[tabID] ?? TabState()
      state.snapshotGeneration &+= 1
      tabs[tabID] = state
      return (state.documentSequence, state.snapshotGeneration)
    }

    /// Stores a new snapshot generation for `tabID`, invalidating all previous `@eN` refs.
    /// Rejects stale snapshots whose `expectedSeq` or `expectedGen` lags behind the tab's current
    /// monotonic sequence/generation instead of stamping stale DOM elements with newer IDs.
    mutating func recordSnapshot(
      tabID: UUID, items: [AgentElementFingerprint],
      documentSequence expectedSeq: UInt64? = nil,
      snapshotGeneration expectedGen: UInt64? = nil
    ) throws -> (documentSequence: UInt64, snapshotGeneration: UInt64, refs: [AgentSnapshotRef]) {
      var state = tabs[tabID] ?? TabState()
      if let expectedSeq, expectedSeq < state.documentSequence {
        throw AgentControlError.staleRef(
          "Refusing to record stale snapshot from document \(expectedSeq); current document is \(state.documentSequence)."
        )
      }
      if let expectedGen, expectedGen < state.snapshotGeneration {
        throw AgentControlError.staleRef(
          "Refusing to record stale snapshot generation \(expectedGen); current generation is \(state.snapshotGeneration)."
        )
      }
      if let expectedSeq, expectedSeq > state.documentSequence {
        state.documentSequence = expectedSeq
      }
      if let expectedGen {
        state.snapshotGeneration = expectedGen
      } else {
        state.snapshotGeneration &+= 1
      }
      let docSeq = state.documentSequence
      let snapGen = state.snapshotGeneration
      var nextRefs: [String: AgentSnapshotRef] = [:]
      var ordered: [AgentSnapshotRef] = []
      ordered.reserveCapacity(items.count)
      for (index, fingerprint) in items.enumerated() {
        let refName = "@e\(index + 1)"
        let entry = AgentSnapshotRef(
          ref: refName, tabID: tabID, documentSequence: docSeq, snapshotGeneration: snapGen,
          fingerprint: fingerprint)
        nextRefs[refName] = entry
        ordered.append(entry)
      }
      state.refs = nextRefs
      tabs[tabID] = state
      return (docSeq, snapGen, ordered)
    }

    /// Resolves a ref strictly within the current `(documentSequence, snapshotGeneration)` of `tabID`.
    func resolve(
      ref: String, tabID: UUID, expectedDocumentSequence: UInt64? = nil,
      expectedSnapshotGeneration: UInt64? = nil
    ) throws -> AgentSnapshotRef {
      guard let state = tabs[tabID], let entry = state.refs[ref] else {
        throw AgentControlError.staleRef(
          "Reference '\(ref)' is missing or invalidated. Take a fresh snapshot.")
      }
      if let expectedDocumentSequence, entry.documentSequence != expectedDocumentSequence {
        throw AgentControlError.staleRef(
          "Reference '\(ref)' belongs to document \(expectedDocumentSequence), but current document is \(entry.documentSequence)."
        )
      }
      if let expectedSnapshotGeneration, entry.snapshotGeneration != expectedSnapshotGeneration {
        throw AgentControlError.staleRef(
          "Reference '\(ref)' belongs to snapshot \(expectedSnapshotGeneration), but current snapshot is \(entry.snapshotGeneration)."
        )
      }
      guard entry.documentSequence == state.documentSequence,
        entry.snapshotGeneration == state.snapshotGeneration
      else {
        throw AgentControlError.staleRef(
          "Reference '\(ref)' is stale after a newer snapshot or navigation.")
      }
      return entry
    }

    /// Verifies that a previously snapshotted element is still live, same-origin, semantically
    /// and structurally unchanged, within bounded geometry tolerance, non-sensitive (for click,
    /// fill, and press), and unoccluded before dispatching input.
    func validateBeforeAction(
      ref: AgentSnapshotRef, live: AgentRefLiveProbe, action: AgentInteractionKind
    ) throws {
      let current = try resolve(
        ref: ref.ref, tabID: ref.tabID, expectedDocumentSequence: ref.documentSequence,
        expectedSnapshotGeneration: ref.snapshotGeneration)
      guard current == ref else {
        throw AgentControlError.staleRef(
          "Reference '\(ref.ref)' no longer matches the current snapshot.")
      }
      guard live.connected else {
        throw AgentControlError.staleRef(
          "Reference '\(ref.ref)' is no longer connected to the DOM.")
      }
      if action.refusesSensitiveTarget, ref.fingerprint.isSensitive || live.isSensitive {
        throw AgentControlError.sensitiveFieldRefused(
          "Refusing \(action.rawValue) on sensitive field '\(ref.ref)'.")
      }
      if live.isSensitive != ref.fingerprint.isSensitive {
        throw AgentControlError.elementMutated(
          "Reference '\(ref.ref)' changed sensitivity state since the snapshot.")
      }
      guard live.origin == ref.fingerprint.origin,
        live.frameOrigin == ref.fingerprint.frameOrigin
      else {
        throw AgentControlError.elementMutated(
          "Reference '\(ref.ref)' origin changed from '\(ref.fingerprint.origin)' to '\(live.origin)'."
        )
      }
      guard live.semanticHash == ref.fingerprint.semanticHash,
        live.role == ref.fingerprint.role,
        live.tag == ref.fingerprint.tag,
        live.name == ref.fingerprint.name,
        live.inputType == ref.fingerprint.inputType,
        live.href == ref.fingerprint.href,
        live.formAction == ref.fingerprint.formAction,
        live.buttonType == ref.fingerprint.buttonType
      else {
        throw AgentControlError.elementMutated(
          "Reference '\(ref.ref)' changed label, role, link target, form action, or element identity since the snapshot."
        )
      }
      guard live.autocomplete == ref.fingerprint.autocomplete,
        live.formMethod == ref.fingerprint.formMethod,
        live.formRole == ref.fingerprint.formRole,
        live.isSameOriginSearchForm == ref.fingerprint.isSameOriginSearchForm,
        live.hasNonSearchInputsInForm == ref.fingerprint.hasNonSearchInputsInForm,
        live.hasFileInputInForm == ref.fingerprint.hasFileInputInForm,
        live.hasCredentialFieldInForm == ref.fingerprint.hasCredentialFieldInForm,
        live.hasMultilineComposer == ref.fingerprint.hasMultilineComposer,
        live.isInAlertDialog == ref.fingerprint.isInAlertDialog,
        live.isDestructiveStyled == ref.fingerprint.isDestructiveStyled
      else {
        throw AgentControlError.staleRef(
          "Reference '\(ref.ref)' form or dialog context mutated since the snapshot. Take a fresh snapshot."
        )
      }
      guard live.siblingIndex == ref.fingerprint.siblingIndex,
        live.domPath == ref.fingerprint.domPath
      else {
        throw AgentControlError.elementMutated(
          "Reference '\(ref.ref)' shifted position in its DOM list since the snapshot.")
      }
      if action.requiresUnoccludedHitTest {
        guard live.rect.isNonEmpty else {
          throw AgentControlError.elementOccluded(
            "Reference '\(ref.ref)' no longer has a visible bounding box.")
        }
        guard live.rect.isWithinBounds(of: ref.fingerprint.rect) else {
          throw AgentControlError.elementMutated(
            "Reference '\(ref.ref)' moved or resized beyond tolerance since the snapshot.")
        }
        guard !live.occluded else {
          let blocker = Self.sanitizedOccludingTag(live.occludingTag).map { " by <\($0)>" } ?? ""
          throw AgentControlError.elementOccluded(
            "Reference '\(ref.ref)' is occluded\(blocker) at its hit-test region.")
        }
      }
    }

    private static let allowedOccludingTagNames: Set<String> = [
      "a", "aside", "button", "canvas", "dialog", "div", "footer", "form", "header",
      "iframe", "img", "input", "label", "li", "main", "nav", "ol", "p", "section",
      "span", "svg", "table", "ul", "viewport",
    ]

    private static func sanitizedOccludingTag(_ rawTag: String?) -> String? {
      guard let rawTag else { return nil }
      let normalized = rawTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      return allowedOccludingTagNames.contains(normalized) ? normalized : nil
    }
  }
#endif
