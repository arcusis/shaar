// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import CryptoKit
import Foundation

/// Credentials stay outside preferences, inspection recordings and bug report inputs.
/// Serialize read-modify-write operations across windows sharing a profile.
actor LocalhostPersonaStore {
  static let shared = LocalhostPersonaStore(
    root: URL.applicationSupportDirectory.appending(
      path: ProductIdentity.isEnginePreviewBundle ? ProductIdentity.dataFolderName : "Shaar"))

  struct Scope: Sendable {
    let target: SiteControlTarget
    let origin: String
    let host: String

    init?(target: SiteControlTarget, isPrivate: Bool) {
      guard !isPrivate, NavigationInput.isWebURL(target.url), let origin = target.origin,
        let host = target.url.host(percentEncoded: false)?.lowercased(),
        host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1"
          || host == "::1" || host == "[::1]"
      else { return nil }
      self.target = target
      self.origin = origin
      self.host = host
    }
  }

  struct Persona: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
  }

  struct Cookie: Codable, Equatable, Sendable {
    struct Partition: Codable, Equatable, Sendable {
      let topLevelSite: String
      let hasCrossSiteAncestor: Bool
    }

    let name: String
    let value: String
    let domain: String
    let path: String
    let secure: Bool
    let httpOnly: Bool
    let sameSite: String?
    let expires: Double?
    let priority: String?
    let partitionKey: Partition?
    let partitionKeyOpaque: Bool?

    func parameters(for scope: Scope, deleting: Bool = false) throws -> [String: Any] {
      let isDomain = domain.hasPrefix(".")
      let host = scope.host.lowercased()
      guard !name.isEmpty, partitionKeyOpaque != true,
        domain == host || (isDomain && (host == domain.dropFirst() || host.hasSuffix(domain)))
      else { throw Failure.invalidSnapshot }
      var params: [String: Any] = ["url": scope.origin, "name": name, "path": path]
      // Supplying domain to setCookie would widen a host-only cookie to subdomains.
      if isDomain { params["domain"] = domain }
      if let partitionKey {
        params["partitionKey"] =
          [
            "topLevelSite": partitionKey.topLevelSite,
            "hasCrossSiteAncestor": partitionKey.hasCrossSiteAncestor,
          ] as [String: Any]
      }
      if !deleting {
        params["value"] = value
        params["secure"] = secure
        params["httpOnly"] = httpOnly
        params["sameSite"] = sameSite
        params["priority"] = priority
        if let expires, expires > 0 { params["expires"] = expires }
      }
      return params
    }
  }

  struct Storage: Codable, Equatable, Sendable {
    var local: [String: String] = [:]
    var session: [String: String] = [:]
  }

  struct Snapshot: Codable, Equatable, Sendable {
    var cookies: [Cookie] = []
    var storage = Storage()
  }

  private struct Entry: Codable {
    let persona: Persona
    let snapshot: Snapshot
  }

  private struct Document: Codable {
    let origin: String
    let profileID: UUID
    var entries: [Entry]
  }

  enum Failure: Error { case invalidSnapshot, unavailable }

  private let root: URL
  init(root: URL) { self.root = root }

  private func directory(_ profileID: UUID) -> URL {
    root.appending(
      path: "Profiles/\(profileID.uuidString)/DevPersonas", directoryHint: .isDirectory)
  }

  func fileURL(for scope: Scope) -> URL {
    let hash = SHA256.hash(data: Data(scope.origin.utf8)).map { String(format: "%02x", $0) }
      .joined()
    return directory(scope.target.profileID).appending(path: "\(hash).json")
  }

  private func read(_ scope: Scope) throws -> Document {
    let url = fileURL(for: scope)
    guard FileManager.default.fileExists(atPath: url.path) else {
      return Document(origin: scope.origin, profileID: scope.target.profileID, entries: [])
    }
    let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else {
      throw Failure.invalidSnapshot
    }
    let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
    guard document.origin == scope.origin, document.profileID == scope.target.profileID else {
      throw Failure.invalidSnapshot
    }
    return document
  }

  private func write(_ document: Document, for scope: Scope) throws {
    let url = fileURL(for: scope)
    if document.entries.isEmpty {
      try FileManager.default.removeItem(at: url)
      return
    }
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try DurableFileWriter.writeAtomically(JSONEncoder().encode(document), to: url)
  }

  func personas(in scope: Scope) throws -> [Persona] {
    try read(scope).entries.map(\.persona)
  }

  func save(_ snapshot: Snapshot, named name: String, in scope: Scope) throws -> Persona {
    var document = try read(scope)
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, !document.entries.contains(where: { $0.persona.name == name }) else {
      throw Failure.invalidSnapshot
    }
    let persona = Persona(id: UUID(), name: name)
    document.entries.append(Entry(persona: persona, snapshot: snapshot))
    try write(document, for: scope)
    return persona
  }

  func snapshot(_ persona: Persona, in scope: Scope) throws -> Snapshot {
    guard let entry = try read(scope).entries.first(where: { $0.persona == persona }) else {
      throw Failure.unavailable
    }
    return entry.snapshot
  }

  func delete(_ persona: Persona, in scope: Scope) throws {
    var document = try read(scope)
    guard let index = document.entries.firstIndex(where: { $0.persona == persona }) else { return }
    document.entries.remove(at: index)
    try write(document, for: scope)
  }

  func removeProfile(_ profileID: UUID) throws {
    let url = directory(profileID)
    if FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.removeItem(at: url)
    }
  }
}

extension LocalhostPersonaStore.Scope {
  private typealias Failure = LocalhostPersonaStore.Failure
  private typealias Cookie = LocalhostPersonaStore.Cookie

  @MainActor
  private func validate(_ developer: DeveloperPageModel, generation: Int) throws {
    guard developer.engine?.store?.isPrivate == false,
      developer.engine?.siteControlTarget == target,
      developer.target == target, developer.documentGeneration == generation, !developer.closed
    else { throw Failure.unavailable }
  }

  @MainActor
  private func cookies(_ developer: DeveloperPageModel) async throws -> [Cookie] {
    let result = try await developer.call(
      "Network.getCookies", params: ["urls": [origin, target.url.absoluteString]])
    guard let rows = result["cookies"] as? [[String: Any]] else { throw Failure.unavailable }
    return try JSONDecoder().decode(
      [Cookie].self, from: JSONSerialization.data(withJSONObject: rows))
  }

  @MainActor
  func capture(from developer: DeveloperPageModel) async throws -> LocalhostPersonaStore.Snapshot {
    let generation = developer.documentGeneration
    try validate(developer, generation: generation)
    let script = """
      location.origin === \(try literal(origin)) && JSON.stringify({
        local: {...localStorage}, session: {...sessionStorage}
      })
      """
    guard let text = try await developer.evaluate(script) as? String else {
      throw Failure.unavailable
    }
    let storage = try JSONDecoder().decode(
      LocalhostPersonaStore.Storage.self, from: Data(text.utf8))
    try validate(developer, generation: generation)
    let cookies = try await cookies(developer)
    try validate(developer, generation: generation)
    let snapshot = LocalhostPersonaStore.Snapshot(cookies: cookies, storage: storage)
    _ = try restoreScript(storage)
    for cookie in cookies { _ = try cookie.parameters(for: self) }
    return snapshot
  }

  @MainActor
  func restore(_ snapshot: LocalhostPersonaStore.Snapshot, on developer: DeveloperPageModel)
    async throws
  {
    let generation = developer.documentGeneration
    try validate(developer, generation: generation)
    let script = try restoreScript(snapshot.storage)
    let set = try snapshot.cookies.map { try $0.parameters(for: self) }
    guard
      try await developer.evaluate("location.origin === \(try literal(origin))") as? Bool == true
    else { throw Failure.unavailable }
    try validate(developer, generation: generation)
    let remove = try await cookies(developer).map { try $0.parameters(for: self, deleting: true) }
    for params in remove {
      try validate(developer, generation: generation)
      _ = try await developer.call("Network.deleteCookies", params: params)
    }
    for params in set {
      try validate(developer, generation: generation)
      let reply = try await developer.call("Network.setCookie", params: params)
      guard reply["success"] as? Bool == true else { throw Failure.unavailable }
    }
    try validate(developer, generation: generation)
    guard try await developer.evaluate(script) as? Bool == true else { throw Failure.unavailable }
    try validate(developer, generation: generation)
    guard let engine = developer.engine else { throw Failure.unavailable }
    try await engine.perform(.reload, for: target)
  }

  private func literal<T: Encodable>(_ value: T) throws -> String {
    String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
  }

  private func restoreScript(_ storage: LocalhostPersonaStore.Storage) throws -> String {
    // Parse as JSON, so keys such as __proto__ remain ordinary storage keys.
    let script = """
      location.origin === \(try literal(origin)) && (() => {
        const state = JSON.parse(\(try literal(literal(storage))));
        function replace(area, entries) {
          area.clear();
          for (const [key, value] of Object.entries(entries)) area.setItem(key, value);
        }
        replace(localStorage, state.local);
        replace(sessionStorage, state.session);
        return true;
      })()
      """
    // Leave room for the developer command envelope inside the engine's 1 MiB limit.
    guard try JSONEncoder().encode(script).count < 1024 * 1024 - 1024 else {
      throw Failure.invalidSnapshot
    }
    return script
  }
}
