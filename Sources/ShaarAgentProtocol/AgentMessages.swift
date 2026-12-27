// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Everything an agent can ask Shaar for. ``AgentCommand/all`` says how each is written.
public enum AgentMethod: String, Codable, CaseIterable, Sendable {
  case status, profiles
  case windowList, windowOpen, windowFocus, windowClose
  case tabList, tabOpen, tabSelect, tabMove, tabClose
  case folderCreate, folderRename, folderDelete
  case favoriteAdd, favoriteRemove, favoriteMove
  case spaceCreate, spaceChange, spaceDelete
  case goto, back, forward, reload
  case snapshot, batch, text, screenshot, wait
  case click, hover, fill, type, press, choose, scroll, drag, upload
  case eval, console, network, more
  case dialog, downloads
}

public enum AgentErrorCode: String, Codable, CaseIterable, Sendable {
  case invalidRequest, invalidArgument
  /// Shaar does not run and could not be opened, or AI control is off.
  case notRunning, switchedOff
  /// The program that asks may not connect to Shaar.
  case notAllowed
  /// The user took this tab back.
  case stoppedByUser
  case profileNotFound, windowNotFound, tabNotFound, elementNotFound, notVisible
  /// The page shows an alert, and nothing else works until it is answered.
  case dialogOpen
  case timeout, pageError, unsupported, internalError

  /// What the command line tool ends with.
  public var exitCode: Int32 {
    switch self {
    case .invalidRequest, .invalidArgument: 2
    case .notRunning, .switchedOff, .notAllowed, .stoppedByUser: 3
    case .profileNotFound, .windowNotFound, .tabNotFound, .elementNotFound, .notVisible: 4
    case .timeout: 5
    case .dialogOpen, .pageError, .unsupported, .internalError: 1
    }
  }
}

/// Why something was not done, in words an agent can act on.
public struct AgentError: Error, Codable, Equatable, Sendable {
  public let code: AgentErrorCode
  public let message: String

  public init(_ code: AgentErrorCode, _ message: String) {
    self.code = code
    self.message = message
  }
}

/// One line on the socket, from an agent to Shaar.
public struct AgentRequest: Codable, Equatable, Sendable {
  /// Absent for one-shot callers. On a shared connection each outstanding request has its own id.
  public var id: UInt64?
  public let method: AgentMethod
  public let params: [String: JSONValue]
  /// The name of the program, for the sign on the tab. Nothing is decided from it.
  public let agent: String?

  public init(_ method: AgentMethod, _ params: [String: JSONValue] = [:], agent: String? = nil) {
    self.method = method
    self.params = params
    self.agent = agent
  }

  public func text(_ name: String) -> String? { params[name]?.stringValue }
  /// One text is a list as well.
  public func texts(_ name: String) -> [String] { params[name]?.textsValue ?? [] }
  public func number(_ name: String) -> Int? { params[name]?.intValue.map(Int.init) }
  public func isSet(_ name: String) -> Bool { params[name]?.boolValue ?? false }
}

/// The answer, also one line.
public struct AgentResponse: Codable, Equatable, Sendable {
  /// Echoed for both successes and errors. Independent of the caller's JSON-RPC id.
  public var id: UInt64?
  public let result: JSONValue?
  public let error: AgentError?

  public init(_ result: JSONValue) {
    self.result = result
    error = nil
  }

  public init(_ error: AgentError) {
    result = nil
    self.error = error
  }
}

/// A control frame on a shared socket. It never invokes a browser command or expects a response.
public struct AgentCancellation: Codable, Sendable {
  public let cancel: UInt64

  public init(_ id: UInt64) { cancel = id }
}
