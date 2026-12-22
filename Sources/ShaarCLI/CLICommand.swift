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

/// Mouse button accepted by `shaar click`.
public enum CLIClickButton: String, CaseIterable, Equatable, Sendable {
  case left
  case right
  case middle
}

/// Scroll directions accepted by `shaar scroll`.
public enum CLIScrollDirection: String, CaseIterable, Equatable, Sendable {
  case up
  case down
  case left
  case right
  case top
  case bottom
}

/// Target passed to `shaar scroll`: either a named direction or an element ref with snapshot gen.
public enum CLIScrollTarget: Equatable, Sendable {
  case direction(CLIScrollDirection)
  case ref(String, snapshotGen: String)
}

/// Image format accepted by `shaar screenshot`.
public enum CLIScreenshotFormat: String, CaseIterable, Equatable, Sendable {
  case png
  case jpeg
}

/// Load states accepted by `shaar open --wait-until` and `shaar wait --load-state`.
public enum CLILoadState: String, CaseIterable, Equatable, Sendable {
  case none
  case commit
  case domcontentloaded
  case load
  case networkidle
}

/// Element visibility states accepted by `shaar wait --state`.
public enum CLIWaitElementState: String, CaseIterable, Equatable, Sendable {
  case attached
  case detached
  case visible
  case hidden
}

/// Sub-actions for `shaar windows`.
public enum CLIWindowsAction: Equatable, Sendable {
  case list
  case create(url: String?, width: Int?, height: Int?)
  case focus(windowId: String)
  case close(windowId: String, force: Bool)
}

/// Source of the text value supplied to `shaar fill`.
public enum CLIFillValueSource: Equatable, Sendable {
  case inline(String)
  case stdin
  case clearOnly
}

/// Sub-actions for `shaar download`.
public enum CLIDownloadAction: Equatable, Sendable {
  case list(tabId: String?, limit: Int?)
  case get(downloadId: String)
  case wait(tabId: String, saveAs: String?)
}

/// Parsed CLI subcommand and its validated arguments.
public enum CLICommand: Equatable, Sendable {
  case help(command: String? = nil)
  case version
  case status
  case profiles
  case tabs(windowId: String?, agentOwnedOnly: Bool)
  case windows(CLIWindowsAction)
  case open(
    url: String,
    tabId: String?,
    newWindow: Bool,
    windowId: String?,
    spaceId: String?,
    background: Bool,
    waitUntil: CLILoadState?
  )
  case snapshot(
    tabId: String,
    maxBytes: Int?,
    interactiveOnly: Bool,
    includeIframes: Bool
  )
  case click(
    ref: String,
    tabId: String,
    snapshotGen: String,
    button: CLIClickButton?,
    doubleClick: Bool,
    modifiers: [String]
  )
  case fill(
    ref: String,
    tabId: String,
    snapshotGen: String,
    valueSource: CLIFillValueSource,
    append: Bool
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
  case wait(
    tabId: String,
    selector: String?,
    text: String?,
    url: String?,
    loadState: CLILoadState?,
    state: CLIWaitElementState?,
    timeout: Duration?
  )
  case upload(
    ref: String,
    tabId: String,
    snapshotGen: String,
    canonicalPaths: [String]
  )
  case screenshot(
    tabId: String,
    outPath: String?,
    fullPage: Bool,
    ref: String?,
    snapshotGen: String?,
    format: CLIScreenshotFormat?,
    quality: Int?,
    inline: Bool
  )
  case download(CLIDownloadAction)
  case close(tabId: String, force: Bool)

  /// Whether this subcommand operates on a specific browser profile and requires `--profile`.
  public var requiresProfile: Bool {
    switch self {
    case .help, .version, .status, .profiles:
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
