// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Security
  import ShaarAgentProtocol

  /// Why what is saved about AI control cannot be used now. AI control is off as long as that is
  /// so, and nothing is written.
  enum AgentControlProblem: Error, Equatable, Sendable {
    case locked
    case refused(code: Int)
    case damaged
    /// Saved by a newer Shaar.
    case newer
    /// This copy of Shaar has no right to the protected Keychain.
    case notAvailable
    /// A folder lies in the place of a file.
    case inTheWay(String)
    /// Another program holds the file that lets one copy of Shaar at a time write.
    case cannotLock(String)
  }

  /// The place that keeps `AgentControlEntry`.
  protocol AgentControlVault: Sendable {
    /// Only true if no other program can write here.
    var keepsPermissions: Bool { get }
    /// `nil` only if it is certain that nothing is saved.
    func read() throws(AgentControlProblem) -> Data?
    /// The folder of the lock that lets one copy of Shaar at a time read, change and write.
    var folder: URL { get }
    /// Fails instead of replacing an entry that the caller does not know of.
    func write(_ data: Data, replacingEntry: Bool) throws(AgentControlProblem)
  }

  /// Where the release before this one kept what the user decided.
  protocol AgentEarlierControlPlace: Sendable {
    /// `nil` if there is no file.
    func stops() throws(AgentControlProblem) -> [AgentUserStop]?
    func remove() throws(AgentControlProblem)
  }

  /// Which place is used is fixed in the build. The app does not try one after the other: a release
  /// that lacks the right to the Keychain by mistake would then follow a file that every program of
  /// the user can write, and would not know the stops in the Keychain.
  enum AgentControlPlaces {
    /// Becomes true together with the provisioning profile of the releases. Without the right AI
    /// control is off then.
    static let usesProtectedKeychain = false

    /// Of the file the Keychain only takes over the stops, once. After that nothing in the file
    /// counts any more.
    static func store(
      folder: URL, channel: AgentReleaseChannel,
      usesProtectedKeychain: Bool = Self.usesProtectedKeychain
    ) -> AgentControlStore {
      let file = AgentFileVault(folder: folder)
      guard usesProtectedKeychain else { return AgentControlStore(vault: file, channel: channel) }
      return AgentControlStore(
        vault: AgentKeychainVault(folder: folder), channel: channel, earlierPlace: file)
    }
  }

  extension AgentControlVault {
    static var lockName: String { "control.lock" }
    static var markName: String { "control.unsaved" }

    func lock(
      patience: Duration = .milliseconds(500)
    ) throws(AgentControlProblem) -> AgentFolderLock {
      do {
        return try AgentPrivateFolder(at: folder).lock(Self.lockName, patience: patience)
      } catch {
        throw .cannotLock(folder.appendingPathComponent(Self.lockName).path)
      }
    }

    func asProblem<Result>(
      _ body: () throws -> Result
    ) throws(AgentControlProblem) -> Result {
      do {
        return try body()
      } catch AgentPrivateFolderError.unsafeFile {
        throw .damaged
      } catch AgentPrivateFolderError.folderInTheWay(let name) {
        throw .inTheWay(folder.appendingPathComponent(name).path)
      } catch AgentPrivateFolderError.failed(let code) {
        throw .refused(code: Int(code))
      } catch {
        throw .refused(code: Int(EIO))
      }
    }
  }

  /// A file that says that the user decided something that could not be saved. It lies beside the
  /// entry, because writing the entry is what failed.
  extension AgentControlVault {
    /// Also if that cannot be found out.
    var hasMark: Bool {
      do {
        let folder = try AgentPrivateFolder(ifPresentAt: folder)
        return try folder?.openForReading(Self.markName, maxBytes: 0) != nil
      } catch {
        return true
      }
    }

    func mark() {
      _ = try? AgentPrivateFolder(at: folder).openForAppending(Self.markName, maxBytes: 0)
    }

    func removeMark() throws(AgentControlProblem) {
      try asProblem {
        try AgentPrivateFolder(ifPresentAt: folder)?.remove(Self.markName)
      }
    }
  }

  /// One entry in the protected Keychain of macOS ("data protection keychain").
  ///
  /// Only an app with our team and our identifier gets to it, and macOS never asks the user about
  /// it. The older Keychain can do both, so it is not used in its place. A copy of Shaar has the
  /// right only with a provisioning profile: Apple, TN3137 "On Mac keychain APIs and
  /// implementations" and TN3125 "Inside Code Signing: Provisioning Profiles".
  struct AgentKeychainVault: AgentControlVault {
    /// The calls to macOS, so that tests do not touch the Keychain.
    struct System: Sendable {
      var accessGroup: @Sendable () -> String?
      var copy: @Sendable (CFDictionary) -> (OSStatus, Data?)
      var add: @Sendable (CFDictionary) -> OSStatus
      var update: @Sendable (CFDictionary, CFDictionary) -> OSStatus
    }

    let folder: URL
    let keepsPermissions = true
    var system = System.macOS

    func read() throws(AgentControlProblem) -> Data? {
      var query = try entry()
      query[kSecReturnData] = true
      query[kSecMatchLimit] = kSecMatchLimitOne
      let (status, data) = system.copy(query as CFDictionary)
      if status == errSecItemNotFound { return nil }
      try Self.check(status)
      guard let data else { throw .damaged }
      return data
    }

    func write(_ data: Data, replacingEntry: Bool) throws(AgentControlProblem) {
      let query = try entry()
      let content: [CFString: Any] = [
        kSecValueData: data,
        // Not in a backup for another Mac, and not readable while this one is locked.
        kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      ]
      if replacingEntry {
        try Self.check(system.update(query as CFDictionary, content as CFDictionary))
      } else {
        try Self.check(system.add(query.merging(content) { $1 } as CFDictionary))
      }
    }

    private func entry() throws(AgentControlProblem) -> [CFString: Any] {
      guard let group = system.accessGroup() else { throw .notAvailable }
      return [
        kSecClass: kSecClassGenericPassword,
        kSecUseDataProtectionKeychain: true,
        kSecAttrAccessGroup: group,
        kSecAttrService: "ai-control",
        kSecAttrAccount: "ai-control",
        kSecAttrSynchronizable: false,
      ]
    }

    private static func check(_ status: OSStatus) throws(AgentControlProblem) {
      switch status {
      case errSecSuccess: return
      case errSecInteractionNotAllowed: throw .locked
      case errSecMissingEntitlement: throw .notAvailable
      default: throw .refused(code: Int(status))
      }
    }
  }

  extension AgentKeychainVault.System {
    static let macOS = Self(
      accessGroup: {
        // The group of this app alone. Without a name macOS would take the first group in the
        // signature, which other parts can share.
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        return SecTaskCopyValueForEntitlement(
          task, "com.apple.application-identifier" as CFString, nil) as? String
      },
      copy: { query in
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query, &result)
        return (status, result as? Data)
      },
      add: { SecItemAdd($0, nil) },
      update: { SecItemUpdate($0, $1) })
  }
#endif
