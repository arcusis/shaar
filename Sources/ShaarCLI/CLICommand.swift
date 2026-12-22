// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ShaarAgentProtocol

/// Global CLI options parsed from command-line flags and environment fallbacks.
public struct CLIGlobalOptions: Equatable, Sendable {
  public let profileSelector: String?
  public let timeout: Duration?
  public let socketPath: String?
  public let channel: AgentReleaseChannel
  public let jsonOutput: Bool
  public let pretty: Bool
  public let noPrompt: Bool
  public let verbose: Bool

  public init(
    profileSelector: String? = nil,
    timeout: Duration? = nil,
    socketPath: String? = nil,
    channel: AgentReleaseChannel = .stable,
    jsonOutput: Bool = true,
    pretty: Bool = false,
    noPrompt: Bool = false,
    verbose: Bool = false
  ) {
    self.profileSelector = profileSelector
    self.timeout = timeout
    self.socketPath = socketPath
    self.channel = channel
    self.jsonOutput = jsonOutput
    self.pretty = pretty
    self.noPrompt = noPrompt
    self.verbose = verbose
  }
}

/// Scroll directions accepted by `shaar scroll`.
public enum CLIScrollDirection: String, CaseIterable, Equatable, Sendable {
  case up
  case down
  case left
  case right
}

/// Target passed to `shaar scroll`: either a named direction or an element ref with snapshot gen.
public enum CLIScrollTarget: Equatable, Sendable {
  case direction(CLIScrollDirection)
  case ref(String, snapshotGen: String)
}

/// Sub-actions for `shaar windows`.
public enum CLIWindowsAction: Equatable, Sendable {
  case list
  case create(url: String?)
  case focus(windowId: String)
  case close(windowId: String)
}

/// Source of the text value supplied to `shaar fill`.
public enum CLIFillValueSource: Equatable, Sendable {
  case inline(String)
  case stdin
}

/// Sub-actions for `shaar download`.
public enum CLIDownloadAction: Equatable, Sendable {
  case list(limit: Int?)
  case get(downloadId: String, saveAs: String?)
  case wait(saveAs: String?)
}

/// What `shaar wait` waits for. Shaar looks at one condition at a time.
public enum CLIWaitCondition: Equatable, Sendable {
  case selector(String)
  case text(String)
  case url(String)
  case pageLoaded
}

/// Parsed CLI subcommand and its validated arguments.
public enum CLICommand: Equatable, Sendable {
  case help(command: String? = nil)
  case version
  case status
  case profiles
  case tabs(windowId: String?, agentOwnedOnly: Bool)
  case windows(CLIWindowsAction)
  case open(url: String, tabId: String?, newTab: Bool)
  case snapshot(tabId: String, maxBytes: Int?, includeIframes: Bool)
  case click(ref: String, tabId: String, snapshotGen: String)
  case fill(
    ref: String,
    tabId: String,
    snapshotGen: String,
    valueSource: CLIFillValueSource
  )
  case press(
    key: String,
    tabId: String,
    modifiers: [String],
    ref: String?,
    snapshotGen: String?
  )
  case scroll(
    target: CLIScrollTarget,
    tabId: String,
    amountPx: Int?
  )
  case wait(tabId: String, condition: CLIWaitCondition, timeout: Duration?)
  case upload(
    ref: String,
    tabId: String,
    snapshotGen: String,
    canonicalPaths: [String]
  )
  case screenshot(tabId: String, outPath: String?, fullPage: Bool)
  case download(CLIDownloadAction)
  case close(tabId: String, force: Bool)
  case mcp(readOnly: Bool)

  /// Whether this subcommand operates on a specific browser profile and requires `--profile`.
  public var requiresProfile: Bool {
    switch self {
    case .help, .version, .status, .profiles, .mcp:
      return false
    case .tabs, .windows, .open, .snapshot, .click, .fill, .press, .scroll, .wait, .upload,
      .screenshot, .download, .close:
      return true
    }
  }
}

/// Complete parsed command-line invocation combining global options and subcommand.
public struct CLIParsedInvocation: Equatable, Sendable {
  public let global: CLIGlobalOptions
  public let command: CLICommand

  public init(global: CLIGlobalOptions, command: CLICommand) {
    self.global = global
    self.command = command
  }
}

/// Error produced during CLI argument parsing or local input validation.
public struct CLIArgumentError: Error, Equatable, Sendable {
  public let code: AgentErrorCode
  public let message: String
  public let hint: String?

  public init(code: AgentErrorCode, message: String, hint: String? = nil) {
    self.code = code
    self.message = message
    self.hint = hint
  }

  public var exitCode: AgentExitCode {
    code.exitCode
  }
}
