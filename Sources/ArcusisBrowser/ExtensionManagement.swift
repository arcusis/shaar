// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import CryptoKit
import Foundation
import ShaarEngineC

/// A manifest or runtime error reported by Chromium for an unpacked extension.
struct ManagedExtensionError: Identifiable, Equatable, Decodable {
  enum Kind: String, Equatable, Decodable {
    case manifest
    case runtime
    case `internal`

    var label: String {
      switch self {
      case .manifest: SettingsL10n.string("Manifest")
      case .runtime: SettingsL10n.string("Runtime")
      case .internal: SettingsL10n.string("Internal")
      }
    }
  }

  enum Severity: String, Equatable, Decodable {
    case warning
    case error
  }

  let type: Kind
  let severity: Severity
  let message: String
  let source: String
  let occurrences: Int

  var id: String { "\(type.rawValue)|\(severity.rawValue)|\(source)|\(message)" }

  init(
    type: Kind, severity: Severity, message: String, source: String = "", occurrences: Int = 1
  ) {
    self.type = type
    self.severity = severity
    self.message = BrowserExtensionText.sanitizedForDisplay(message)
    self.source = BrowserExtensionText.sanitizedForDisplay(source)
    self.occurrences = max(1, occurrences)
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let rawType = try values.decodeIfPresent(String.self, forKey: .type) ?? "runtime"
    let rawSeverity = try values.decodeIfPresent(String.self, forKey: .severity) ?? "error"
    self.init(
      type: Kind(rawValue: rawType) ?? .runtime,
      severity: Severity(rawValue: rawSeverity) ?? .error,
      message: try values.decode(String.self, forKey: .message),
      source: try values.decodeIfPresent(String.self, forKey: .source) ?? "",
      occurrences: try values.decodeIfPresent(Int.self, forKey: .occurrences) ?? 1)
  }

  private enum CodingKeys: String, CodingKey {
    case type, severity, message, source, occurrences
  }
}

/// An installed extension as `chrome.management` reports it for one profile.
struct ManagedExtension: Identifiable, Equatable, Decodable {
  let id: String
  let name: String
  let version: String
  let description: String
  let enabled: Bool
  let mayDisable: Bool
  let permissions: [String]
  let hostPermissions: [String]
  var siteAccess: String? = nil
  var incognitoEnabled: Bool? = nil
  /// Installed from the Chrome Web Store. Only these can be made global.
  var fromWebStore = false
  /// Manifest and runtime errors reported by the engine for unpacked extensions.
  var errors: [ManagedExtensionError] = []

  init(
    id: String, name: String, version: String, description: String, enabled: Bool,
    mayDisable: Bool, permissions: [String], hostPermissions: [String],
    siteAccess: String? = nil, incognitoEnabled: Bool? = nil, fromWebStore: Bool = false,
    errors: [ManagedExtensionError] = []
  ) {
    self.id = id
    self.name = BrowserExtensionText.sanitizedForDisplay(name)
    self.version = version
    self.description = BrowserExtensionText.sanitizedForDisplay(description)
    self.enabled = enabled
    self.mayDisable = mayDisable
    self.permissions = permissions.map(BrowserExtensionText.sanitizedForDisplay)
    self.hostPermissions = hostPermissions.map(BrowserExtensionText.sanitizedForDisplay)
    self.siteAccess = siteAccess.map(BrowserExtensionText.sanitizedForDisplay)
    self.incognitoEnabled = incognitoEnabled
    self.fromWebStore = fromWebStore
    self.errors = errors
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try values.decode(String.self, forKey: .id),
      name: try values.decode(String.self, forKey: .name),
      version: try values.decode(String.self, forKey: .version),
      description: try values.decode(String.self, forKey: .description),
      enabled: try values.decode(Bool.self, forKey: .enabled),
      mayDisable: try values.decode(Bool.self, forKey: .mayDisable),
      permissions: try values.decode([String].self, forKey: .permissions),
      hostPermissions: try values.decode([String].self, forKey: .hostPermissions),
      siteAccess: try values.decodeIfPresent(String.self, forKey: .siteAccess),
      incognitoEnabled: try values.decodeIfPresent(Bool.self, forKey: .incognitoEnabled),
      fromWebStore: try values.decodeIfPresent(Bool.self, forKey: .fromWebStore) ?? false,
      errors: try values.decodeIfPresent([ManagedExtensionError].self, forKey: .errors) ?? [])
  }

  private enum CodingKeys: String, CodingKey {
    case id, name, version, description, enabled, mayDisable, permissions, hostPermissions,
      siteAccess, incognitoEnabled, fromWebStore, errors
  }

  func help(actionTitle: String?) -> String {
    guard let title = actionTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
      !title.isEmpty, title != name
    else { return name }
    return "\(name): \(title)"
  }
}

enum ExtensionManagementOperation: Equatable {
  case list
  case setEnabled(id: String, enabled: Bool)
  case uninstall(id: String)
  case details(id: String)

  var extensionID: String? {
    switch self {
    case .list: nil
    case .setEnabled(let id, _), .uninstall(let id), .details(let id): id
    }
  }

  var bridgeOperation: ARCExtensionManagementOperation {
    switch self {
    case .list: .list
    case .setEnabled: .setEnabled
    case .uninstall: .uninstall
    case .details: .details
    }
  }

  var enabled: Bool {
    guard case .setEnabled(_, let enabled) = self else { return false }
    return enabled
  }

  static func isValidProfileID(_ value: String) -> Bool {
    guard let id = UUID(uuidString: value) else { return false }
    return id.uuidString.caseInsensitiveCompare(value) == .orderedSame
  }
}

enum ExtensionSiteAccess: String, CaseIterable, Identifiable {
  case onClick
  case onSite
  case onAllSites

  var id: String { rawValue }

  var title: String {
    switch self {
    case .onClick: SettingsL10n.string("On click")
    case .onSite: SettingsL10n.string("On this site")
    case .onAllSites: SettingsL10n.string("On all sites")
    }
  }

  static func recognized(_ raw: String?) -> ExtensionSiteAccess? {
    guard let raw else { return nil }
    return ExtensionSiteAccess(rawValue: raw)
  }
}

enum ExtensionInstallNotice {
  static var needsNewerEngine: String {
    SettingsL10n.string("This feature needs a newer Shaar engine.")
  }

  static var siteAccessRefused: String {
    SettingsL10n.string("This Shaar engine cannot change extension site access yet.")
  }

  static var installFailed: String {
    SettingsL10n.string("The extension could not be installed.")
  }

  static let maxFailureDetailLength = 240

  static func failureDetail(json: String?, code: Int) -> String? {
    if let data = json?.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    {
      for key in ["error", "message", "detail"] {
        if let raw = object[key] as? String {
          let cleaned = BrowserExtensionText.sanitizedForDisplay(raw)
          if !cleaned.isEmpty {
            return String(cleaned.prefix(maxFailureDetailLength))
          }
        }
      }
    }
    switch code {
    case Int(SHAAR_NOT_READY.rawValue):
      return SettingsL10n.string(
        "Open a browser tab in this profile before loading an unpacked extension.")
    case Int(SHAAR_WRONG_PROFILE.rawValue):
      return SettingsL10n.string("The selected tab belongs to a different profile.")
    case Int(SHAAR_POLICY_BLOCKED.rawValue):
      return SettingsL10n.string("Extension developer mode is disabled for this profile.")
    case Int(SHAAR_IO_ERROR.rawValue):
      return SettingsL10n.string("The extension manifest could not be read or parsed.")
    default:
      return nil
    }
  }

  static var developerModeFailed: String {
    SettingsL10n.string("Developer mode could not be changed.")
  }

  static var privateAccessRefused: String {
    SettingsL10n.string("This Shaar engine cannot change private-window access yet.")
  }
}

/// The page origin Shaar sends with a site-access change. Default ports stay omitted,
/// and an IPv6 host keeps its brackets.
enum ExtensionPageOrigin {
  static func string(from url: URL) -> String? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      let host = components.host?.lowercased(), !host.isEmpty,
      components.port.map({ (0...65535).contains($0) }) ?? true
    else { return nil }
    let bareHost =
      host.hasPrefix("[") && host.hasSuffix("]")
      ? String(host.dropFirst().dropLast()) : host
    let formattedHost = bareHost.contains(":") ? "[\(bareHost)]" : bareHost
    if let port = components.port, !isDefault(port, scheme: scheme) {
      return "\(scheme)://\(formattedHost):\(port)"
    }
    return "\(scheme)://\(formattedHost)"
  }

  private static func isDefault(_ port: Int, scheme: String) -> Bool {
    (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
  }

  static func accepts(_ origin: String) -> Bool {
    guard let url = URL(string: origin) else { return false }
    return string(from: url) == origin
  }
}

/// A directory the user chose for an unpacked Manifest V3 extension.
enum ExtensionUnpackedFolder {
  struct Validated: Sendable, Equatable {
    let path: String
    let extensionID: String
  }

  @concurrent static func validated(_ url: URL) async -> Validated? {
    inspect(url)
  }

  @concurrent static func validatedDirectory(_ url: URL) async -> String? {
    directory(url)
  }

  static func directory(_ url: URL) -> String? {
    inspect(url)?.path
  }

  static func inspect(_ url: URL) -> Validated? {
    guard url.isFileURL else { return nil }
    let folder = url.standardizedFileURL
    guard folder.path.hasPrefix("/"), !folder.path.contains("..") else { return nil }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { return nil }
    let manifest = folder.appending(path: "manifest.json")
    guard
      let sizeValues = try? manifest.resourceValues(forKeys: [.fileSizeKey]),
      let manifestSize = sizeValues.fileSize, manifestSize <= 1_048_576,
      let values = try? manifest.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
      values.isRegularFile == true, values.isSymbolicLink != true,
      let data = try? Data(contentsOf: manifest), data.count <= 1_048_576,
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      object["manifest_version"] as? Int == 3,
      let name = object["name"] as? String,
      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return Validated(path: folder.path, extensionID: extensionID(for: folder, manifest: object))
  }

  /// Chromium derives an unpacked extension ID from the manifest's base64 public key when present,
  /// otherwise from the canonical folder path, mapping the first 16 SHA-256 bytes to `a...p`.
  static func extensionID(for folder: URL, manifest: [String: Any] = [:]) -> String {
    let source: Data
    if let key = manifest["key"] as? String,
      let decoded = Data(base64Encoded: key, options: .ignoreUnknownCharacters),
      !decoded.isEmpty
    {
      source = decoded
    } else {
      let canonical = folder.resolvingSymlinksInPath().standardizedFileURL.path
      source = Data(canonical.utf8)
    }
    let digest = SHA256.hash(data: source)
    var scalars: [UnicodeScalar] = []
    scalars.reserveCapacity(32)
    for byte in digest.prefix(16) {
      scalars.append(UnicodeScalar(97 + Int(byte >> 4))!)
      scalars.append(UnicodeScalar(97 + Int(byte & 0x0F))!)
    }
    return String(String.UnicodeScalarView(scalars))
  }
}

enum ExtensionManageReply: Equatable {
  case prompted
  case updated
  case unsupported
  case failed

  init(json: String?, code: Int, action: String? = nil) {
    if code == 15 {
      self = .unsupported
      return
    }
    if code == 1 {
      self =
        ["setDeveloperMode", "loadUnpacked"].contains(action ?? "")
        ? .unsupported : .failed
      return
    }
    guard code == 0, let data = json?.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      object["schemaVersion"] as? Int == 1
    else {
      self = .failed
      return
    }
    if object["prompted"] as? Bool == true {
      self = .prompted
      return
    }
    self = .updated
  }
}

enum ExtensionConsentPermissions {
  static let unknownAccess = PanelsL10n.string("Unknown access")

  static func displayValues(
    permissions: [String], hostPermissions: [String]?, complete: Bool
  ) -> [String] {
    var values = permissions
    if let hostPermissions {
      values += hostPermissions.map { PanelsL10n.format("Site access: %@", .string($0)) }
    }
    if !complete || hostPermissions == nil {
      values.append(unknownAccess)
    }
    return values
  }
}

enum ExtensionManagementResult {
  case value(Data)
  case failure(String)

  init?(json: String?) {
    guard let data = json?.data(using: .utf8) else { return nil }
    if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let error = object["error"] as? String
    {
      self = .failure(error)
    } else {
      self = .value(data)
    }
  }
}

/// Reads an extension's icon from its installed manifest; Chromium keeps one folder per version.
enum ExtensionIconLoader {
  static func icon(for extensionID: String, version: String, in extensionsDirectory: URL)
    -> NSImage?
  {
    data(for: extensionID, version: version, in: extensionsDirectory).flatMap(NSImage.init(data:))
  }

  @concurrent static func readIcons(_ items: [ManagedExtension], in directory: URL) async
    -> [String: Data]
  {
    var result: [String: Data] = [:]
    for item in items {
      guard !Task.isCancelled else { break }
      result[item.id] = data(for: item.id, version: item.version, in: directory)
    }
    return result
  }

  private static func data(for extensionID: String, version: String, in extensionsDirectory: URL)
    -> Data?
  {
    guard BrowserExtension.isValidID(extensionID) else { return nil }
    let resolvedExtensionsDirectory = extensionsDirectory.resolvingSymlinksInPath()
      .standardizedFileURL
    let root = extensionsDirectory.appending(path: extensionID, directoryHint: .isDirectory)
    let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
    guard Self.isContained(resolvedRoot, in: resolvedExtensionsDirectory) else { return nil }
    guard
      let folder = try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: nil
      ).first(where: { $0.lastPathComponent.hasPrefix("\(version)_") })
    else { return nil }
    let resolvedFolder = folder.resolvingSymlinksInPath().standardizedFileURL
    guard Self.isContained(resolvedFolder, in: resolvedRoot) else { return nil }
    let manifestURL = resolvedFolder.appending(path: "manifest.json")
    guard
      let manifestValues = try? manifestURL.resourceValues(
        forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
      manifestValues.isRegularFile == true, manifestValues.isSymbolicLink != true,
      let manifestSize = manifestValues.fileSize, manifestSize <= 1_048_576,
      let data = try? Data(contentsOf: manifestURL), data.count <= 1_048_576,
      let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let relative = largestIcon(in: manifest)
    else { return nil }
    let file = resolvedFolder.appending(path: relative).standardizedFileURL
    // Manifest paths are untrusted; never read outside the extension's own folder.
    guard Self.isContained(file, in: resolvedFolder) else { return nil }
    let resolvedFile = file.resolvingSymlinksInPath().standardizedFileURL
    guard Self.isContained(resolvedFile, in: resolvedFolder),
      let iconValues = try? resolvedFile.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
      iconValues.isRegularFile == true,
      let iconSize = iconValues.fileSize, iconSize <= 4 * 1_048_576,
      let data = try? Data(contentsOf: resolvedFile), data.count <= 4 * 1_048_576
    else { return nil }
    return data
  }

  private static func isContained(_ child: URL, in parent: URL) -> Bool {
    let parentPath = parent.standardizedFileURL.path
    let childPath = child.standardizedFileURL.path
    let prefix = parentPath.hasSuffix("/") ? parentPath : parentPath + "/"
    return childPath != parentPath && childPath.hasPrefix(prefix)
  }

  private static func largestIcon(in manifest: [String: Any]) -> String? {
    let action = (manifest["action"] ?? manifest["browser_action"]) as? [String: Any]
    for candidate in [manifest["icons"], action?["default_icon"]] {
      if let path = candidate as? String { return path }
      if let sizes = candidate as? [String: String],
        let largest = sizes.max(by: { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) })
      {
        return largest.value
      }
    }
    return nil
  }
}

enum ExtensionManageDelivery {
  static func deliver(
    _ reply: ExtensionManageReply,
    to completion: @escaping @MainActor @Sendable (ExtensionManageReply) -> Void
  ) {
    if Thread.isMainThread {
      MainActor.assumeIsolated { completion(reply) }
      return
    }
    DispatchQueue.main.async {
      MainActor.assumeIsolated { completion(reply) }
    }
  }

  static func deliver(
    _ reply: String?, to completion: @escaping @MainActor @Sendable (String?) -> Void
  ) {
    if Thread.isMainThread {
      MainActor.assumeIsolated { completion(reply) }
      return
    }
    DispatchQueue.main.async {
      MainActor.assumeIsolated { completion(reply) }
    }
  }
}

extension ARCChromiumRuntime {
  /// Submits one extension-manage payload and interprets legacy refusal codes by action.
  func submitExtensionManage(
    profileID: UUID, tabID: UUID?, payload: [String: Any],
    completion: @escaping @MainActor @Sendable (ExtensionManageReply) -> Void
  ) {
    submitExtensionManageWithDetail(profileID: profileID, tabID: tabID, payload: payload) {
      reply, _ in
      completion(reply)
    }
  }

  func submitExtensionManageWithDetail(
    profileID: UUID, tabID: UUID?, payload: [String: Any],
    completion: @escaping @MainActor @Sendable (ExtensionManageReply, String?) -> Void
  ) {
    let action = payload["action"] as? String
    submitExtensionManage(
      forProfileID: profileID.uuidString, tabID: tabID?.uuidString, payload: payload
    ) { json, code in
      let reply = ExtensionManageReply(json: json, code: code, action: action)
      let detail =
        reply == .failed ? ExtensionInstallNotice.failureDetail(json: json, code: code) : nil
      ExtensionManageDelivery.deliver(reply) { delivered in
        completion(delivered, detail)
      }
    }
  }

  /// Runs one extension-management operation; the bridge builds the script from fixed templates.
  func manageExtensions(
    _ operation: ExtensionManagementOperation, profileID: UUID,
    completion: @escaping @MainActor @Sendable (String?) -> Void
  ) {
    manageExtensions(
      forProfileID: profileID.uuidString, operation: operation.bridgeOperation,
      extensionID: operation.extensionID, enabled: operation.enabled
    ) { json in
      ExtensionManageDelivery.deliver(json, to: completion)
    }
  }
}
