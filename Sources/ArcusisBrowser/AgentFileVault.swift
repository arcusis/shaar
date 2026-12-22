// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  /// A plain file, for a Shaar that has no right to the protected Keychain.
  ///
  /// Every program of the user can change it. So no permission is kept here: whoever turns AI
  /// control on or removes a stop in this file still has to ask the user.
  struct AgentFileVault: AgentControlVault {
    static let filename = "control.json"
    private static let maxBytes = 1024 * 1024

    let folder: URL
    let keepsPermissions = false

    func read() throws(AgentControlProblem) -> Data? {
      try asProblem {
        let folder = try AgentPrivateFolder(ifPresentAt: folder)
        let file = try folder?.openForReading(Self.filename, maxBytes: Self.maxBytes)
        return try file.map { try $0.readToEnd() ?? Data() }
      }
    }

    func write(_ data: Data, replacingEntry: Bool) throws(AgentControlProblem) {
      if !replacingEntry, try read() != nil { throw .refused(code: Int(EEXIST)) }
      try asProblem {
        try AgentPrivateFolder(at: folder).replace(Self.filename, with: data)
      }
    }
  }

  extension AgentFileVault: AgentEarlierControlPlace {
    func stops() throws(AgentControlProblem) -> [AgentUserStop]? {
      guard let data = try read() else { return nil }
      return try AgentControlEntry(saved: data).stops
    }

    func remove() throws(AgentControlProblem) {
      try asProblem {
        try AgentPrivateFolder(ifPresentAt: folder)?.remove(Self.filename)
      }
    }
  }
#endif
