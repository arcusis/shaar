// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import Foundation
  import ImageIO
  import Observation
  import SwiftUI
  import Synchronization
  import UniformTypeIdentifiers

  /// Locale-independent accessibility identifiers and view invariants for agent approval prompts.
  enum AgentApprovalAccessibility {
    static let window = "agent.approval.window"
    static let panel = "agent.approval.panel"
    static let client = "agent.approval.client"
    static let clientHint = "agent.approval.clientHint"
    static let profile = "agent.approval.profile"
    static let permissionLevel = "agent.approval.permissionLevel"
    static let duration = "agent.approval.duration"
    static let durationWarning = "agent.approval.durationWarning"
    static let approve = "agent.approval.approve"
    static let deny = "agent.approval.deny"
    static let takeOver = "agent.approval.takeOver"
    static let trustWarning = "agent.approval.trustWarning"
    static let denialNotice = "agent.approval.denialNotice"
    static let actionOrigin = "agent.approval.actionOrigin"
    static let actionTarget = "agent.approval.actionTarget"
    static let unlabeledWarning = "agent.approval.unlabeledWarning"
    static let actionFiles = "agent.approval.actionFiles"

    static let headingTraits: AccessibilityTraits = .isHeader
    /// Approve and Allow Once must never bind Return/Enter as a default action shortcut.
    static let approveHasDefaultActionShortcut = false

    static func permissionOption(_ level: AgentApprovalPermissionLevel) -> String {
      "\(permissionLevel).\(level.rawValue)"
    }

    static func durationOption(_ value: AgentApprovalDuration) -> String {
      "\(duration).\(value.rawValue)"
    }
  }

  /// Centralized localization lookup using direct string literals in the Shell table.
  enum AgentApprovalStrings {
    static let table = "Shell"

    static func allowAgentAccessTitle(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Allow agent access?", table: "Shell", language: language)
    }

    static func confirmSensitiveActionTitle(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Confirm sensitive action?", table: "Shell", language: language)
    }

    static func agentSection(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Agent", table: "Shell", language: language)
    }

    static func unknownLocalProcess(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Unknown local process", table: "Shell", language: language)
    }

    static func reportedLabelPrefix(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Reported label:", table: "Shell", language: language)
    }

    static func trustTierBadge(
      _ tier: AgentClientTrustTier,
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      switch tier {
      case .verifiedApp:
        BrowserLocalization.string("Verified app", table: "Shell", language: language)
      case .localCLITerminal:
        BrowserLocalization.string("Local CLI / Terminal", table: "Shell", language: language)
      case .unverifiedLocalTool:
        BrowserLocalization.string("Unverified local tool", table: "Shell", language: language)
      }
    }

    static func profileSection(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Profile", table: "Shell", language: language)
    }

    static func profileScopeNote(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string(
        "Applies to all tabs and spaces in this profile.", table: "Shell", language: language)
    }

    static func securityWarning(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Security warning", table: "Shell", language: language)
    }

    static func unverifiedTrustWarning(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string(
        "Unverified local tools and terminal sessions run under your macOS user account. Other processes under the same user account may be able to reuse this connection.",
        table: "Shell", language: language)
    }

    static func globalExtensionsWarning(
      extensionsList: String,
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.format(
        "Global extensions share browser storage across profiles. Allowing an agent in this profile may expose data shared by active global extensions: %@.",
        table: "Shell",
        language: language,
        arguments: [.string(extensionsList)])
    }

    static func unnamedExtension(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Unnamed extension", table: "Shell", language: language)
    }

    static func repeatedDenialsWarning(
      count: Int,
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.plural(
        "This agent was denied %d times in a row. Review the request carefully before approving.",
        count: count,
        table: "Shell",
        language: language)
    }

    static func permissionLevelSection(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Permission level", table: "Shell", language: language)
    }

    static func permissionTitle(
      _ level: AgentApprovalPermissionLevel,
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      switch level {
      case .readOnly:
        BrowserLocalization.string("Read only", table: "Shell", language: language)
      case .ask:
        BrowserLocalization.string(
          "Ask before sensitive actions", table: "Shell", language: language)
      case .fullControl:
        BrowserLocalization.string("Full control", table: "Shell", language: language)
      }
    }

    static func permissionDescription(
      _ level: AgentApprovalPermissionLevel,
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      switch level {
      case .readOnly:
        BrowserLocalization.string(
          "Inspect pages, tabs, and logs without clicking or typing.",
          table: "Shell", language: language)
      case .ask:
        BrowserLocalization.string(
          "Browse and interact, but ask before sensitive actions.",
          table: "Shell", language: language)
      case .fullControl:
        BrowserLocalization.string(
          "Act across this profile without per-action prompts.",
          table: "Shell", language: language)
      }
    }

    static func durationSection(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Approval duration", table: "Shell", language: language)
    }

    static func durationTitle(
      _ duration: AgentApprovalDuration,
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      switch duration {
      case .untilQuit:
        BrowserLocalization.string("Until Shaar quits", table: "Shell", language: language)
      case .always:
        BrowserLocalization.string("Always", table: "Shell", language: language)
      }
    }

    static func durationDescription(
      _ duration: AgentApprovalDuration,
      trustTier: AgentClientTrustTier,
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      switch duration {
      case .untilQuit:
        switch trustTier {
        case .verifiedApp:
          BrowserLocalization.string(
            "Ends automatically when Shaar quits.",
            table: "Shell", language: language)
        case .localCLITerminal:
          BrowserLocalization.string(
            "Ends when Shaar quits. Other local command line tools in this shared command line group share access until quit.",
            table: "Shell", language: language)
        case .unverifiedLocalTool:
          BrowserLocalization.string(
            "Ends automatically when Shaar quits. Unverified local tools cannot stay approved across launches.",
            table: "Shell", language: language)
        }
      case .always:
        if trustTier == .localCLITerminal {
          BrowserLocalization.string(
            "Persists across launches and covers other local command line tools in this shared command line group until you revoke access.",
            table: "Shell", language: language)
        } else {
          BrowserLocalization.string(
            "Persists across launches until you revoke access.",
            table: "Shell", language: language)
        }
      }
    }

    static func sharedCLIGroupAlwaysWarning(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string(
        "Choosing Always persists this approval across launches and allows other local command line tools in this shared command line group to reuse it until you revoke access.",
        table: "Shell", language: language)
    }

    static func actionCategoryTitle(
      _ category: AgentSensitiveActionCategory,
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      switch category {
      case .send:
        BrowserLocalization.string("Send", table: "Shell", language: language)
      case .purchase:
        BrowserLocalization.string("Purchase", table: "Shell", language: language)
      case .delete:
        BrowserLocalization.string("Delete", table: "Shell", language: language)
      case .credentialOrPayment:
        BrowserLocalization.string("Password / payment", table: "Shell", language: language)
      case .fileUpload:
        BrowserLocalization.string("File upload", table: "Shell", language: language)
      case .unlabeledControl:
        BrowserLocalization.string("Unlabeled control", table: "Shell", language: language)
      case .crossOriginAction:
        BrowserLocalization.string("Cross-origin action", table: "Shell", language: language)
      case .destructiveAction:
        BrowserLocalization.string("Destructive action", table: "Shell", language: language)
      }
    }

    static func locationSection(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Location", table: "Shell", language: language)
    }

    static func targetSection(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Target", table: "Shell", language: language)
    }

    static func roleLabel(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Role", table: "Shell", language: language)
    }

    static func elementLabel(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Label", table: "Shell", language: language)
    }

    static func unlabeledControlWarningTitle(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Unlabeled icon/control", table: "Shell", language: language)
    }

    static func unlabeledControlWarningBody(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string(
        "This control has no accessible label. Verify the preview and location before allowing.",
        table: "Shell", language: language)
    }

    static func previewSection(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Preview", table: "Shell", language: language)
    }

    static func filesToUploadSection(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Files to upload", table: "Shell", language: language)
    }

    static func allowOnceScopeNote(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string(
        "This action will run once on the page shown above.", table: "Shell", language: language)
    }

    static func armingDelayHint(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string(
        "Review details before approving.", table: "Shell", language: language)
    }

    static func denyButton(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Deny", table: "Shell", language: language)
    }

    static func approveButton(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Approve", table: "Shell", language: language)
    }

    static func allowOnceButton(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Allow Once", table: "Shell", language: language)
    }

    static func takeOverButton(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String {
      BrowserLocalization.string("Take Over", table: "Shell", language: language)
    }

    static let allKeys: [String] = [
      "Allow agent access?",
      "Confirm sensitive action?",
      "Agent",
      "Unknown local process",
      "Reported label:",
      "Verified app",
      "Local CLI / Terminal",
      "Unverified local tool",
      "Profile",
      "Applies to all tabs and spaces in this profile.",
      "Security warning",
      "Unverified local tools and terminal sessions run under your macOS user account. Other processes under the same user account may be able to reuse this connection.",
      "Global extensions share browser storage across profiles. Allowing an agent in this profile may expose data shared by active global extensions: %@.",
      "Unnamed extension",
      "This agent was denied %d times in a row. Review the request carefully before approving.",
      "Permission level",
      "Read only",
      "Inspect pages, tabs, and logs without clicking or typing.",
      "Ask before sensitive actions",
      "Browse and interact, but ask before sensitive actions.",
      "Full control",
      "Act across this profile without per-action prompts.",
      "Approval duration",
      "Until Shaar quits",
      "Always",
      "Ends automatically when Shaar quits.",
      "Ends when Shaar quits. Other local command line tools in this shared command line group share access until quit.",
      "Ends automatically when Shaar quits. Unverified local tools cannot stay approved across launches.",
      "Persists across launches until you revoke access.",
      "Persists across launches and covers other local command line tools in this shared command line group until you revoke access.",
      "Choosing Always persists this approval across launches and allows other local command line tools in this shared command line group to reuse it until you revoke access.",
      "Send",
      "Purchase",
      "Delete",
      "Password / payment",
      "File upload",
      "Unlabeled control",
      "Cross-origin action",
      "Destructive action",
      "Location",
      "Target",
      "Role",
      "Label",
      "Unlabeled icon/control",
      "This control has no accessible label. Verify the preview and location before allowing.",
      "Preview",
      "Files to upload",
      "This action will run once on the page shown above.",
      "Review details before approving.",
      "Deny",
      "Approve",
      "Allow Once",
      "Take Over",
    ]
  }

  /// Strips bidi overrides, default-ignorable / invisible fillers, excess combining marks, and newlines.
  enum AgentApprovalTextSanitizer {
    static let maxCombiningMarksPerBase = 2

    static func sanitize(_ raw: String, maxLength: Int = 120) -> String {
      guard maxLength > 0 else { return "" }
      let emittedBudget = maxLength * 4
      let maxRawScalars = max(emittedBudget, 65_536)
      var scalars = String.UnicodeScalarView()
      var emitted = 0
      var rawScanned = 0
      var previousWasSpace = false
      var hasBaseScalar = false
      var combiningMarksForBase = 0
      var hitOutputBudget = false

      for scalar in raw.unicodeScalars {
        if rawScanned >= maxRawScalars {
          hitOutputBudget = !scalars.isEmpty
          break
        }
        rawScanned += 1

        if isDisallowedScalar(scalar) {
          continue
        }
        if isWhitespaceScalar(scalar) {
          if !scalars.isEmpty && !previousWasSpace {
            if emitted >= emittedBudget {
              hitOutputBudget = true
              break
            }
            scalars.append(" ")
            emitted += 1
            previousWasSpace = true
          }
          hasBaseScalar = false
          combiningMarksForBase = 0
          continue
        }
        if isCombiningMark(scalar) {
          guard hasBaseScalar, combiningMarksForBase < maxCombiningMarksPerBase else {
            continue
          }
          if emitted >= emittedBudget {
            hitOutputBudget = true
            break
          }
          scalars.append(scalar)
          emitted += 1
          combiningMarksForBase += 1
          previousWasSpace = false
          continue
        }

        if emitted >= emittedBudget {
          hitOutputBudget = true
          break
        }
        scalars.append(scalar)
        emitted += 1
        previousWasSpace = false
        hasBaseScalar = true
        combiningMarksForBase = 0
      }

      let collapsed = String(scalars).trimmingCharacters(in: .whitespaces)
      guard !collapsed.isEmpty else { return "" }
      if collapsed.count > maxLength {
        guard maxLength > 1 else { return "…" }
        return String(collapsed.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
      }
      if hitOutputBudget {
        guard maxLength > 1 else { return "…" }
        let body =
          collapsed.count == maxLength
          ? String(collapsed.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces)
          : collapsed
        return body + "…"
      }
      return collapsed
    }

    static func sanitizeOptional(_ raw: String?, maxLength: Int = 120) -> String? {
      guard let raw else { return nil }
      let cleaned = sanitize(raw, maxLength: maxLength)
      return cleaned.isEmpty ? nil : cleaned
    }

    /// Strips disallowed/invisible scalars without truncating to display length so structural URL
    /// stripping (such as `userinfo@`) can run before final truncation.
    static func stripInvisibleScalars(
      _ raw: String,
      stripURLControlWhitespace: Bool = false,
      maxRawScalars: Int = 65_536
    ) -> (text: String, hitLimit: Bool) {
      var scalars = String.UnicodeScalarView()
      var rawScanned = 0
      var lastWasURLPunctuation = false
      for scalar in raw.unicodeScalars {
        if rawScanned >= maxRawScalars {
          return (String(scalars), true)
        }
        rawScanned += 1
        if isDisallowedScalar(scalar) {
          continue
        }
        if stripURLControlWhitespace {
          if scalar.properties.generalCategory == .control
            || (0x0000...0x001F).contains(scalar.value)
            || scalar.value == 0x007F
            || scalar.value == 0x0085
          {
            continue
          }
          if isCombiningMark(scalar), scalars.isEmpty || lastWasURLPunctuation {
            continue
          }
          lastWasURLPunctuation = isURLStructuralPunctuation(scalar)
        }
        scalars.append(scalar)
      }
      return (String(scalars), false)
    }

    private static func isURLStructuralPunctuation(_ scalar: Unicode.Scalar) -> Bool {
      switch scalar.value {
      case 0x0023, 0x002F, 0x003A, 0x003F, 0x0040, 0x005C:  // '#', '/', ':', '?', '@', '\\'
        return true
      default:
        return false
      }
    }

    private static func isDisallowedScalar(_ scalar: Unicode.Scalar) -> Bool {
      if isWhitespaceScalar(scalar) {
        return false
      }
      switch scalar.value {
      case 0x061C, 0x200B...0x200F, 0x202A...0x202E, 0x2066...0x2069, 0x2800, 0xFEFF, 0xFFFC:
        return true
      default:
        break
      }
      if scalar.properties.isDefaultIgnorableCodePoint {
        return true
      }
      switch scalar.properties.generalCategory {
      case .control, .format, .surrogate, .privateUse, .unassigned:
        return true
      default:
        return false
      }
    }

    static func isCombiningMark(_ scalar: Unicode.Scalar) -> Bool {
      switch scalar.properties.generalCategory {
      case .nonspacingMark, .spacingMark, .enclosingMark:
        return true
      default:
        return false
      }
    }

    static func isWhitespaceScalar(_ scalar: Unicode.Scalar) -> Bool {
      switch scalar.value {
      case 0x0009...0x000D, 0x0020, 0x0085, 0x00A0, 0x2028, 0x2029:
        return true
      default:
        return scalar.properties.isWhitespace
      }
    }
  }

  /// Validates PNG IHDR dimensions in pure Swift before ImageIO and decodes a bounded thumbnail.
  enum AgentApprovalPreviewImage {
    static let maxByteCount = 2_097_152
    static let maxPixelDimension = 2048
    static let maxPixelCount = 4_194_304
    static let maxThumbnailPixelDimension = 960
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let ihdrChunkType: [UInt8] = [0x49, 0x48, 0x44, 0x52]
    private static let ihdrChunkLength: UInt32 = 13

    static func parseIHDRDimensions(_ data: Data) -> (width: Int, height: Int)? {
      guard data.count >= 24, data.count <= maxByteCount else { return nil }
      let header = [UInt8](data.prefix(24))
      guard Array(header[0..<8]) == pngSignature else { return nil }
      guard bigEndianUInt32(header, offset: 8) == ihdrChunkLength else { return nil }
      guard Array(header[12..<16]) == ihdrChunkType else { return nil }

      let width = bigEndianUInt32(header, offset: 16)
      let height = bigEndianUInt32(header, offset: 20)
      guard width > 0, height > 0,
        width <= UInt32(maxPixelDimension), height <= UInt32(maxPixelDimension),
        UInt64(width) * UInt64(height) <= UInt64(maxPixelCount)
      else {
        return nil
      }
      return (Int(width), Int(height))
    }

    static func decode(_ data: Data?) -> NSImage? {
      guard let data, let ihdr = parseIHDRDimensions(data) else { return nil }

      let sourceOptions: [CFString: Any] = [
        kCGImageSourceShouldCache: false,
        kCGImageSourceShouldCacheImmediately: false,
      ]
      guard
        let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary),
        CGImageSourceGetType(source) as String? == UTType.png.identifier,
        CGImageSourceGetCount(source) == 1,
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
        let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
        pixelWidth > 0, pixelHeight > 0,
        pixelWidth <= maxPixelDimension, pixelHeight <= maxPixelDimension,
        UInt64(pixelWidth) * UInt64(pixelHeight) <= UInt64(maxPixelCount),
        pixelWidth == ihdr.width, pixelHeight == ihdr.height
      else {
        return nil
      }

      let thumbnailOptions: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxThumbnailPixelDimension,
        kCGImageSourceShouldCacheImmediately: true,
      ]
      guard
        let cgImage = CGImageSourceCreateThumbnailAtIndex(
          source, 0, thumbnailOptions as CFDictionary),
        cgImage.width > 0, cgImage.height > 0,
        cgImage.width <= maxThumbnailPixelDimension, cgImage.height <= maxThumbnailPixelDimension
      else {
        return nil
      }
      return NSImage(
        cgImage: cgImage,
        size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private static func bigEndianUInt32(_ bytes: [UInt8], offset: Int) -> UInt32 {
      (UInt32(bytes[offset]) << 24)
        | (UInt32(bytes[offset + 1]) << 16)
        | (UInt32(bytes[offset + 2]) << 8)
        | UInt32(bytes[offset + 3])
    }
  }

  /// Permission tier granted during initial agent approval.
  enum AgentApprovalPermissionLevel: String, CaseIterable, Codable, Equatable, Hashable,
    Identifiable, Sendable
  {
    case readOnly
    case ask
    case fullControl

    static let defaultSelection: Self = .ask

    var id: String { rawValue }
  }

  /// Persistence lifetime granted during initial agent approval.
  enum AgentApprovalDuration: String, CaseIterable, Codable, Equatable, Hashable,
    Identifiable, Sendable
  {
    case untilQuit
    case always

    var id: String { rawValue }
  }

  /// OS-derived verification tier of the local process requesting control.
  enum AgentClientTrustTier: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case verifiedApp
    case localCLITerminal
    case unverifiedLocalTool

    var requiresTrustWarning: Bool {
      self != .verifiedApp
    }

    var allowsAlwaysDuration: Bool {
      switch self {
      case .verifiedApp, .localCLITerminal: true
      case .unverifiedLocalTool: false
      }
    }

    var availableApprovalDurations: [AgentApprovalDuration] {
      allowsAlwaysDuration ? AgentApprovalDuration.allCases : [.untilQuit]
    }

    var defaultApprovalDuration: AgentApprovalDuration {
      switch self {
      case .verifiedApp: .always
      case .localCLITerminal, .unverifiedLocalTool: .untilQuit
      }
    }

    var badgeSymbol: String {
      switch self {
      case .verifiedApp: "checkmark.seal.fill"
      case .localCLITerminal: "terminal.fill"
      case .unverifiedLocalTool: "exclamationmark.triangle.fill"
      }
    }

    var badgeTint: Color {
      switch self {
      case .verifiedApp: .green
      case .localCLITerminal, .unverifiedLocalTool: .orange
      }
    }
  }

  /// Identity metadata for the connecting agent, keeping OS-derived identity separate from client hints.
  struct AgentClientIdentity: Equatable, Sendable {
    let primaryName: String
    let trustTier: AgentClientTrustTier
    let bundleIdentifier: String?
    let processPath: String?
    let clientHint: String?

    init(
      primaryName: String,
      trustTier: AgentClientTrustTier,
      bundleIdentifier: String? = nil,
      processPath: String? = nil,
      clientHint: String? = nil
    ) {
      self.primaryName = primaryName
      self.trustTier = trustTier
      self.bundleIdentifier = bundleIdentifier
      self.processPath = processPath
      self.clientHint = clientHint
    }

    var sanitizedPrimaryName: String? {
      AgentApprovalTextSanitizer.sanitizeOptional(primaryName, maxLength: 100)
    }

    var sanitizedBundleIdentifier: String? {
      AgentApprovalTextSanitizer.sanitizeOptional(bundleIdentifier, maxLength: 120)
    }

    var sanitizedProcessPath: String? {
      AgentApprovalTextSanitizer.sanitizeOptional(processPath, maxLength: 200)
    }

    var sanitizedClientHint: String? {
      AgentApprovalTextSanitizer.sanitizeOptional(clientHint, maxLength: 100)
    }

    func displayPrimaryName(language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage)
      -> String
    {
      sanitizedPrimaryName ?? AgentApprovalStrings.unknownLocalProcess(language: language)
    }
  }

  /// Profile metadata displayed in both approval modes so the user knows which browser data is exposed.
  struct AgentApprovalProfileSummary: Equatable, Sendable {
    let id: UUID
    let name: String
    let symbol: String
    let tint: SpaceTint?
    let customRGB: SpaceRGBColor?
    let connectedAccountEmail: String?

    init(
      id: UUID = UUID(),
      name: String,
      symbol: String = BrowserProfile.defaultSymbol,
      tint: SpaceTint? = nil,
      customRGB: SpaceRGBColor? = nil,
      connectedAccountEmail: String? = nil
    ) {
      self.id = id
      self.name = name
      self.symbol = symbol
      self.tint = tint
      self.customRGB = customRGB
      self.connectedAccountEmail = connectedAccountEmail
    }

    init(profile: BrowserProfile, connectedAccountEmail: String? = nil) {
      self.init(
        id: profile.id,
        name: profile.name,
        symbol: profile.displaySymbol,
        tint: profile.tint,
        customRGB: profile.customRGB,
        connectedAccountEmail: connectedAccountEmail)
    }

    var badgeColor: SpaceRGBColor? {
      customRGB ?? tint.map(SpaceTintRGB.color(for:))
    }

    var sanitizedName: String? {
      AgentApprovalTextSanitizer.sanitizeOptional(name, maxLength: 100)
    }

    func displayName(language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage) -> String {
      sanitizedName ?? AgentApprovalStrings.profileSection(language: language)
    }

    var sanitizedAccountEmail: String? {
      AgentApprovalTextSanitizer.sanitizeOptional(connectedAccountEmail, maxLength: 160)
    }
  }

  /// Risk classification for a single sensitive action confirmation prompt.
  enum AgentSensitiveActionCategory: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case send
    case purchase
    case delete
    case credentialOrPayment
    case fileUpload
    case unlabeledControl
    case crossOriginAction
    case destructiveAction

    var symbol: String {
      switch self {
      case .send: "paperplane.fill"
      case .purchase: "creditcard.fill"
      case .delete: "trash.fill"
      case .credentialOrPayment: "key.fill"
      case .fileUpload: "doc.badge.arrow.up.fill"
      case .unlabeledControl: "questionmark.square.dashed"
      case .crossOriginAction: "arrow.triangle.branch"
      case .destructiveAction: "exclamationmark.octagon.fill"
      }
    }

    var defaultAllowsTakeOver: Bool {
      self == .credentialOrPayment
    }
  }

  /// One file proposed for upload in a sensitive action confirmation prompt.
  struct AgentApprovalFileItem: Equatable, Identifiable, Sendable {
    let id: UUID
    let canonicalPath: String
    let byteSize: Int64
    let mimeType: String

    init(id: UUID = UUID(), canonicalPath: String, byteSize: Int64, mimeType: String) {
      self.id = id
      self.canonicalPath = canonicalPath
      self.byteSize = max(0, byteSize)
      self.mimeType = mimeType
    }

    var sanitizedPath: String {
      AgentApprovalTextSanitizer.sanitize(canonicalPath, maxLength: 260)
    }

    var sanitizedMIMEType: String {
      AgentApprovalTextSanitizer.sanitize(mimeType, maxLength: 120)
    }
  }

  /// Mode A: initial profile-scoped access request for a local agent.
  struct AgentInitialApprovalRequest: Equatable, Sendable {
    static let defaultTimeout: Duration = .seconds(120)
    static let maxTimeout: Duration = .seconds(3600)

    let id: UUID
    let client: AgentClientIdentity
    let profile: AgentApprovalProfileSummary
    let globalExtensionsActive: [String]
    let consecutiveDenials: Int
    let defaultDuration: AgentApprovalDuration
    let timeout: Duration

    init(
      id: UUID = UUID(),
      client: AgentClientIdentity,
      profile: AgentApprovalProfileSummary,
      globalExtensionsActive: [String] = [],
      consecutiveDenials: Int = 0,
      defaultDuration: AgentApprovalDuration? = nil,
      timeout: Duration = AgentInitialApprovalRequest.defaultTimeout
    ) {
      self.id = id
      self.client = client
      self.profile = profile
      self.globalExtensionsActive = globalExtensionsActive
      self.consecutiveDenials = max(0, consecutiveDenials)
      let requestedDefault = defaultDuration ?? client.trustTier.defaultApprovalDuration
      self.defaultDuration = client.trustTier.allowsAlwaysDuration ? requestedDefault : .untilQuit
      self.timeout = min(timeout, Self.maxTimeout)
    }

    var sanitizedGlobalExtensions: [String] {
      sanitizedGlobalExtensions()
    }

    func sanitizedGlobalExtensions(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> [String] {
      globalExtensionsActive.map {
        AgentApprovalTextSanitizer.sanitizeOptional($0, maxLength: 80)
          ?? AgentApprovalStrings.unnamedExtension(language: language)
      }
    }

    var showsSecurityWarning: Bool {
      client.trustTier.requiresTrustWarning || !globalExtensionsActive.isEmpty
    }
  }

  /// Mode B: per-action confirmation request for a sensitive page interaction.
  struct AgentSensitiveActionRequest: Equatable, Sendable {
    static let defaultTimeout: Duration = .seconds(120)
    static let maxTimeout: Duration = .seconds(3600)

    let id: UUID
    let client: AgentClientIdentity
    let profile: AgentApprovalProfileSummary
    let category: AgentSensitiveActionCategory
    let origin: String
    let path: String
    let targetRole: String?
    let targetLabel: String?
    let previewPNGData: Data?
    let files: [AgentApprovalFileItem]
    let allowsTakeOver: Bool
    let consecutiveDenials: Int
    let timeout: Duration

    init(
      id: UUID = UUID(),
      client: AgentClientIdentity,
      profile: AgentApprovalProfileSummary,
      category: AgentSensitiveActionCategory,
      origin: String,
      path: String,
      targetRole: String? = nil,
      targetLabel: String? = nil,
      previewPNGData: Data? = nil,
      files: [AgentApprovalFileItem] = [],
      allowsTakeOver: Bool? = nil,
      consecutiveDenials: Int = 0,
      timeout: Duration = AgentSensitiveActionRequest.defaultTimeout
    ) {
      self.id = id
      self.client = client
      self.profile = profile
      self.category = category
      self.origin = origin
      self.path = path
      self.targetRole = targetRole
      self.targetLabel = targetLabel
      self.previewPNGData = previewPNGData
      self.files = files
      self.allowsTakeOver = allowsTakeOver ?? category.defaultAllowsTakeOver
      self.consecutiveDenials = max(0, consecutiveDenials)
      self.timeout = min(timeout, Self.maxTimeout)
    }

    var sanitizedRole: String? {
      AgentApprovalTextSanitizer.sanitizeOptional(targetRole, maxLength: 80)
    }

    var sanitizedLabel: String? {
      AgentApprovalTextSanitizer.sanitizeOptional(targetLabel, maxLength: 140)
    }

    /// True whenever the control lacks an accessible label or is explicitly categorized as unlabeled.
    var hasUnlabeledTarget: Bool {
      sanitizedLabel == nil || category == .unlabeledControl
    }

    var formattedOriginAndPath: String {
      let cleanOrigin = Self.sanitizedOrigin(origin)
      let cleanPath = Self.sanitizedPath(path)
      guard !cleanPath.isEmpty else { return cleanOrigin }
      var base = cleanOrigin
      while base.hasSuffix("/") && !base.hasSuffix("://") {
        base.removeLast()
      }
      var relative = cleanPath
      while relative.hasPrefix("/") {
        relative.removeFirst()
      }
      guard !relative.isEmpty else { return base + "/" }
      return base + "/" + relative
    }

    private static let specialNetworkSchemes: Set<String> = [
      "http", "https", "ws", "wss", "ftp",
    ]

    private static func isSlashScalar(_ scalar: Unicode.Scalar) -> Bool {
      scalar == "/" || scalar == "\\"
    }

    private static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
      (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
    }

    private static func isSchemeBodyScalar(_ scalar: Unicode.Scalar) -> Bool {
      isASCIILetter(scalar)
        || (0x30...0x39).contains(scalar.value)
        || scalar == "+" || scalar == "-" || scalar == "."
    }

    private static func stripQueryAndFragment(_ raw: String) -> String {
      let scalars = raw.unicodeScalars
      if let cut = scalars.firstIndex(where: { $0 == "?" || $0 == "#" }) {
        return String(scalars[..<cut])
      }
      return raw
    }

    private static func schemeDelimiterRange(
      in scalars: Substring.UnicodeScalarView
    ) -> Range<String.UnicodeScalarView.Index>? {
      guard let first = scalars.first, isASCIILetter(first) else { return nil }
      var index = scalars.index(after: scalars.startIndex)
      while index < scalars.endIndex, isSchemeBodyScalar(scalars[index]) {
        index = scalars.index(after: index)
      }
      guard index < scalars.endIndex, scalars[index] == ":" else { return nil }
      let colon = index
      let scheme = String(scalars[..<colon]).lowercased()
      var slashEnd = scalars.index(after: colon)
      var slashCount = 0
      while slashEnd < scalars.endIndex, isSlashScalar(scalars[slashEnd]) {
        slashEnd = scalars.index(after: slashEnd)
        slashCount += 1
      }
      if specialNetworkSchemes.contains(scheme) {
        return colon..<slashEnd
      }
      guard slashCount >= 2 else { return nil }
      return colon..<slashEnd
    }

    private static func stripUserinfoFromOrigin(_ raw: String) -> String {
      let withoutQuery = stripQueryAndFragment(raw)
      var scalars = withoutQuery[...].unicodeScalars
      while let first = scalars.first, AgentApprovalTextSanitizer.isWhitespaceScalar(first) {
        scalars = scalars[scalars.index(after: scalars.startIndex)...]
      }
      while let last = scalars.last, AgentApprovalTextSanitizer.isWhitespaceScalar(last) {
        scalars = scalars[..<scalars.index(before: scalars.endIndex)]
      }

      let prefix: Substring.UnicodeScalarView
      let rest: Substring.UnicodeScalarView
      if let schemeRange = schemeDelimiterRange(in: scalars) {
        prefix = scalars[..<schemeRange.upperBound]
        rest = scalars[schemeRange.upperBound...]
      } else {
        var leadingSlashesEnd = scalars.startIndex
        var slashCount = 0
        while leadingSlashesEnd < scalars.endIndex, isSlashScalar(scalars[leadingSlashesEnd]) {
          leadingSlashesEnd = scalars.index(after: leadingSlashesEnd)
          slashCount += 1
        }
        if slashCount >= 2 {
          prefix = scalars[..<leadingSlashesEnd]
          rest = scalars[leadingSlashesEnd...]
        } else {
          prefix = scalars[..<scalars.startIndex]
          rest = scalars
        }
      }

      let authorityEnd = rest.firstIndex(where: isSlashScalar) ?? rest.endIndex
      let authority = rest[..<authorityEnd]
      let tail = rest[authorityEnd...]
      if let atIndex = authority.lastIndex(of: "@") {
        var hostStart = authority.index(after: atIndex)
        while hostStart < authority.endIndex,
          AgentApprovalTextSanitizer.isCombiningMark(authority[hostStart])
        {
          hostStart = authority.index(after: hostStart)
        }
        let hostPort = authority[hostStart...]
        return String(prefix) + String(hostPort) + String(tail)
      }
      return String(scalars)
    }

    private static func sanitizedOrigin(_ raw: String) -> String {
      let cleaned = AgentApprovalTextSanitizer.stripInvisibleScalars(
        raw, stripURLControlWhitespace: true)
      guard !cleaned.hitLimit else { return "" }
      let stripped = stripUserinfoFromOrigin(cleaned.text)
      let sanitized = AgentApprovalTextSanitizer.sanitize(stripped, maxLength: 160)
      return stripUserinfoFromOrigin(sanitized)
    }

    private static func sanitizedPath(_ raw: String) -> String {
      let cleaned = AgentApprovalTextSanitizer.stripInvisibleScalars(
        raw, stripURLControlWhitespace: true)
      let stripped = stripQueryAndFragment(cleaned.text)
      let sanitized = AgentApprovalTextSanitizer.sanitize(stripped, maxLength: 200)
      return stripQueryAndFragment(sanitized)
    }
  }

  /// Unified approval request presented in the standalone agent approval window.
  enum AgentApprovalRequest: Equatable, Sendable {
    case initial(AgentInitialApprovalRequest)
    case action(AgentSensitiveActionRequest)

    var id: UUID {
      switch self {
      case .initial(let value): value.id
      case .action(let value): value.id
      }
    }

    var client: AgentClientIdentity {
      switch self {
      case .initial(let value): value.client
      case .action(let value): value.client
      }
    }

    var profile: AgentApprovalProfileSummary {
      switch self {
      case .initial(let value): value.profile
      case .action(let value): value.profile
      }
    }

    var consecutiveDenials: Int {
      switch self {
      case .initial(let value): value.consecutiveDenials
      case .action(let value): value.consecutiveDenials
      }
    }

    var timeout: Duration {
      switch self {
      case .initial(let value): value.timeout
      case .action(let value): value.timeout
      }
    }

    func windowTitle(language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage) -> String {
      switch self {
      case .initial: AgentApprovalStrings.allowAgentAccessTitle(language: language)
      case .action: AgentApprovalStrings.confirmSensitiveActionTitle(language: language)
      }
    }
  }

  /// Final single-shot outcome produced by an approval prompt.
  enum AgentApprovalDecision: Equatable, Sendable {
    case approvedInitial(
      permissionLevel: AgentApprovalPermissionLevel,
      duration: AgentApprovalDuration)
    case allowedOnce
    case takeOver
    case denied
    case expired

    var isGranted: Bool {
      switch self {
      case .approvedInitial, .allowedOnce: true
      case .takeOver, .denied, .expired: false
      }
    }

    var isDeniedOrExpired: Bool {
      switch self {
      case .denied, .expired: true
      case .approvedInitial, .allowedOnce, .takeOver: false
      }
    }
  }

  /// Observable approval prompt state machine with monotonic key-window arming and single-shot resolution.
  @MainActor @Observable
  final class AgentApprovalModel {
    static let armingDelay: Duration = .milliseconds(600)

    let request: AgentApprovalRequest
    /// Decoded once at model initialization to avoid repeating ImageIO work inside SwiftUI view body.
    let previewImage: NSImage?
    var selectedPermissionLevel: AgentApprovalPermissionLevel = .defaultSelection
    var selectedDuration: AgentApprovalDuration

    private(set) var isWindowVisible = false
    private(set) var isWindowKey = false
    private(set) var armedSince: ContinuousClock.Instant?
    private(set) var isArmed = false
    private(set) var decision: AgentApprovalDecision?
    private(set) var startedAt: ContinuousClock.Instant?

    @ObservationIgnored private let now: @Sendable () -> ContinuousClock.Instant
    @ObservationIgnored private let armingDelayDuration: Duration
    @ObservationIgnored private let schedulesTimers: Bool
    @ObservationIgnored private var armingTask: Task<Void, Never>?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored var onResolve: ((AgentApprovalDecision) -> Void)?

    var isResolved: Bool { decision != nil }

    /// Approve / Allow Once stays disabled until visible and key for at least 600ms without expiring.
    var canApprove: Bool {
      _ = isArmed
      return isEligibleToApprove(at: now())
    }

    var showsConsecutiveDenialNotice: Bool {
      request.consecutiveDenials > 0
    }

    func consecutiveDenialMessage(
      language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
    ) -> String? {
      guard request.consecutiveDenials > 0 else { return nil }
      return AgentApprovalStrings.repeatedDenialsWarning(
        count: request.consecutiveDenials, language: language)
    }

    init(
      request: AgentApprovalRequest,
      armingDelay: Duration = AgentApprovalModel.armingDelay,
      schedulesTimers: Bool = true,
      now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
      onResolve: ((AgentApprovalDecision) -> Void)? = nil
    ) {
      self.request = request
      switch request {
      case .initial(let initial):
        previewImage = nil
        selectedDuration = initial.defaultDuration
      case .action(let action):
        previewImage = AgentApprovalPreviewImage.decode(action.previewPNGData)
        selectedDuration = .untilQuit
      }
      armingDelayDuration = armingDelay
      self.schedulesTimers = schedulesTimers
      self.now = now
      self.onResolve = onResolve
    }

    isolated deinit {
      cancelTimers()
      if !isResolved {
        let handler = onResolve
        onResolve = nil
        handler?(.denied)
      }
    }

    /// Idempotent presentation hook: never resets `startedAt` or extends remaining expiry on repeat calls.
    func markPresented() {
      guard !isResolved else { return }
      let instant = now()
      isWindowVisible = true
      if startedAt == nil {
        startedAt = instant
        if request.timeout <= .zero {
          expire()
          return
        }
        scheduleExpiryTimer()
      } else {
        if isExpired(at: instant) {
          _ = checkExpiration()
          return
        }
        if expiryTask == nil {
          scheduleExpiryTimer()
        }
      }
      if isWindowKey && armedSince == nil {
        beginArmingWindow()
      }
    }

    func handleDidBecomeKey() {
      guard !isResolved else { return }
      if isWindowKey && armedSince != nil {
        refreshArmingState()
        return
      }
      isWindowKey = true
      guard isWindowVisible else { return }
      beginArmingWindow()
    }

    func handleDidResignKey() {
      isWindowKey = false
      armedSince = nil
      isArmed = false
      armingTask?.cancel()
      armingTask = nil
    }

    func refreshArmingState() {
      guard !isResolved else { return }
      let instant = now()
      if isExpired(at: instant) {
        _ = checkExpiration()
        return
      }
      isArmed = isEligibleToApprove(at: instant)
    }

    @discardableResult
    func checkExpiration() -> Bool {
      guard !isResolved, isExpired(at: now()) else { return false }
      return expire()
    }

    /// Enforces monotonic 600ms key-window arming even on programmatic or race clicks.
    @discardableResult
    func approve() -> Bool {
      guard !isResolved else { return false }
      let instant = now()
      if isExpired(at: instant) {
        expire()
        return false
      }
      guard isEligibleToApprove(at: instant) else { return false }
      isArmed = true
      switch request {
      case .initial(let initial):
        let effectiveDuration: AgentApprovalDuration =
          initial.client.trustTier.allowsAlwaysDuration ? selectedDuration : .untilQuit
        return resolve(
          .approvedInitial(
            permissionLevel: selectedPermissionLevel,
            duration: effectiveDuration))
      case .action:
        return resolve(.allowedOnce)
      }
    }

    @discardableResult
    func deny() -> Bool {
      resolve(.denied)
    }

    @discardableResult
    func cancel() -> Bool {
      deny()
    }

    @discardableResult
    func takeOver() -> Bool {
      guard !isResolved else { return false }
      guard case .action(let action) = request, action.allowsTakeOver else { return false }
      let instant = now()
      if isExpired(at: instant) {
        expire()
        return false
      }
      return resolve(.takeOver)
    }

    @discardableResult
    func expire() -> Bool {
      resolve(.expired)
    }

    func cancelTimers() {
      armingTask?.cancel()
      armingTask = nil
      expiryTask?.cancel()
      expiryTask = nil
    }

    private func beginArmingWindow() {
      let instant = now()
      if isExpired(at: instant) {
        _ = checkExpiration()
        return
      }
      armedSince = instant
      isArmed = armingDelayDuration <= .zero
      armingTask?.cancel()
      guard schedulesTimers, armingDelayDuration > .zero else { return }
      armingTask = Task { @MainActor [weak self] in
        while !Task.isCancelled {
          guard let self, !self.isResolved, self.isWindowVisible, self.isWindowKey,
            let since = self.armedSince
          else { return }
          let current = self.now()
          if self.isExpired(at: current) {
            _ = self.checkExpiration()
            return
          }
          let elapsed = since.duration(to: current)
          if elapsed >= self.armingDelayDuration {
            self.refreshArmingState()
            return
          }
          let remaining = self.armingDelayDuration - elapsed
          do {
            try await Task.sleep(for: remaining)
          } catch {
            return
          }
        }
      }
    }

    private func scheduleExpiryTimer() {
      expiryTask?.cancel()
      guard schedulesTimers, request.timeout > .zero, startedAt != nil else { return }
      expiryTask = Task { @MainActor [weak self] in
        while !Task.isCancelled {
          guard let self, !self.isResolved, let started = self.startedAt else { return }
          let current = self.now()
          let elapsed = started.duration(to: current)
          if elapsed >= self.request.timeout {
            _ = self.checkExpiration()
            return
          }
          let remaining = self.request.timeout - elapsed
          do {
            try await Task.sleep(for: remaining)
          } catch {
            return
          }
        }
      }
    }

    private func isEligibleToApprove(at instant: ContinuousClock.Instant) -> Bool {
      guard !isResolved, isWindowVisible, isWindowKey, let armedSince else { return false }
      if isExpired(at: instant) { return false }
      return armedSince.duration(to: instant) >= armingDelayDuration
    }

    private func isExpired(at instant: ContinuousClock.Instant) -> Bool {
      guard let startedAt else { return false }
      return startedAt.duration(to: instant) >= request.timeout
    }

    @discardableResult
    private func resolve(_ next: AgentApprovalDecision) -> Bool {
      guard !isResolved else { return false }
      decision = next
      isArmed = false
      armedSince = nil
      cancelTimers()
      let handler = onResolve
      onResolve = nil
      handler?(next)
      return true
    }
  }

  /// Standalone window subclass that intercepts Cmd+W so closing always routes through Deny.
  @MainActor
  final class AgentApprovalPanelWindow: NSWindow {
    var onCloseShortcut: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
        onCloseShortcut?()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  }

  /// Hosts one agent approval or sensitive-action confirmation in a standalone macOS NSWindow.
  @MainActor
  final class AgentApprovalWindowController: NSObject, NSWindowDelegate {
    static let panelWidth: CGFloat = 480

    let model: AgentApprovalModel
    let window: NSWindow
    let presentsWindows: Bool

    private final class NotificationSequence: Sendable {
      private struct State {
        var latest: UInt64 = 0
        var latestDisarm: UInt64 = 0
        var appliedDisarm: UInt64 = 0
      }

      private let state = Mutex<State>(State())

      func next(isDisarm: Bool) -> UInt64 {
        state.withLock { value in
          value.latest &+= 1
          if isDisarm {
            value.latestDisarm = value.latest
          }
          return value.latest
        }
      }

      func isCurrent(_ token: UInt64) -> Bool {
        state.withLock { $0.latest == token }
      }

      func markDisarmApplied(for token: UInt64) {
        state.withLock { value in
          if token > value.appliedDisarm {
            value.appliedDisarm = token
          }
        }
      }

      func consumePendingDisarm(upTo token: UInt64) -> Bool {
        state.withLock { value in
          let target = min(value.latestDisarm, token)
          guard target > value.appliedDisarm else { return false }
          value.appliedDisarm = target
          return true
        }
      }
    }

    private let panelWindow: AgentApprovalPanelWindow
    private let notificationCenter: NotificationCenter
    private let notificationSequence = NotificationSequence()
    private var observers: [NSObjectProtocol] = []
    private var onDecision: ((AgentApprovalDecision) -> Void)?

    var decision: AgentApprovalDecision? { model.decision }
    var isResolved: Bool { model.isResolved }
    var canApprove: Bool { model.canApprove }

    init(
      request: AgentApprovalRequest,
      presentsWindows: Bool = true,
      armingDelay: Duration = AgentApprovalModel.armingDelay,
      schedulesTimers: Bool = true,
      now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
      notificationCenter: NotificationCenter = .default,
      onDecision: ((AgentApprovalDecision) -> Void)? = nil
    ) {
      self.presentsWindows = presentsWindows
      self.notificationCenter = notificationCenter
      self.onDecision = onDecision
      model = AgentApprovalModel(
        request: request,
        armingDelay: armingDelay,
        schedulesTimers: schedulesTimers,
        now: now)
      let approvalWindow = AgentApprovalPanelWindow(
        contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 520),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false)
      panelWindow = approvalWindow
      window = approvalWindow
      super.init()

      window.title = request.windowTitle()
      window.level = .floating
      window.isReleasedWhenClosed = false
      window.collectionBehavior = [.moveToActiveSpace]
      window.setAccessibilityIdentifier(AgentApprovalAccessibility.window)
      window.contentView = NSHostingView(
        rootView: AgentApprovalView(model: model).shellLocalization())
      window.delegate = self

      approvalWindow.onCloseShortcut = { [weak self] in
        guard let self else { return }
        _ = self.deny()
        self.window.orderOut(nil)
      }

      model.onResolve = { [weak self] decision in
        self?.finish(with: decision)
      }
      installWindowObservers()
    }

    isolated deinit {
      let unresolved = !model.isResolved
      let handler = onDecision
      onDecision = nil
      model.onResolve = nil
      teardownWindow()
      if unresolved {
        _ = model.deny()
        handler?(.denied)
      }
    }

    func show() {
      guard !model.isResolved else { return }
      model.markPresented()
      guard !model.isResolved else { return }
      fitWindowToContent()
      if presentsWindows {
        if !window.isVisible { window.center() }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if window.isKeyWindow && window.occlusionState.contains(.visible) && !model.isWindowKey {
          model.handleDidBecomeKey()
        }
      }
    }

    @discardableResult
    func approve() -> Bool {
      model.approve()
    }

    @discardableResult
    func deny() -> Bool {
      model.deny()
    }

    @discardableResult
    func cancel() -> Bool {
      model.cancel()
    }

    @discardableResult
    func takeOver() -> Bool {
      model.takeOver()
    }

    @discardableResult
    func expire() -> Bool {
      model.expire()
    }

    @discardableResult
    func checkExpiration() -> Bool {
      model.checkExpiration()
    }

    func refreshArmingState() {
      model.refreshArmingState()
    }

    func handleDidBecomeKey() {
      if presentsWindows, !window.occlusionState.contains(.visible) {
        model.handleDidResignKey()
        return
      }
      model.handleDidBecomeKey()
    }

    func handleDidResignKey() {
      model.handleDidResignKey()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
      _ = deny()
      sender.orderOut(nil)
      return false
    }

    func windowWillClose(_ notification: Notification) {
      _ = deny()
    }

    private nonisolated static func makeNotificationObserver(
      controller: AgentApprovalWindowController,
      sequence: NotificationSequence,
      isDisarm: Bool,
      action: @escaping @MainActor @Sendable (AgentApprovalWindowController, UInt64, Bool) -> Void
    ) -> @Sendable (Notification) -> Void {
      { [weak controller] _ in
        let token = sequence.next(isDisarm: isDisarm)
        if Thread.isMainThread {
          MainActor.assumeIsolated {
            guard let controller else { return }
            action(controller, token, sequence.isCurrent(token))
          }
        } else {
          DispatchQueue.main.async { [weak controller] in
            MainActor.assumeIsolated {
              guard let controller else { return }
              action(controller, token, sequence.isCurrent(token))
            }
          }
        }
      }
    }

    private func installWindowObservers() {
      let sequence = notificationSequence

      let becomeKey = notificationCenter.addObserver(
        forName: NSWindow.didBecomeKeyNotification, object: window, queue: nil,
        using: Self.makeNotificationObserver(
          controller: self, sequence: sequence, isDisarm: false
        ) { controller, token, isCurrent in
          if controller.presentsWindows {
            guard controller.window.isKeyWindow,
              controller.window.occlusionState.contains(.visible)
            else {
              controller.model.handleDidResignKey()
              return
            }
          }
          guard isCurrent else { return }
          if sequence.consumePendingDisarm(upTo: token) {
            controller.model.handleDidResignKey()
          }
          controller.model.handleDidBecomeKey()
        })
      let resignKey = notificationCenter.addObserver(
        forName: NSWindow.didResignKeyNotification, object: window, queue: nil,
        using: Self.makeNotificationObserver(
          controller: self, sequence: sequence, isDisarm: true
        ) { controller, token, _ in
          sequence.markDisarmApplied(for: token)
          controller.model.handleDidResignKey()
        })
      let miniaturize = notificationCenter.addObserver(
        forName: NSWindow.didMiniaturizeNotification, object: window, queue: nil,
        using: Self.makeNotificationObserver(
          controller: self, sequence: sequence, isDisarm: true
        ) { controller, token, _ in
          sequence.markDisarmApplied(for: token)
          controller.model.handleDidResignKey()
        })
      observers = [becomeKey, resignKey, miniaturize]

      if presentsWindows {
        let occlusion = notificationCenter.addObserver(
          forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: nil,
          using: Self.makeNotificationObserver(
            controller: self, sequence: sequence, isDisarm: false
          ) { controller, token, isCurrent in
            if !controller.window.occlusionState.contains(.visible) {
              sequence.markDisarmApplied(for: token)
              controller.model.handleDidResignKey()
            } else if isCurrent, controller.window.isKeyWindow {
              if sequence.consumePendingDisarm(upTo: token) {
                controller.model.handleDidResignKey()
              }
              controller.model.handleDidBecomeKey()
            }
          })
        observers.append(occlusion)
      }
    }

    private func fitWindowToContent() {
      guard let contentView = window.contentView else { return }
      contentView.frame = NSRect(x: 0, y: 0, width: Self.panelWidth, height: 520)
      contentView.layoutSubtreeIfNeeded()
      let fitting = contentView.fittingSize
      let clampedHeight = min(max(fitting.height, 340), 700)
      window.setContentSize(NSSize(width: Self.panelWidth, height: clampedHeight))
    }

    private func finish(with decision: AgentApprovalDecision) {
      teardownWindow()
      let handler = onDecision
      onDecision = nil
      handler?(decision)
    }

    private func teardownWindow() {
      observers.forEach(notificationCenter.removeObserver)
      observers = []
      panelWindow.onCloseShortcut = nil
      model.cancelTimers()
      window.delegate = nil
      window.orderOut(nil)
    }
  }

  /// Root SwiftUI surface hosted inside `AgentApprovalWindowController`.
  struct AgentApprovalView: View {
    @Bindable var model: AgentApprovalModel
    var language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            switch model.request {
            case .initial(let initial):
              AgentInitialApprovalContent(
                request: initial,
                selectedPermissionLevel: $model.selectedPermissionLevel,
                selectedDuration: $model.selectedDuration,
                denialNotice: model.consecutiveDenialMessage(language: language),
                language: language)
            case .action(let action):
              AgentSensitiveActionContent(
                request: action,
                previewImage: model.previewImage,
                denialNotice: model.consecutiveDenialMessage(language: language),
                language: language)
            }
          }
          .padding(24)
          .frame(maxWidth: .infinity, alignment: .leading)
        }

        Divider()

        VStack(alignment: .leading, spacing: 8) {
          if !model.canApprove && !model.isResolved {
            Text(AgentApprovalStrings.armingDelayHint(language: language))
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          actionBar
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
      }
      .frame(width: AgentApprovalWindowController.panelWidth)
      .background(Color(nsColor: .windowBackgroundColor))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier(AgentApprovalAccessibility.panel)
    }

    private var actionBar: some View {
      HStack(spacing: 10) {
        Button(AgentApprovalStrings.denyButton(language: language), role: .cancel) {
          _ = model.deny()
        }
        .keyboardShortcut(.cancelAction)
        .disabled(model.isResolved)
        .accessibilityIdentifier(AgentApprovalAccessibility.deny)

        Spacer(minLength: 12)

        if case .action(let action) = model.request, action.allowsTakeOver {
          Button(AgentApprovalStrings.takeOverButton(language: language)) {
            _ = model.takeOver()
          }
          .disabled(model.isResolved)
          .accessibilityIdentifier(AgentApprovalAccessibility.takeOver)
        }

        Button(approveTitle) {
          _ = model.approve()
        }
        .buttonStyle(.borderedProminent)
        .disabled(!model.canApprove)
        .accessibilityIdentifier(AgentApprovalAccessibility.approve)
      }
    }

    private var approveTitle: String {
      switch model.request {
      case .initial:
        AgentApprovalStrings.approveButton(language: language)
      case .action:
        AgentApprovalStrings.allowOnceButton(language: language)
      }
    }
  }

  private struct AgentInitialApprovalContent: View {
    let request: AgentInitialApprovalRequest
    @Binding var selectedPermissionLevel: AgentApprovalPermissionLevel
    @Binding var selectedDuration: AgentApprovalDuration
    let denialNotice: String?
    let language: BrowserLanguage

    var body: some View {
      VStack(alignment: .leading, spacing: 16) {
        Label {
          Text(AgentApprovalStrings.allowAgentAccessTitle(language: language))
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: "person.badge.shield.checkmark")
        }
        .font(.title2.weight(.semibold))
        .accessibilityAddTraits(AgentApprovalAccessibility.headingTraits)

        AgentClientIdentityCard(client: request.client, language: language)

        AgentProfileSummaryCard(
          profile: request.profile,
          scopeNote: AgentApprovalStrings.profileScopeNote(language: language),
          language: language)

        if request.showsSecurityWarning {
          AgentSecurityWarningCallout(
            trustTier: request.client.trustTier,
            globalExtensions: request.sanitizedGlobalExtensions(language: language),
            language: language)
        }

        if let denialNotice {
          AgentDenialNoticeCallout(message: denialNotice)
        }

        AgentPermissionLevelPicker(
          selection: $selectedPermissionLevel,
          language: language)

        AgentApprovalDurationPicker(
          selection: $selectedDuration,
          trustTier: request.client.trustTier,
          language: language)
      }
    }
  }

  private struct AgentSensitiveActionContent: View {
    let request: AgentSensitiveActionRequest
    let previewImage: NSImage?
    let denialNotice: String?
    let language: BrowserLanguage

    var body: some View {
      VStack(alignment: .leading, spacing: 16) {
        VStack(alignment: .leading, spacing: 8) {
          Label {
            Text(AgentApprovalStrings.confirmSensitiveActionTitle(language: language))
              .fixedSize(horizontal: false, vertical: true)
          } icon: {
            Image(systemName: request.category.symbol)
              .foregroundStyle(.orange)
          }
          .font(.title2.weight(.semibold))
          .accessibilityAddTraits(AgentApprovalAccessibility.headingTraits)

          AgentCategoryBadge(category: request.category, language: language)
        }

        AgentActionContextStrip(
          client: request.client,
          profile: request.profile,
          language: language)

        VStack(alignment: .leading, spacing: 6) {
          Text(AgentApprovalStrings.locationSection(language: language))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(AgentApprovalAccessibility.headingTraits)
          Text(request.formattedOriginAndPath)
            .font(.callout.monospaced())
            .textSelection(.enabled)
            .environment(\.layoutDirection, .leftToRight)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AgentApprovalAccessibility.actionOrigin)

        VStack(alignment: .leading, spacing: 8) {
          Text(AgentApprovalStrings.targetSection(language: language))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(AgentApprovalAccessibility.headingTraits)

          if let role = request.sanitizedRole {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Text(AgentApprovalStrings.roleLabel(language: language))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
              Text(role)
                .font(.callout.monospaced())
                .environment(\.layoutDirection, .leftToRight)
                .fixedSize(horizontal: false, vertical: true)
            }
          }

          if request.hasUnlabeledTarget {
            VStack(alignment: .leading, spacing: 6) {
              Label {
                Text(AgentApprovalStrings.unlabeledControlWarningTitle(language: language))
                  .fixedSize(horizontal: false, vertical: true)
              } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
              }
              .font(.headline)
              .foregroundStyle(.orange)
              .accessibilityAddTraits(AgentApprovalAccessibility.headingTraits)

              Text(AgentApprovalStrings.unlabeledControlWarningBody(language: language))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
              RoundedRectangle(cornerRadius: 8).stroke(.orange.opacity(0.35), lineWidth: 1)
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AgentApprovalAccessibility.unlabeledWarning)
          } else if let label = request.sanitizedLabel {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Text(AgentApprovalStrings.elementLabel(language: language))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
              Text(label)
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            }
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AgentApprovalAccessibility.actionTarget)

        if let previewImage {
          VStack(alignment: .leading, spacing: 6) {
            Text(AgentApprovalStrings.previewSection(language: language))
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
              .accessibilityAddTraits(AgentApprovalAccessibility.headingTraits)

            Image(nsImage: previewImage)
              .resizable()
              .scaledToFit()
              .frame(maxWidth: .infinity, maxHeight: 160)
              .padding(6)
              .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
              .overlay(
                RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.12), lineWidth: 1)
              )
              .accessibilityLabel(AgentApprovalStrings.previewSection(language: language))
          }
        }

        if !request.files.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            Text(AgentApprovalStrings.filesToUploadSection(language: language))
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
              .accessibilityAddTraits(AgentApprovalAccessibility.headingTraits)

            ForEach(request.files) { file in
              VStack(alignment: .leading, spacing: 2) {
                Text(file.sanitizedPath)
                  .font(.caption.monospaced())
                  .environment(\.layoutDirection, .leftToRight)
                  .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                  Text(PanelsL10n.byteCount(file.byteSize, language: language))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                  Text("·")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                  Text(file.sanitizedMIMEType)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .environment(\.layoutDirection, .leftToRight)
                    .fixedSize(horizontal: false, vertical: true)
                }
              }
              .padding(8)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
            }
          }
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier(AgentApprovalAccessibility.actionFiles)
        }

        if let denialNotice {
          AgentDenialNoticeCallout(message: denialNotice)
        }

        Text(AgentApprovalStrings.allowOnceScopeNote(language: language))
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private struct AgentClientIdentityCard: View {
    let client: AgentClientIdentity
    let language: BrowserLanguage

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(AgentApprovalStrings.agentSection(language: language))
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(AgentApprovalAccessibility.headingTraits)

        HStack(alignment: .center, spacing: 8) {
          Text(client.displayPrimaryName(language: language))
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 8)
          AgentTrustTierBadge(tier: client.trustTier, language: language)
        }

        if let bundleID = client.sanitizedBundleIdentifier {
          Text(bundleID)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .environment(\.layoutDirection, .leftToRight)
            .fixedSize(horizontal: false, vertical: true)
        } else if let path = client.sanitizedProcessPath {
          Text(path)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .environment(\.layoutDirection, .leftToRight)
            .fixedSize(horizontal: false, vertical: true)
        }

        if let hint = client.sanitizedClientHint {
          Divider()
          VStack(alignment: .leading, spacing: 2) {
            Text(AgentApprovalStrings.reportedLabelPrefix(language: language))
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            Text(hint)
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier(AgentApprovalAccessibility.clientHint)
        }
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier(AgentApprovalAccessibility.client)
    }
  }

  private struct AgentTrustTierBadge: View {
    let tier: AgentClientTrustTier
    let language: BrowserLanguage

    var body: some View {
      Label {
        Text(AgentApprovalStrings.trustTierBadge(tier, language: language))
          .fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: tier.badgeSymbol)
      }
      .font(.caption.weight(.medium))
      .foregroundStyle(tier.badgeTint)
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .background(tier.badgeTint.opacity(0.14), in: Capsule())
    }
  }

  private struct AgentProfileSummaryCard: View {
    let profile: AgentApprovalProfileSummary
    let scopeNote: String?
    let language: BrowserLanguage

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(AgentApprovalStrings.profileSection(language: language))
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(AgentApprovalAccessibility.headingTraits)

        HStack(alignment: .center, spacing: 10) {
          ProfileBadge(color: profile.badgeColor, symbol: profile.symbol, size: 32)
          VStack(alignment: .leading, spacing: 2) {
            Text(profile.displayName(language: language))
              .font(.headline)
              .fixedSize(horizontal: false, vertical: true)
            if let email = profile.sanitizedAccountEmail {
              Text(email)
                .font(.callout)
                .foregroundStyle(.secondary)
                .environment(\.layoutDirection, .leftToRight)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          Spacer(minLength: 0)
        }

        if let scopeNote {
          Text(scopeNote)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier(AgentApprovalAccessibility.profile)
    }
  }

  private struct AgentActionContextStrip: View {
    let client: AgentClientIdentity
    let profile: AgentApprovalProfileSummary
    let language: BrowserLanguage

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack(alignment: .center, spacing: 8) {
          VStack(alignment: .leading, spacing: 2) {
            Text(client.displayPrimaryName(language: language))
              .font(.subheadline.weight(.semibold))
              .fixedSize(horizontal: false, vertical: true)
            AgentTrustTierBadge(tier: client.trustTier, language: language)
          }
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier(AgentApprovalAccessibility.client)

          Image(systemName: "chevron.forward")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)

          HStack(alignment: .center, spacing: 8) {
            ProfileBadge(color: profile.badgeColor, symbol: profile.symbol, size: 24)
            VStack(alignment: .leading, spacing: 1) {
              Text(profile.displayName(language: language))
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
              if let email = profile.sanitizedAccountEmail {
                Text(email)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .environment(\.layoutDirection, .leftToRight)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
          }
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier(AgentApprovalAccessibility.profile)

          Spacer(minLength: 0)
        }

        if let hint = client.sanitizedClientHint {
          HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(AgentApprovalStrings.reportedLabelPrefix(language: language))
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            Text(hint)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier(AgentApprovalAccessibility.clientHint)
        }
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
  }

  private struct AgentSecurityWarningCallout: View {
    let trustTier: AgentClientTrustTier
    let globalExtensions: [String]
    let language: BrowserLanguage

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Label {
          Text(AgentApprovalStrings.securityWarning(language: language))
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(.headline)
        .foregroundStyle(.orange)
        .accessibilityAddTraits(AgentApprovalAccessibility.headingTraits)

        if trustTier.requiresTrustWarning {
          Text(AgentApprovalStrings.unverifiedTrustWarning(language: language))
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
        }

        if !globalExtensions.isEmpty {
          Text(
            AgentApprovalStrings.globalExtensionsWarning(
              extensionsList: formattedExtensionList, language: language)
          )
          .font(.callout)
          .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).stroke(.orange.opacity(0.35), lineWidth: 1))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier(AgentApprovalAccessibility.trustWarning)
    }

    private var formattedExtensionList: String {
      let formatter = ListFormatter()
      formatter.locale = PanelsL10n.formattingLocale(for: language)
      return formatter.string(from: globalExtensions) ?? globalExtensions.joined(separator: ", ")
    }
  }

  private struct AgentDenialNoticeCallout: View {
    let message: String

    var body: some View {
      Label {
        Text(message)
          .font(.callout)
          .fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: "hand.raised.fill")
          .foregroundStyle(.orange)
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier(AgentApprovalAccessibility.denialNotice)
    }
  }

  private struct AgentCategoryBadge: View {
    let category: AgentSensitiveActionCategory
    let language: BrowserLanguage

    var body: some View {
      Label {
        Text(AgentApprovalStrings.actionCategoryTitle(category, language: language))
          .fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: category.symbol)
      }
      .font(.caption.weight(.semibold))
      .foregroundStyle(.orange)
      .padding(.horizontal, 10)
      .padding(.vertical, 4)
      .background(.orange.opacity(0.14), in: Capsule())
    }
  }

  private struct AgentPermissionLevelPicker: View {
    @Binding var selection: AgentApprovalPermissionLevel
    let language: BrowserLanguage

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(AgentApprovalStrings.permissionLevelSection(language: language))
          .font(.headline)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(AgentApprovalAccessibility.headingTraits)

        ForEach(AgentApprovalPermissionLevel.allCases) { level in
          let isSelected = selection == level
          Button {
            selection = level
          } label: {
            HStack(alignment: .top, spacing: 10) {
              Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .font(.body)
                .padding(.top, 1)
                .accessibilityHidden(true)

              VStack(alignment: .leading, spacing: 2) {
                Text(AgentApprovalStrings.permissionTitle(level, language: language))
                  .font(.body.weight(.medium))
                  .foregroundStyle(.primary)
                  .fixedSize(horizontal: false, vertical: true)
                Text(AgentApprovalStrings.permissionDescription(level, language: language))
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }

              Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
              isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04),
              in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 8)
                .stroke(
                  isSelected ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.1),
                  lineWidth: 1)
            )
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier(AgentApprovalAccessibility.permissionOption(level))
          .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier(AgentApprovalAccessibility.permissionLevel)
    }
  }

  private struct AgentApprovalDurationPicker: View {
    @Binding var selection: AgentApprovalDuration
    let trustTier: AgentClientTrustTier
    let language: BrowserLanguage

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(AgentApprovalStrings.durationSection(language: language))
          .font(.headline)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(AgentApprovalAccessibility.headingTraits)

        ForEach(trustTier.availableApprovalDurations) { duration in
          let isSelected = selection == duration
          Button {
            selection = duration
          } label: {
            HStack(alignment: .top, spacing: 10) {
              Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .font(.body)
                .padding(.top, 1)
                .accessibilityHidden(true)

              VStack(alignment: .leading, spacing: 2) {
                Text(AgentApprovalStrings.durationTitle(duration, language: language))
                  .font(.body.weight(.medium))
                  .foregroundStyle(.primary)
                  .fixedSize(horizontal: false, vertical: true)
                Text(
                  AgentApprovalStrings.durationDescription(
                    duration, trustTier: trustTier, language: language)
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
              }

              Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
              isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04),
              in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 8)
                .stroke(
                  isSelected ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.1),
                  lineWidth: 1)
            )
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier(AgentApprovalAccessibility.durationOption(duration))
          .accessibilityAddTraits(isSelected ? .isSelected : [])
        }

        if trustTier == .localCLITerminal && selection == .always {
          Label {
            Text(AgentApprovalStrings.sharedCLIGroupAlwaysWarning(language: language))
              .font(.caption)
              .fixedSize(horizontal: false, vertical: true)
          } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
          }
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
          .overlay(
            RoundedRectangle(cornerRadius: 8).stroke(.orange.opacity(0.35), lineWidth: 1)
          )
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier(AgentApprovalAccessibility.durationWarning)
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier(AgentApprovalAccessibility.duration)
    }
  }
#endif
