// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol

/// Pure, zero-dependency parser for the `shaar` CLI and RPC request builder.
public struct CLIArgumentParser: Sendable {
  /// Sanity upper bounds for positive integer and string CLI flags.
  public static let maxSnapshotBytesLimit: Int = AgentProtocolConstants.maxFrameBytes
  public static let maxScrollAmountLimit: Int = 100_000
  public static let maxDownloadsListLimit: Int = 1_000
  /// Maximum UTF-8 byte length accepted for `fill` values (1 MiB, matching protocol
  /// `AgentParameterLimits.maxFillValueUTF8Bytes` and `ShaarCLIRunner.maxStdinBytes`).
  public static let maxFillValueUTF8Bytes: Int = 1_048_576
  /// Maximum UTF-8 byte lengths accepted for `wait` condition arguments.
  public static let maxWaitSelectorUTF8Bytes: Int = 4_096
  public static let maxWaitTextUTF8Bytes: Int = 4_096
  public static let maxWaitURLUTF8Bytes: Int = AgentURLPolicy.maxURLLength

  private let environment: [String: String]
  private let pathCanonicalizer: @Sendable (String) throws -> String

  private static let nonCommandModifiers: Set<String> = [
    "shift", "control", "ctrl", "alt", "option",
  ]
  private static let commandModifiers: Set<String> = ["meta", "command", "cmd"]

  private static func isC0OrC1Control(_ value: UInt32) -> Bool {
    value <= 0x1F || value == 0x7F || (0x80...0x9F).contains(value)
  }

  private static func isBiDiControl(_ value: UInt32) -> Bool {
    value == 0x061C
      || (0x200E...0x200F).contains(value)
      || (0x202A...0x202E).contains(value)
      || (0x2066...0x2069).contains(value)
  }

  private static func containsDisallowedControlOrBiDiScalar(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
      let v = scalar.value
      return isC0OrC1Control(v) || isBiDiControl(v) || v == 0x2028 || v == 0x2029
    }
  }

  private static func containsDisallowedCommandKey(_ rawKey: String) -> Bool {
    AgentParameterValidation.containsForbiddenCommandModifier(key: rawKey)
  }

  private enum ScannerControlFlow: Error {
    case helpRequested
  }

  public init(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    pathCanonicalizer: @escaping @Sendable (String) throws -> String = {
      try CLIPathCanonicalizer.canonicalizeUploadPath($0)
    }
  ) {
    self.environment = environment
    self.pathCanonicalizer = pathCanonicalizer
  }

  /// Human-readable usage summary printed for `--help` / `-h`.
  public static let usageText: String = """
    Usage: shaar [global-flags] <command> [command-flags] [args...]

    Global flags:
      --profile <selector>        Target browser profile (env: SHAAR_PROFILE)
      --timeout <duration>        Command timeout, e.g. 500ms, 5s, 2m (env: SHAAR_TIMEOUT)
      --socket <path>             Explicit Unix socket path (env: SHAAR_SOCKET)
      --channel <stable|preview>  Release channel (env: SHAAR_CHANNEL)
      --json                      Emit JSON output (default)
      --pretty                    Pretty-print JSON output
      --no-prompt                 Fail instead of presenting an interactive approval sheet
      --verbose                   Write diagnostic messages to stderr
      --version                   Print CLI version metadata as JSON (supports --pretty)
      -h, --help                  Show this help text (or run 'shaar help <command>')

    Exit codes:
      0  Done
      1  Internal error, or the output could not be written
      2  Wrong command or option
      3  Not allowed by the user
      4  Profile, window, tab or element not found
      5  Time ran out
      6  Refused by a safety rule
      7  Shaar is not running or could not be verified

    Commands:
      help [<command>]
          Show this help text, or the help of one command
      status
          Show Shaar host metadata (no --profile required)
      profiles
          List enabled profiles (no --profile required)
      tabs [--window <id>] [--agent-owned]
          List tabs in a profile (requires --profile)
      windows [list]
      windows create [--url <url>]
      windows focus --window <id>
      windows close --window <id>
          Inspect or control windows (requires --profile)
      open <url> [--tab <id> | --new-tab]
          Open a URL in a tab (requires --profile)
      snapshot --tab <id> [--max-bytes <n>] [--include-iframes]
          Capture an accessibility snapshot of a tab (requires --profile)
      click <ref> --tab <id> --snapshot-gen <gen>
          Click an element reference (requires --profile)
      fill <ref> [<value> | --value-stdin] --tab <id> --snapshot-gen <gen>
          Fill an input (requires --profile; sensitive inputs like passwords are refused;
          --value-stdin reads raw stdin preserving trailing newlines, prefer printf '%s')
      press <key> --tab <id> [--modifiers <shift,control,ctrl,alt,option>]
            [--ref <ref> --snapshot-gen <gen>]
          Press a keyboard key (requires --profile; Command/Meta chords are not supported)
      scroll <up|down|left|right|@ref> --tab <id> [--amount <px>] [--snapshot-gen <gen>]
          Scroll a direction or to an @ref (--snapshot-gen required for @ref; requires --profile)
      wait --tab <id>
           (--selector <css> | --text <text> | --url <pattern> | --load-state complete)
          Wait for one condition, at most 2 minutes (requires --profile)
      upload <ref> <path...> --tab <id> --snapshot-gen <gen>
          Attach local files to a file input (requires --profile)
      screenshot --tab <id> [--out <path>] [--full-page]
          Capture a screenshot of a tab (requires --profile)
      download --list [--limit <n>]
      download --id <id> [--save-as <path>]
      download --wait [--save-as <path>]
          List, inspect, or wait for downloads (requires --profile)
      close --tab <id> [--force]
          Close a tab (requires --profile)
      mcp [--read-only]
          Serve an AI program that speaks the Model Context Protocol (MCP)
    """

  /// Returns subcommand-specific usage text for `shaar <command> --help`, or global `usageText`
  /// when `command` is `nil` or unrecognized.
  public static func usageText(for command: String?) -> String {
    guard let command else {
      return usageText
    }
    switch command {
    case "status":
      return """
        Usage: shaar [global-flags] status

        Show Shaar host availability and protocol metadata. Does not require --profile.

        Global flags: --socket, --channel, --timeout, --json, --pretty, --verbose
        """
    case "profiles":
      return """
        Usage: shaar [global-flags] profiles

        List profiles with AI Agent Control enabled. Does not require --profile.

        Global flags: --socket, --channel, --timeout, --json, --pretty, --verbose
        """
    case "tabs":
      return """
        Usage: shaar tabs --profile <selector> [--window <id>] [--agent-owned]

        List open tabs in the selected profile.

        Flags:
          --window <id>               Filter tabs to a specific window ID
          --agent-owned               Return only tabs opened by AI agent control
        """
    case "windows":
      return """
        Usage:
          shaar windows [list] --profile <selector>
          shaar windows create --profile <selector> [--url <url>]
          shaar windows focus --profile <selector> --window <id>
          shaar windows close --profile <selector> --window <id>

        Inspect or control browser windows in the selected profile.

        Flags:
          --url <url>                 Initial URL for 'windows create'
          --window <id>               Target window ID (required for 'focus' and 'close')
        """
    case "open":
      return """
        Usage: shaar open <url> --profile <selector> [--tab <id> | --new-tab]

        Open or navigate to a URL in the selected profile.

        Flags:
          --tab <id>                  Navigate an existing tab (not together with --new-tab)
          --new-tab                   Open in a new tab
        """
    case "snapshot":
      return """
        Usage: shaar snapshot --profile <selector> --tab <id> [--max-bytes <n>]
               [--include-iframes]

        Capture an accessibility snapshot and element references for a tab.

        Flags:
          --tab <id>                  Target tab ID (required)
          --max-bytes <n>             Maximum snapshot payload size in bytes
          --include-iframes           Also read frames in the page. Frames of other sites are read as
                                      well, and those sites count as read
        """
    case "click":
      return """
        Usage: shaar click <ref> --profile <selector> --tab <id> --snapshot-gen <gen>

        Click a verified element reference from a snapshot.

        Flags:
          --tab <id>                  Target tab ID (required)
          --snapshot-gen <gen>        Snapshot generation for <ref> (required)
        """
    case "fill":
      return """
        Usage: shaar fill <ref> [<value> | --value-stdin] --profile <selector>
               --tab <id> --snapshot-gen <gen>

        Replace the text of an editable element reference. The value '' empties the field.
        Sensitive inputs (such as passwords or payment fields) are refused by Shaar.
        A value on the command line can be seen by other programs while the command runs. Use
        --value-stdin for a text that nobody else should see.

        Flags:
          --tab <id>                  Target tab ID (required)
          --snapshot-gen <gen>        Snapshot generation for <ref> (required)
          --value-stdin               Read value from raw stdin (optional '-' placeholder); preserves
                                      trailing newlines, so prefer printf '%s' over echo
        """
    case "press":
      return """
        Usage: shaar press <key> --profile <selector> --tab <id>
               [--modifiers <shift,control,ctrl,alt,option>] [--ref <ref> --snapshot-gen <gen>]

        Press a keyboard key in a tab. Command/Meta keys and chords are not supported.

        Flags:
          --tab <id>                  Target tab ID (required)
          --modifiers <list>          Comma-separated modifiers: shift, control, ctrl, alt, option
          --ref <ref>                 Optional target element reference (requires --snapshot-gen)
          --snapshot-gen <gen>        Snapshot generation for --ref (requires --ref)
        """
    case "scroll":
      return """
        Usage: shaar scroll <up|down|left|right|@ref> --profile <selector> --tab <id>
               [--amount <px>] [--snapshot-gen <gen>]

        Scroll by direction or bring an @ref element into view.

        Flags:
          --tab <id>                  Target tab ID (required)
          --amount <px>               Scroll distance in pixels
          --snapshot-gen <gen>        Snapshot generation (required when target is an @ref)
        """
    case "wait":
      return """
        Usage: shaar wait --profile <selector> --tab <id>
               (--selector <css> | --text <text> | --url <pattern> | --load-state complete)

        Wait for exactly one condition. --timeout may be at most 2 minutes.

        Flags:
          --tab <id>                  Target tab ID (required)
          --selector <css>            CSS selector to wait for
          --text <text>               Page text substring to wait for
          --url <pattern>             URL pattern to wait for
          --load-state complete       Wait until the page is loaded
        """
    case "upload":
      return """
        Usage: shaar upload <ref> <path...> --profile <selector> --tab <id> --snapshot-gen <gen>

        Attach one or more local regular files to a file input element.
        Refused are hidden files and folders, keys and passwords, the data of apps (Library), system
        folders, links, and files that have more than one name.

        Flags:
          --tab <id>                  Target tab ID (required)
          --snapshot-gen <gen>        Snapshot generation for <ref> (required)
        """
    case "screenshot":
      return """
        Usage: shaar screenshot --profile <selector> --tab <id> [--out <path>] [--full-page]

        Capture a screenshot of a tab as PNG. Without --out the image is in the JSON, as base64.

        Flags:
          --tab <id>                  Target tab ID (required)
          --out <path>                Write image locally to a new private file (mode 0600)
          --full-page                 Capture the full scrollable page
        """
    case "download":
      return """
        Usage:
          shaar download --profile <selector> --list [--limit <n>]
          shaar download --profile <selector> --id <id> [--save-as <path>]
          shaar download --profile <selector> --wait [--save-as <path>]

        List, inspect, or wait for browser downloads (choose exactly one mode).

        Flags:
          --list                      List downloads in the selected profile
          --id <id>                   Inspect a specific download ID
          --wait                      Wait for a download to finish, at most 2 minutes
          --limit <n>                 Maximum items returned by --list
          --save-as <path>            Save the file to a new path, for --id and --wait
        """
    case "close":
      return """
        Usage: shaar close --profile <selector> --tab <id> [--force]

        Close a tab in the selected profile.

        Flags:
          --tab <id>                  Target tab ID (required)
          --force                     Ask the user to close a tab that is not from an agent
        """
    case "mcp":
      return """
        Usage: shaar mcp [--profile <selector>] [--read-only]

        Serve an AI program that speaks the Model Context Protocol (MCP), over standard input and
        output, until it closes standard input. The program starts this command itself.

        Flags:
          --profile <selector>        The only profile the program may use. Without it, the program
                                      names one in every call (env: SHAAR_PROFILE)
          --read-only                 Offer only tools that change nothing

        Global flags: --socket, --channel, --verbose
        """
    default:
      return usageText
    }
  }

  /// Parses raw CLI arguments (excluding `argv[0]`) into a validated invocation.
  public func parse(_ arguments: [String]) throws -> CLIParsedInvocation {
    if arguments.isEmpty {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Missing command.",
        hint: "Run 'shaar --help' to list available commands.")
    }

    var globalBuilder = GlobalOptionBuilder(environment: environment)
    var index = 0
    var subcommandName: String?
    var sawEndOfOptionsBeforeCommand = false

    // Consume global flags appearing before the subcommand.
    while index < arguments.count {
      let token = arguments[index]
      if token == "--help" || token == "-h" {
        return CLIParsedInvocation(
          global: globalBuilder.buildLenient(), command: .help(command: nil))
      }
      let topFlagName = flagName(of: token)
      if topFlagName == "--help" || topFlagName == "-h" {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag '\(topFlagName)' does not accept a value.")
      }
      if token == "--version" {
        return try parseVersionTail(Array(arguments[(index + 1)...]), global: &globalBuilder)
      }
      if topFlagName == "--version" {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag '--version' does not accept a value.")
      }
      if token == "--" {
        sawEndOfOptionsBeforeCommand = true
        index += 1
        if index < arguments.count {
          subcommandName = arguments[index]
          index += 1
        }
        break
      }
      if token.hasPrefix("-") {
        let consumed = try globalBuilder.consumeFlag(at: index, in: arguments)
        if consumed > 0 {
          index += consumed
          continue
        }
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Unknown global flag '\(flagName(of: token))'.",
          hint: "Run 'shaar --help' to inspect supported flags.")
      }
      subcommandName = token
      index += 1
      break
    }

    if subcommandName == "help", !sawEndOfOptionsBeforeCommand {
      let topic = index < arguments.count ? arguments[index] : nil
      return CLIParsedInvocation(
        global: globalBuilder.buildLenient(), command: .help(command: topic))
    }

    guard let commandName = subcommandName else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Missing command.",
        hint: "Run 'shaar --help' to list available commands.")
    }

    let remaining = Array(arguments[index...])

    let command: CLICommand
    do {
      switch commandName {
      case "status":
        command = try parseStatus(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "profiles":
        command = try parseProfiles(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "tabs":
        command = try parseTabs(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "windows":
        command = try parseWindows(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "open":
        command = try parseOpen(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "snapshot":
        command = try parseSnapshot(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "click":
        command = try parseClick(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "fill":
        command = try parseFill(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "press":
        command = try parsePress(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "scroll":
        command = try parseScroll(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "wait":
        command = try parseWait(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "upload":
        command = try parseUpload(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "screenshot":
        command = try parseScreenshot(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "download":
        command = try parseDownload(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "close":
        command = try parseClose(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "mcp":
        command = try parseMCP(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      default:
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Unknown command '\(Self.shown(commandName))'.",
          hint: "Run 'shaar --help' to list available commands.")
      }
    } catch ScannerControlFlow.helpRequested {
      return CLIParsedInvocation(
        global: globalBuilder.buildLenient(), command: .help(command: commandName))
    }

    let global = try globalBuilder.build()
    if command.requiresProfile {
      guard let profile = global.profileSelector,
        !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        throw CLIArgumentError(
          code: .profileRequired,
          message: "Command '\(commandName)' requires a profile selector.",
          hint: "Pass --profile <selector> or set SHAAR_PROFILE.")
      }
    }

    return CLIParsedInvocation(global: global, command: command)
  }

  private func parseVersionTail(
    _ tail: [String], global: inout GlobalOptionBuilder
  ) throws -> CLIParsedInvocation {
    for token in tail {
      if token == "--help" || token == "-h" {
        return CLIParsedInvocation(global: global.buildLenient(), command: .help(command: nil))
      }
      let (name, inlineValue) = splitFlagToken(token)
      switch name {
      case "--help", "-h":
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag '\(name)' does not accept a value.")
      case "--pretty":
        if inlineValue != nil {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Flag '--pretty' does not accept a value.")
        }
        global.pretty = true
      case "--json":
        if inlineValue != nil {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Flag '--json' does not accept a value.")
        }
        global.jsonOutput = true
      case "--verbose":
        if inlineValue != nil {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Flag '--verbose' does not accept a value.")
        }
        global.verbose = true
      default:
        if token.hasPrefix("-") {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Flag '\(name)' is not valid with '--version'.",
            hint: "Supported flags with '--version': --json, --pretty, --verbose.")
        }
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Unexpected argument '\(Self.shown(token))' for '--version'.")
      }
    }
    return CLIParsedInvocation(global: global.buildLenient(), command: .version)
  }

  /// Maps a parsed CLI invocation (excluding `.help`, `.version` and `.mcp`) to an `AgentRPCRequest`.
  public static func buildRPCRequest(
    from invocation: CLIParsedInvocation,
    id: JSONRPCID = .int(1),
    stdinValue: String? = nil,
    clientHint: String? = "shaar-cli"
  ) throws -> AgentRPCRequest {
    var params: [String: JSONValue] = [:]
    if invocation.global.noPrompt {
      params["noPrompt"] = .bool(true)
    }

    let method: AgentMethod
    switch invocation.command {
    case .help, .version, .mcp:
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Local CLI mode does not map to a single RPC request.")

    case .status:
      method = .status

    case .profiles:
      method = .profiles

    case .tabs(let windowId, let agentOwnedOnly):
      method = .tabs
      if let windowId { params["windowId"] = .string(windowId) }
      if agentOwnedOnly { params["agentOwnedOnly"] = .bool(true) }

    case .windows(let action):
      switch action {
      case .list:
        method = .windowsList
      case .create(let url):
        method = .windowsCreate
        if let url { params["url"] = .string(url) }
      case .focus(let windowId):
        method = .windowsFocus
        params["windowId"] = .string(windowId)
      case .close(let windowId):
        method = .windowsClose
        params["windowId"] = .string(windowId)
      }

    case .open(let url, let tabId, let newTab):
      method = .open
      params["url"] = .string(url)
      if let tabId { params["tabId"] = .string(tabId) }
      if newTab { params["newTab"] = .bool(true) }

    case .snapshot(let tabId, let maxBytes, let includeIframes):
      method = .snapshot
      params["tabId"] = .string(tabId)
      if let maxBytes { params["maxBytes"] = .int(Int64(maxBytes)) }
      if includeIframes { params["includeIframes"] = .bool(true) }

    case .click(let ref, let tabId, let snapshotGen):
      method = .click
      params["ref"] = .string(ref)
      params["tabId"] = .string(tabId)
      params["snapshotGen"] = .string(snapshotGen)

    case .fill(let ref, let tabId, let snapshotGen, let valueSource):
      method = .fill
      params["ref"] = .string(ref)
      params["tabId"] = .string(tabId)
      params["snapshotGen"] = .string(snapshotGen)
      switch valueSource {
      case .inline(let value):
        try Self.validateFillValue(value)
        params["value"] = .string(value)
      case .stdin:
        guard let stdinValue else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Expected fill value from stdin when --value-stdin is set.")
        }
        try Self.validateFillValue(stdinValue)
        params["value"] = .string(stdinValue)
      }

    case .press(let key, let tabId, let modifiers, let ref, let snapshotGen):
      method = .press
      params["key"] = .string(key)
      params["tabId"] = .string(tabId)
      if !modifiers.isEmpty {
        params["modifiers"] = .array(modifiers.map(JSONValue.string))
      }
      if let ref { params["ref"] = .string(ref) }
      if let snapshotGen { params["snapshotGen"] = .string(snapshotGen) }

    case .scroll(let target, let tabId, let amountPx):
      method = .scroll
      params["tabId"] = .string(tabId)
      switch target {
      case .direction(let direction):
        params["direction"] = .string(direction.rawValue)
      case .ref(let ref, let snapshotGen):
        params["ref"] = .string(ref)
        params["snapshotGen"] = .string(snapshotGen)
      }
      if let amountPx { params["amountPx"] = .int(Int64(amountPx)) }

    case .wait(let tabId, let condition, let timeout):
      method = .wait
      params["tabId"] = .string(tabId)
      switch condition {
      case .selector(let selector): params["selector"] = .string(selector)
      case .text(let text): params["text"] = .string(text)
      case .url(let url): params["url"] = .string(url)
      case .pageLoaded: params["loadState"] = .string("complete")
      }
      params["timeoutMs"] = try waitingTime(timeout ?? invocation.global.timeout)

    case .upload(let ref, let tabId, let snapshotGen, let canonicalPaths):
      method = .upload
      params["ref"] = .string(ref)
      params["tabId"] = .string(tabId)
      params["snapshotGen"] = .string(snapshotGen)
      params["paths"] = .array(canonicalPaths.map(JSONValue.string))

    case .screenshot(let tabId, _, let fullPage):
      // The tool itself writes the file for `--out`. The path is never sent to Shaar.
      method = .screenshot
      params["tabId"] = .string(tabId)
      if fullPage { params["fullPage"] = .bool(true) }

    case .download(let action):
      switch action {
      case .list(let limit):
        method = .downloadsList
        if let limit { params["limit"] = .int(Int64(limit)) }
      case .get(let downloadId, let saveAs):
        method = .downloadGet
        params["downloadId"] = .string(downloadId)
        params["saveAs"] = saveAs.map { .string(fullPath($0)) }
      case .wait(let saveAs):
        method = .downloadWait
        params["saveAs"] = saveAs.map { .string(fullPath($0)) }
        params["timeoutMs"] = try waitingTime(invocation.global.timeout)
      }

    case .close(let tabId, let force):
      method = .closeTab
      params["tabId"] = .string(tabId)
      if force { params["force"] = .bool(true) }
    }

    let profileSelector: String?
    if method.requiresProfile {
      guard let profile = invocation.global.profileSelector,
        !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        throw CLIArgumentError(
          code: .profileRequired,
          message: "Method '\(method.rawValue)' requires a profile selector.",
          hint: "Pass --profile <selector> or set SHAAR_PROFILE.")
      }
      profileSelector = profile
    } else {
      profileSelector = nil
    }

    return AgentRPCRequest(
      schemaVersion: AgentProtocolConstants.schemaVersion,
      id: id,
      method: method,
      profileSelector: profileSelector,
      params: params,
      clientHint: clientHint)
  }

  private static func fullPath(_ path: String) -> String {
    guard !path.hasPrefix("/") else { return path }
    let folder = FileManager.default.currentDirectoryPath as NSString
    return (folder.appendingPathComponent(path) as NSString).standardizingPath
  }

  private static func waitingTime(_ time: Duration?) throws -> JSONValue? {
    guard let time else { return nil }
    let milliseconds = CLIDurationParser.milliseconds(of: time)
    guard milliseconds <= AgentMethod.longestWaitMilliseconds else {
      throw CLIArgumentError(
        code: .invalidArgument, message: "Shaar waits at most 2 minutes.",
        hint: "Pass --timeout 2m or less.")
    }
    return .int(milliseconds)
  }

  // MARK: - Subcommand Parsers

  private func parseStatus(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args, boolFlags: [], valueFlags: [], global: &global, initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "status")
    return .status
  }

  private func parseProfiles(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args, boolFlags: [], valueFlags: [], global: &global, initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "profiles")
    return .profiles
  }

  private func parseTabs(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--agent-owned"],
      valueFlags: ["--window"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "tabs")
    return .tabs(
      windowId: try nonEmptyOptional(parsed.value(for: "--window"), flag: "--window"),
      agentOwnedOnly: parsed.hasFlag("--agent-owned"))
  }

  private func parseWindows(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: [],
      valueFlags: ["--url", "--window"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    if parsed.positionals.count > 1 {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Unexpected argument '\(Self.shown(parsed.positionals[1]))' for 'windows'.")
    }

    let actionName = parsed.positionals.first ?? "list"
    switch actionName {
    case "list":
      try rejectUnusedFlags(parsed, disallowed: ["--url", "--window"], context: "windows list")
      return .windows(.list)

    case "create":
      try rejectUnusedFlags(parsed, disallowed: ["--window"], context: "windows create")
      return .windows(.create(url: try nonEmptyOptional(parsed.value(for: "--url"), flag: "--url")))

    case "focus":
      try rejectUnusedFlags(parsed, disallowed: ["--url"], context: "windows focus")
      let windowId = try requireNonEmptyValue(
        parsed.value(for: "--window"), flag: "--window", command: "windows focus")
      return .windows(.focus(windowId: windowId))

    case "close":
      try rejectUnusedFlags(parsed, disallowed: ["--url"], context: "windows close")
      let windowId = try requireNonEmptyValue(
        parsed.value(for: "--window"), flag: "--window", command: "windows close")
      return .windows(.close(windowId: windowId))

    default:
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Unknown windows action '\(Self.shown(actionName))'.",
        hint: "Expected one of: list, create, focus, close.")
    }
  }

  private func parseOpen(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--new-tab"],
      valueFlags: ["--tab"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    guard parsed.positionals.count == 1 else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: parsed.positionals.isEmpty
          ? "Command 'open' requires a <url> argument."
          : "Unexpected argument '\(Self.shown(parsed.positionals[1]))' for 'open'.")
    }

    let url = parsed.positionals[0]
    guard !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !url.utf8.contains(0) else {
      throw CLIArgumentError(code: .invalidArgument, message: "URL argument must not be empty.")
    }

    let tabId = try nonEmptyOptional(parsed.value(for: "--tab"), flag: "--tab")
    let newTab = parsed.hasFlag("--new-tab")
    if tabId != nil && newTab {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flags --tab and --new-tab are mutually exclusive.")
    }
    return .open(url: url, tabId: tabId, newTab: newTab)
  }

  private func parseSnapshot(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--include-iframes"],
      valueFlags: ["--tab", "--max-bytes"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "snapshot")
    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "snapshot")
    let maxBytes = try parsePositiveInt(
      parsed.value(for: "--max-bytes"),
      flag: "--max-bytes",
      maxValue: Self.maxSnapshotBytesLimit)
    return .snapshot(
      tabId: tabId,
      maxBytes: maxBytes,
      includeIframes: parsed.hasFlag("--include-iframes"))
  }

  private func parseClick(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: [],
      valueFlags: ["--tab", "--snapshot-gen"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    guard parsed.positionals.count == 1 else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: parsed.positionals.isEmpty
          ? "Command 'click' requires a <ref> argument."
          : "Unexpected argument '\(Self.shown(parsed.positionals[1]))' for 'click'.")
    }

    let ref = try requireNonEmptyRef(parsed.positionals[0], command: "click")
    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "click")
    let snapshotGen = try requireNonEmptyValue(
      parsed.value(for: "--snapshot-gen"), flag: "--snapshot-gen", command: "click")

    return .click(ref: ref, tabId: tabId, snapshotGen: snapshotGen)
  }

  private func parseFill(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--value-stdin"],
      valueFlags: ["--tab", "--snapshot-gen"],
      global: &global,
      initialEndOfOptions: endOfOptions,
      // What looks like a flag may be a password that starts with a dash.
      unknownFlag: { _ in
        CLIArgumentError(
          code: .invalidArgument,
          message: "Unknown flag for 'fill'.",
          hint: "Put '--' before a value that starts with '-', or use --value-stdin.")
      })
    guard !parsed.positionals.isEmpty else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command 'fill' requires a <ref> argument.")
    }
    if parsed.positionals.count > 2 {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command 'fill' takes one value.",
        hint: "Put a value with spaces in quotes.")
    }

    let ref = try requireNonEmptyRef(parsed.positionals[0], command: "fill")
    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "fill")
    let snapshotGen = try requireNonEmptyValue(
      parsed.value(for: "--snapshot-gen"), flag: "--snapshot-gen", command: "fill")

    let useStdin = parsed.hasFlag("--value-stdin")
    let positionalValue: String? = parsed.positionals.count == 2 ? parsed.positionals[1] : nil

    let valueSource: CLIFillValueSource
    if useStdin {
      if let positionalValue, positionalValue != "-" {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Cannot pass both an inline value and --value-stdin.",
          hint: "Omit the value argument or pass '-' when using --value-stdin.")
      }
      valueSource = .stdin
    } else if let positionalValue {
      try Self.validateFillValue(positionalValue)
      valueSource = .inline(positionalValue)
    } else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command 'fill' requires a value or --value-stdin.",
        hint:
          "Pass an inline value ('' empties the field), or pipe raw stdin via --value-stdin (preserves trailing newlines, so prefer printf '%s'; sensitive fields like passwords are refused)."
      )
    }

    return .fill(
      ref: ref,
      tabId: tabId,
      snapshotGen: snapshotGen,
      valueSource: valueSource)
  }

  private func parsePress(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: [],
      valueFlags: ["--tab", "--modifiers", "--ref", "--snapshot-gen"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    guard parsed.positionals.count == 1 else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: parsed.positionals.isEmpty
          ? "Command 'press' requires a <key> argument."
          : "Unexpected argument '\(Self.shown(parsed.positionals[1]))' for 'press'.")
    }

    let key = parsed.positionals[0]
    guard !key.isEmpty, !key.utf8.contains(0) else {
      throw CLIArgumentError(code: .invalidArgument, message: "Key argument must not be empty.")
    }
    if Self.containsDisallowedCommandKey(key) {
      throw CLIArgumentError(
        code: .invalidArgument,
        message:
          "Command/Meta modifier key events are not supported; click the target button instead.",
        hint: "Use 'shaar click' on the target control (such as the Send button).")
    }
    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "press")
    let modifiers = try parseModifiers(parsed.value(for: "--modifiers"))
    let (ref, snapshotGen) = try parseOptionalRefAndGeneration(
      rawRef: parsed.value(for: "--ref"),
      rawGen: parsed.value(for: "--snapshot-gen"),
      command: "press")

    return .press(
      key: key,
      tabId: tabId,
      modifiers: modifiers,
      ref: ref,
      snapshotGen: snapshotGen)
  }

  private func parseScroll(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: [],
      valueFlags: ["--tab", "--amount", "--snapshot-gen"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    guard parsed.positionals.count == 1 else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: parsed.positionals.isEmpty
          ? "Command 'scroll' requires a <target> argument (direction or @ref)."
          : "Unexpected argument '\(Self.shown(parsed.positionals[1]))' for 'scroll'.")
    }

    let rawTarget = parsed.positionals[0]
    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "scroll")
    let amountPx = try parsePositiveInt(
      parsed.value(for: "--amount"), flag: "--amount", maxValue: Self.maxScrollAmountLimit)
    let rawGen = try nonEmptyOptional(parsed.value(for: "--snapshot-gen"), flag: "--snapshot-gen")

    let target: CLIScrollTarget
    if rawTarget.hasPrefix("@") {
      let ref = try requireNonEmptyRef(rawTarget, command: "scroll")
      guard let snapshotGen = rawGen else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Scrolling to an element reference requires --snapshot-gen <gen>.",
          hint: Self.missingFlagHint(for: "--snapshot-gen"))
      }
      target = .ref(ref, snapshotGen: snapshotGen)
    } else if let direction = CLIScrollDirection(rawValue: rawTarget.lowercased()) {
      if rawGen != nil {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag --snapshot-gen is only valid when scrolling to an @ref target.")
      }
      target = .direction(direction)
    } else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Invalid scroll target '\(rawTarget)'.",
        hint: "Expected up, down, left, right, or an @ref.")
    }

    return .scroll(target: target, tabId: tabId, amountPx: amountPx)
  }

  private func parseWait(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: [],
      valueFlags: ["--tab", "--selector", "--text", "--url", "--load-state"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "wait")

    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "wait")
    return .wait(
      tabId: tabId, condition: try waitCondition(in: parsed), timeout: try global.currentTimeout())
  }

  private func waitCondition(in parsed: ScannedTokens) throws -> CLIWaitCondition {
    let texts: [(flag: String, limit: Int, condition: (String) -> CLIWaitCondition)] = [
      ("--selector", Self.maxWaitSelectorUTF8Bytes, { .selector($0) }),
      ("--text", Self.maxWaitTextUTF8Bytes, { .text($0) }),
      ("--url", Self.maxWaitURLUTF8Bytes, { .url($0) }),
    ]
    var conditions = try texts.compactMap { flag, limit, condition in
      try nonEmptyOptional(parsed.value(for: flag), flag: flag).map {
        condition(try Self.validatedWaitArgument($0, flag: flag, maxUTF8Bytes: limit))
      }
    }
    if let state = parsed.value(for: "--load-state") {
      guard state == "complete" else {
        throw CLIArgumentError(
          code: .invalidArgument, message: "Flag --load-state only knows 'complete'.")
      }
      conditions.append(.pageLoaded)
    }
    guard conditions.count == 1, let condition = conditions.first else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command 'wait' requires exactly one condition.",
        hint: "Pass --selector, --text, --url, or --load-state complete.")
    }
    return condition
  }

  private func parseUpload(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: [],
      valueFlags: ["--tab", "--snapshot-gen"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    guard parsed.positionals.count >= 2 else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command 'upload' requires <ref> and at least one <path>.")
    }

    let ref = try requireNonEmptyRef(parsed.positionals[0], command: "upload")
    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "upload")
    let snapshotGen = try requireNonEmptyValue(
      parsed.value(for: "--snapshot-gen"), flag: "--snapshot-gen", command: "upload")

    // Enforce profile requirement BEFORE touching the local filesystem for upload paths.
    let validatedGlobal = try global.build()
    guard let profile = validatedGlobal.profileSelector,
      !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      throw CLIArgumentError(
        code: .profileRequired,
        message: "Command 'upload' requires a profile selector.",
        hint: "Pass --profile <selector> or set SHAAR_PROFILE.")
    }

    let rawPaths = Array(parsed.positionals.dropFirst())
    var canonicalPaths: [String] = []
    canonicalPaths.reserveCapacity(rawPaths.count)
    for rawPath in rawPaths {
      guard !rawPath.isEmpty else {
        throw CLIArgumentError(code: .invalidArgument, message: "Upload path must not be empty.")
      }
      guard !rawPath.utf8.contains(0) else {
        throw CLIArgumentError(
          code: .invalidArgument, message: "Upload path must not contain NUL bytes.")
      }
      canonicalPaths.append(try pathCanonicalizer(rawPath))
    }

    return .upload(
      ref: ref,
      tabId: tabId,
      snapshotGen: snapshotGen,
      canonicalPaths: canonicalPaths)
  }

  private func parseScreenshot(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--full-page"],
      valueFlags: ["--tab", "--out"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "screenshot")

    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "screenshot")
    let outPath = try nonEmptyOptional(parsed.value(for: "--out"), flag: "--out")
    if let outPath, outPath.utf8.contains(0) {
      throw CLIArgumentError(
        code: .invalidArgument, message: "Flag --out must not contain NUL bytes.")
    }

    return .screenshot(
      tabId: tabId, outPath: outPath, fullPage: parsed.hasFlag("--full-page"))
  }

  private func parseDownload(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--list", "--wait"],
      valueFlags: ["--id", "--save-as", "--limit"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "download")

    let isList = parsed.hasFlag("--list")
    let isWait = parsed.hasFlag("--wait")
    let downloadId = try nonEmptyOptional(parsed.value(for: "--id"), flag: "--id")
    let modeCount = (isList ? 1 : 0) + (isWait ? 1 : 0) + (downloadId != nil ? 1 : 0)

    guard modeCount == 1 else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command 'download' requires exactly one mode: --list, --id <id>, or --wait.",
        hint: "Use --list, --id <id> [--save-as <path>], or --wait [--save-as <path>].")
    }

    let saveAs = try nonEmptyOptional(parsed.value(for: "--save-as"), flag: "--save-as")
    if let saveAs, saveAs.utf8.contains(0) {
      throw CLIArgumentError(
        code: .invalidArgument, message: "Flag --save-as must not contain NUL bytes.")
    }
    let limit = try parsePositiveInt(
      parsed.value(for: "--limit"), flag: "--limit", maxValue: Self.maxDownloadsListLimit)

    if isList {
      try rejectUnusedFlags(parsed, disallowed: ["--save-as"], context: "download --list")
      return .download(.list(limit: limit))
    }
    try rejectUnusedFlags(parsed, disallowed: ["--limit"], context: "download")
    if let downloadId {
      return .download(.get(downloadId: downloadId, saveAs: saveAs))
    }
    return .download(.wait(saveAs: saveAs))
  }

  private func parseClose(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--force"],
      valueFlags: ["--tab"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "close")
    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "close")
    return .close(tabId: tabId, force: parsed.hasFlag("--force"))
  }

  private func parseMCP(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args, boolFlags: ["--read-only"], valueFlags: [], global: &global,
      initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "mcp")
    guard !global.pretty, !global.noPrompt, !global.isTimeoutGiven else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "'shaar mcp' has no --pretty, --no-prompt or --timeout.")
    }
    return .mcp(readOnly: parsed.hasFlag("--read-only"))
  }

  // MARK: - Token Scanner & Validation Helpers

  private struct ScannedTokens {
    var boolFlags: Set<String> = []
    var valueFlags: [String: String] = [:]
    var positionals: [String] = []

    func hasFlag(_ name: String) -> Bool {
      boolFlags.contains(name)
    }

    func value(for name: String) -> String? {
      valueFlags[name]
    }
  }

  private func scanTokens(
    _ args: [String],
    boolFlags: Set<String>,
    valueFlags: Set<String>,
    global: inout GlobalOptionBuilder,
    initialEndOfOptions: Bool,
    unknownFlag: (String) -> CLIArgumentError = {
      CLIArgumentError(
        code: .invalidArgument,
        message: "Unknown flag '\($0)'.",
        hint: "Run 'shaar --help' to inspect supported flags.")
    }
  ) throws -> ScannedTokens {
    var result = ScannedTokens()
    var index = 0
    var endOfOptions = initialEndOfOptions

    while index < args.count {
      let token = args[index]
      if endOfOptions {
        result.positionals.append(token)
        index += 1
        continue
      }
      if token == "--" {
        endOfOptions = true
        index += 1
        continue
      }
      if token == "--help" || token == "-h" {
        throw ScannerControlFlow.helpRequested
      }
      let scannedFlagName = flagName(of: token)
      if scannedFlagName == "--help" || scannedFlagName == "-h" {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag '\(scannedFlagName)' does not accept a value.")
      }
      // Single "-" is treated as a positional argument (for example, `fill @e1 - --value-stdin`).
      if token == "-" || !token.hasPrefix("-") {
        result.positionals.append(token)
        index += 1
        continue
      }

      let globalConsumed = try global.consumeFlag(at: index, in: args)
      if globalConsumed > 0 {
        index += globalConsumed
        continue
      }

      let (name, inlineValue) = splitFlagToken(token)
      if boolFlags.contains(name) {
        if inlineValue != nil {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Flag '\(name)' does not accept a value.")
        }
        result.boolFlags.insert(name)
        index += 1
        continue
      }

      if valueFlags.contains(name) {
        guard result.valueFlags[name] == nil else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Duplicate flag '\(name)' is not allowed.")
        }
        if let inlineValue {
          result.valueFlags[name] = inlineValue
          index += 1
        } else {
          guard index + 1 < args.count else {
            throw CLIArgumentError(
              code: .invalidArgument,
              message: "Flag '\(name)' requires a value.")
          }
          let nextValue = args[index + 1]
          try Self.validateSpaceSeparatedFlagValue(nextValue, flag: name)
          result.valueFlags[name] = nextValue
          index += 2
        }
        continue
      }

      throw unknownFlag(name)
    }

    return result
  }

  private static func validateSpaceSeparatedFlagValue(_ value: String, flag: String) throws {
    if value == "--" || value.hasPrefix("-") {
      if flag == "--profile" {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag '--profile' requires a value that does not start with '-'.",
          hint: "Use '--profile=<selector>' if the profile selector intentionally starts with '-'.")
      }
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag '\(flag)' requires a value that does not start with '-'.",
        hint: "Use '\(flag)=<value>' if the value intentionally starts with '-'.")
    }
  }

  /// What an error repeats of an argument. Errors often end in logs, and an address can hold a
  /// password or a key, so it is shown without user, query and fragment.
  private static func shown(_ argument: String) -> String {
    let address = argument.prefix { $0 != "?" && $0 != "#" }
    guard let mark = address.range(of: "://") else { return String(address) }
    let host = address[mark.upperBound...].prefix { $0 != "/" }
    guard let user = host.lastIndex(of: "@") else { return String(address) }
    return String(address[..<mark.upperBound] + address[address.index(after: user)...])
  }

  private func ensureNoExtraPositionals(_ positionals: [String], command: String) throws {
    if let extra = positionals.first {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Unexpected argument '\(Self.shown(extra))' for '\(command)'.")
    }
  }

  private func rejectUnusedFlags(
    _ scanned: ScannedTokens, disallowed: [String], context: String
  ) throws {
    for flag in disallowed {
      if scanned.boolFlags.contains(flag) || scanned.valueFlags[flag] != nil {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag '\(flag)' is not valid for '\(context)'.")
      }
    }
  }

  private static func validateFillValue(_ value: String) throws {
    guard !value.utf8.contains(0) else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Fill value must not contain NUL bytes.")
    }
    guard value.utf8.count <= Self.maxFillValueUTF8Bytes else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message:
          "Fill value exceeded maximum allowed size (\(Self.maxFillValueUTF8Bytes) bytes).")
    }
  }

  private static func validatedWaitArgument(
    _ value: String, flag: String, maxUTF8Bytes: Int
  ) throws -> String {
    guard value.utf8.count <= maxUTF8Bytes else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag '\(flag)' exceeded maximum allowed size (\(maxUTF8Bytes) bytes).")
    }
    guard !containsDisallowedControlOrBiDiScalar(value) else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag '\(flag)' must not contain control or BiDi override characters.")
    }
    return value
  }

  private func nonEmptyOptional(_ value: String?, flag: String) throws -> String? {
    guard let value else { return nil }
    guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag '\(flag)' must not be empty.")
    }
    guard !value.utf8.contains(0) else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag '\(flag)' must not contain NUL bytes.")
    }
    return value
  }

  private func requireNonEmptyValue(
    _ value: String?, flag: String, command: String
  ) throws -> String {
    guard let checked = try nonEmptyOptional(value, flag: flag) else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command '\(command)' requires \(flag) <value>.",
        hint: Self.missingFlagHint(for: flag))
    }
    return checked
  }

  private static func missingFlagHint(for flag: String) -> String? {
    switch flag {
    case "--tab":
      return "Run 'shaar tabs --profile <selector>' to list open tab IDs."
    case "--snapshot-gen":
      return
        "Run 'shaar snapshot --profile <selector> --tab <id>' to obtain the current snapshotGen."
    case "--window":
      return "Run 'shaar windows list --profile <selector>' to list window IDs."
    default:
      return nil
    }
  }

  private func requireNonEmptyRef(_ raw: String, command: String) throws -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.utf8.contains(0) else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command '\(command)' requires a non-empty element reference.")
    }
    return trimmed
  }

  private func parsePositiveInt(
    _ raw: String?, flag: String, maxValue: Int
  ) throws -> Int? {
    guard let raw else { return nil }
    guard isASCIIUnsignedInteger(raw), let value = Int(raw), value > 0 else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag '\(flag)' requires a positive integer, got '\(raw)'.")
    }
    guard value <= maxValue else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag '\(flag)' value \(value) exceeds maximum allowed \(maxValue).")
    }
    return value
  }

  private func isASCIIUnsignedInteger(_ value: String) -> Bool {
    guard !value.isEmpty else { return false }
    for byte in value.utf8 {
      if byte < 0x30 || byte > 0x39 {
        return false
      }
    }
    return true
  }

  private func parseModifiers(_ raw: String?) throws -> [String] {
    guard let raw else { return [] }
    let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    guard !parts.isEmpty else { return [] }
    for part in parts {
      if Self.commandModifiers.contains(part) || Self.containsDisallowedCommandKey(part) {
        throw CLIArgumentError(
          code: .invalidArgument,
          message:
            "Command/Meta modifier key events are not supported; click the target button instead.",
          hint: "Use 'shaar click' on the target control (such as the Send button).")
      }
      guard Self.nonCommandModifiers.contains(part) else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Invalid modifier '\(part)'.",
          hint: "Allowed modifiers: shift, control, ctrl, alt, option.")
      }
    }
    return parts
  }

  private func parseOptionalRefAndGeneration(
    rawRef: String?, rawGen: String?, command: String
  ) throws -> (String?, String?) {
    let ref = try nonEmptyOptional(rawRef, flag: "--ref")
    let gen = try nonEmptyOptional(rawGen, flag: "--snapshot-gen")
    if ref != nil && gen == nil {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag --ref requires --snapshot-gen <gen> on '\(command)'.",
        hint: Self.missingFlagHint(for: "--snapshot-gen"))
    }
    if ref == nil && gen != nil {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag --snapshot-gen requires --ref <ref> on '\(command)'.")
    }
    return (ref, gen)
  }

  private func splitFlagToken(_ token: String) -> (String, String?) {
    if let equalsIndex = token.firstIndex(of: "=") {
      return (String(token[..<equalsIndex]), String(token[token.index(after: equalsIndex)...]))
    }
    return (token, nil)
  }

  private func flagName(of token: String) -> String {
    splitFlagToken(token).0
  }

  private struct GlobalOptionBuilder {
    var profileSelector: String?
    var rawTimeout: String?
    var socketPath: String?
    var rawChannel: String?
    var jsonOutput: Bool = true
    var pretty: Bool = false
    var noPrompt: Bool = false
    var verbose: Bool = false
    private var explicitValueFlags: Set<String> = []

    var isTimeoutGiven: Bool { explicitValueFlags.contains("--timeout") }

    init(environment: [String: String]) {
      if let envProfile = environment["SHAAR_PROFILE"], !envProfile.isEmpty {
        if envProfile.utf8.contains(0)
          || !envProfile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          profileSelector = envProfile
        }
      }
      if let envTimeout = environment["SHAAR_TIMEOUT"], !envTimeout.isEmpty {
        rawTimeout = envTimeout
      }
      if let envSocket = environment["SHAAR_SOCKET"], !envSocket.isEmpty {
        socketPath = envSocket
      }
      if let envChannel = environment["SHAAR_CHANNEL"], !envChannel.isEmpty {
        rawChannel = envChannel
      }
    }

    mutating func consumeFlag(at index: Int, in args: [String]) throws -> Int {
      let token = args[index]
      let name: String
      let inlineValue: String?
      if let equalsIndex = token.firstIndex(of: "=") {
        name = String(token[..<equalsIndex])
        inlineValue = String(token[token.index(after: equalsIndex)...])
      } else {
        name = token
        inlineValue = nil
      }

      switch name {
      case "--json":
        try ensureNoInlineValue(inlineValue, flag: name)
        jsonOutput = true
        return 1
      case "--pretty":
        try ensureNoInlineValue(inlineValue, flag: name)
        pretty = true
        return 1
      case "--no-prompt":
        try ensureNoInlineValue(inlineValue, flag: name)
        noPrompt = true
        return 1
      case "--verbose":
        try ensureNoInlineValue(inlineValue, flag: name)
        verbose = true
        return 1
      case "--profile":
        try recordExplicitValueFlag(name)
        let (value, consumed) = try takeValue(
          inlineValue: inlineValue, at: index, in: args, flag: name)
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !value.utf8.contains(0)
        else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Flag '--profile' must be a non-empty value without NUL bytes.")
        }
        profileSelector = value
        return consumed
      case "--timeout":
        try recordExplicitValueFlag(name)
        let (value, consumed) = try takeValue(
          inlineValue: inlineValue, at: index, in: args, flag: name)
        rawTimeout = value
        return consumed
      case "--socket":
        try recordExplicitValueFlag(name)
        let (value, consumed) = try takeValue(
          inlineValue: inlineValue, at: index, in: args, flag: name)
        socketPath = value
        return consumed
      case "--channel":
        try recordExplicitValueFlag(name)
        let (value, consumed) = try takeValue(
          inlineValue: inlineValue, at: index, in: args, flag: name)
        rawChannel = value
        return consumed
      default:
        return 0
      }
    }

    func currentTimeout() throws -> Duration? {
      guard let rawTimeout else { return nil }
      return try CLIDurationParser.parse(rawTimeout)
    }

    func build() throws -> CLIGlobalOptions {
      let timeout = try currentTimeout()
      let channel: AgentReleaseChannel
      if let rawChannel {
        guard let parsed = AgentReleaseChannel(rawValue: rawChannel.lowercased()) else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Invalid --channel value '\(rawChannel)'.",
            hint: "Allowed values: stable, preview.")
        }
        channel = parsed
      } else {
        channel = .stable
      }

      if let profileSelector {
        guard !profileSelector.utf8.contains(0) else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Profile selector must not contain NUL bytes.")
        }
      }

      if let socketPath {
        guard !socketPath.isEmpty, !socketPath.utf8.contains(0) else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Flag --socket must be a non-empty path without NUL bytes.")
        }
      }

      return CLIGlobalOptions(
        profileSelector: profileSelector,
        timeout: timeout,
        socketPath: socketPath,
        channel: channel,
        jsonOutput: jsonOutput,
        pretty: pretty,
        noPrompt: noPrompt,
        verbose: verbose)
    }

    /// Best-effort non-throwing builder used for local `--help` / `--version` so malformed
    /// environment variables (such as `SHAAR_TIMEOUT=bad`) do not block help or version output.
    func buildLenient() -> CLIGlobalOptions {
      let timeout = rawTimeout.flatMap { try? CLIDurationParser.parse($0) }
      let channel = rawChannel.flatMap { AgentReleaseChannel(rawValue: $0.lowercased()) } ?? .stable
      let validProfile = profileSelector.flatMap { $0.utf8.contains(0) ? nil : $0 }
      let validSocket = socketPath.flatMap { (!$0.isEmpty && !$0.utf8.contains(0)) ? $0 : nil }
      return CLIGlobalOptions(
        profileSelector: validProfile,
        timeout: timeout,
        socketPath: validSocket,
        channel: channel,
        jsonOutput: jsonOutput,
        pretty: pretty,
        noPrompt: noPrompt,
        verbose: verbose)
    }

    private mutating func recordExplicitValueFlag(_ flag: String) throws {
      guard explicitValueFlags.insert(flag).inserted else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Duplicate flag '\(flag)' is not allowed.")
      }
    }

    private func ensureNoInlineValue(_ inlineValue: String?, flag: String) throws {
      if inlineValue != nil {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag '\(flag)' does not accept a value.")
      }
    }

    private func takeValue(
      inlineValue: String?, at index: Int, in args: [String], flag: String
    ) throws -> (String, Int) {
      if let inlineValue {
        return (inlineValue, 1)
      }
      guard index + 1 < args.count else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag '\(flag)' requires a value.")
      }
      let nextValue = args[index + 1]
      try CLIArgumentParser.validateSpaceSeparatedFlagValue(nextValue, flag: flag)
      return (nextValue, 2)
    }
  }
}
