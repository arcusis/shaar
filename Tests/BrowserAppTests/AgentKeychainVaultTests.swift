// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Security
  import Synchronization
  import Testing

  @testable import ArcusisBrowser

  /// No test here reaches the Keychain of the Mac.
  @Suite struct AgentKeychainVaultTests {
    /// Answers like macOS and keeps what it was asked.
    private final class Calls: Sendable {
      struct State {
        nonisolated(unsafe) var queries: [NSDictionary] = []
        nonisolated(unsafe) var contents: [NSDictionary] = []
      }
      static let real = AgentKeychainVault(
        folder: URL(fileURLWithPath: "/private/tmp/shaar-unused"))
      let state = Mutex(State())

      func vault(
        status: OSStatus = errSecSuccess, data: Data? = Data("saved".utf8),
        group: String? = "TEAM123456.com.example.browser"
      ) -> AgentKeychainVault {
        AgentKeychainVault(
          folder: URL(fileURLWithPath: "/private/tmp/shaar-unused"),
          system: .init(
            accessGroup: { group },
            copy: {
              self.keep($0)
              return (status, status == errSecSuccess ? data : nil)
            },
            add: {
              self.keep($0)
              return status
            },
            update: {
              self.keep($0, $1)
              return status
            }))
      }

      private func keep(_ query: CFDictionary, _ content: CFDictionary? = nil) {
        nonisolated(unsafe) let (query, content) = (query as NSDictionary, content as NSDictionary?)
        state.withLock {
          $0.queries.append(query)
          if let content { $0.contents.append(content) }
        }
      }
    }

    /// This test program has no right to the protected Keychain, like every copy of Shaar without a
    /// provisioning profile.
    @Test func withoutTheRightNothingIsAsked() {
      #expect(AgentKeychainVault.System.macOS.accessGroup() == nil)
      #expect(throws: AgentControlProblem.notAvailable) { try Calls.real.read() }
      let calls = Calls()
      let vault = calls.vault(group: nil)
      #expect(throws: AgentControlProblem.notAvailable) { try vault.read() }
      for replacing in [true, false] {
        #expect(throws: AgentControlProblem.notAvailable) {
          try vault.write(Data(), replacingEntry: replacing)
        }
      }
      #expect(calls.state.withLock(\.queries.count) == 0)
    }

    /// A release that lacks the right by mistake must not follow the file.
    @Test func theBuildChoosesThePlaceAndNotTheRight() throws {
      let folder = URL(fileURLWithPath: "/private/tmp/shaar-choice-\(UUID().uuidString.prefix(8))")
      defer { try? FileManager.default.removeItem(at: folder) }
      let profile = UUID()
      func open(usesProtectedKeychain: Bool) -> AgentControlStore {
        AgentControlPlaces.store(
          folder: folder, channel: .stable, usesProtectedKeychain: usesProtectedKeychain)
      }
      try open(usesProtectedKeychain: false).turnOn(in: profile)
      #expect(open(usesProtectedKeychain: false).isOn(in: profile))
      let release = open(usesProtectedKeychain: true)
      #expect(release.problem == .notAvailable)
      #expect(!release.isOn(in: profile))
      #expect(throws: AgentControlProblem.notAvailable) { try release.turnOn(in: profile) }
      // Today's releases have no provisioning profile.
      #expect(!AgentControlPlaces.usesProtectedKeychain)
      #expect(!AgentControlPlaces.store(folder: folder, channel: .stable).keepsPermissions)
    }

    @Test func onlyTheProtectedKeychainOfThisMacIsUsed() throws {
      let calls = Calls()
      let vault = calls.vault()
      #expect(try vault.read() == Data("saved".utf8))
      try vault.write(Data("new".utf8), replacingEntry: false)
      try vault.write(Data("new".utf8), replacingEntry: true)
      let (queries, contents) = calls.state.withLock { ($0.queries.count, $0.contents.count) }
      #expect(queries == 3 && contents == 1)
      calls.state.withLock { state in
        for query in state.queries {
          #expect(query[kSecClass] as? String == kSecClassGenericPassword as String)
          #expect(query[kSecAttrService] as? String == "ai-control")
          #expect(query[kSecAttrAccount] as? String == "ai-control")
          #expect(query[kSecUseDataProtectionKeychain] as? Bool == true)
          #expect(query[kSecAttrSynchronizable] as? Bool == false)
          #expect(query[kSecAttrAccessGroup] as? String == "TEAM123456.com.example.browser")
        }
        for content in [state.queries[1], state.contents[0]] {
          #expect(content[kSecValueData] as? Data == Data("new".utf8))
          #expect(
            content[kSecAttrAccessible] as? String
              == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        }
      }
    }

    @Test(arguments: [
      (errSecInteractionNotAllowed, AgentControlProblem.locked),
      (errSecMissingEntitlement, .notAvailable),
      (errSecAuthFailed, .refused(code: Int(errSecAuthFailed))),
      (errSecDuplicateItem, .refused(code: Int(errSecDuplicateItem))),
    ])
    func everyRefusalIsAProblemAndNotAnEmptyEntry(
      status: OSStatus, problem: AgentControlProblem
    ) {
      let vault = Calls().vault(status: status)
      #expect(throws: problem) { try vault.read() }
      for replacing in [true, false] {
        #expect(throws: problem) { try vault.write(Data(), replacingEntry: replacing) }
      }
    }

    @Test func nothingSavedIsNoProblem() throws {
      #expect(try Calls().vault(status: errSecItemNotFound).read() == nil)
      #expect(throws: AgentControlProblem.damaged) { try Calls().vault(data: nil).read() }
      // It was there a moment ago.
      #expect(throws: AgentControlProblem.refused(code: Int(errSecItemNotFound))) {
        try Calls().vault(status: errSecItemNotFound).write(Data(), replacingEntry: true)
      }
    }
  }
#endif
