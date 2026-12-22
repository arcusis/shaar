// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Dispatch
import Foundation
import ShaarAgentProtocol
import Synchronization
import Testing

@testable import ShaarCLI

private struct FakeRPCClient: ShaarRPCClient {
  let handler: @Sendable (AgentRPCRequest, Duration) async throws -> AgentRPCResponse

  func send(_ request: AgentRPCRequest, timeout: Duration) async throws -> AgentRPCResponse {
    try await handler(request, timeout)
  }
}

private final class CaptureBox<T: Sendable>: Sendable {
  private let storage: Mutex<T>

  init(_ initialValue: T) {
    self.storage = Mutex(initialValue)
  }

  func withLock<R: Sendable>(_ body: (inout sending T) -> sending R) -> sending R {
    storage.withLock(body)
  }
}

@Suite("Shaar CLI argument parser and output")
struct CLIArgumentParserTests {
  private func makeParser(
    environment: [String: String] = [:],
    canonicalizer: @escaping @Sendable (String) throws -> String = { "/canonical/\($0)" }
  ) -> CLIArgumentParser {
    CLIArgumentParser(environment: environment, pathCanonicalizer: canonicalizer)
  }

  // MARK: - All 16 Subcommands & RPC Mapping

  @Test func statusCommandDoesNotRequireProfile() throws {
    let parser = makeParser()
    let parsed = try parser.parse(["status"])
    #expect(parsed.command == .status)
    #expect(parsed.global.profileSelector == nil)
    #expect(parsed.global.jsonOutput)

    let request = try CLIArgumentParser.buildRPCRequest(from: parsed, id: .int(7))
    #expect(request.method == .status)
    #expect(request.profileSelector == nil)
    #expect(request.params.isEmpty)
    #expect(request.id == .int(7))
  }

  @Test func profilesCommandWorksWithoutProfileAndRejectsEnabledOnly() throws {
    let parser = makeParser()
    let parsed = try parser.parse(["profiles", "--pretty"])
    #expect(parsed.command == .profiles)
    #expect(parsed.global.pretty)

    let request = try CLIArgumentParser.buildRPCRequest(from: parsed)
    #expect(request.method == .profiles)
    #expect(request.profileSelector == nil)
    #expect(request.params.isEmpty)

    // Anti-enumeration: --enabled-only is no longer accepted.
    do {
      _ = try parser.parse(["profiles", "--enabled-only"])
      Issue.record("Expected --enabled-only to be rejected")
    } catch let error as CLIArgumentError {
      #expect(error.code == .invalidArgument)
      #expect(error.exitCode == .usageError)
    }
  }

  @Test func tabsCommandMapsFiltersAndProfile() throws {
    let parser = makeParser()
    let parsed = try parser.parse([
      "tabs", "--profile", "work", "--window", "win-1", "--agent-owned",
    ])
    #expect(parsed.command == .tabs(windowId: "win-1", agentOwnedOnly: true))
    let request = try CLIArgumentParser.buildRPCRequest(from: parsed)
    #expect(request.method == .tabs)
    #expect(request.profileSelector == "work")
    #expect(request.params["windowId"] == .string("win-1"))
    #expect(request.params["agentOwnedOnly"] == .bool(true))
  }

  @Test func windowsCommandCoversListCreateFocusAndClose() throws {
    let parser = makeParser()

    let defaultList = try parser.parse(["windows", "--profile", "work"])
    #expect(defaultList.command == .windows(.list))
    #expect(try CLIArgumentParser.buildRPCRequest(from: defaultList).method == .windowsList)

    let explicitList = try parser.parse(["windows", "list", "--profile", "work"])
    #expect(explicitList.command == .windows(.list))

    let created = try parser.parse([
      "windows", "create", "--profile", "work", "--url", "https://example.com",
      "--width", "1280", "--height", "800",
    ])
    #expect(
      created.command
        == .windows(.create(url: "https://example.com", width: 1280, height: 800)))
    let createReq = try CLIArgumentParser.buildRPCRequest(from: created)
    #expect(createReq.method == .windowsCreate)
    #expect(createReq.params["url"] == .string("https://example.com"))
    #expect(createReq.params["width"] == .int(1280))
    #expect(createReq.params["height"] == .int(800))

    let focused = try parser.parse(["windows", "focus", "--profile", "work", "--window", "w-9"])
    #expect(focused.command == .windows(.focus(windowId: "w-9")))
    let focusReq = try CLIArgumentParser.buildRPCRequest(from: focused)
    #expect(focusReq.method == .windowsFocus)
    #expect(focusReq.params["windowId"] == .string("w-9"))

    let closed = try parser.parse([
      "windows", "close", "--profile", "work", "--window", "w-9", "--force",
    ])
    #expect(closed.command == .windows(.close(windowId: "w-9", force: true)))
    let closeReq = try CLIArgumentParser.buildRPCRequest(from: closed)
    #expect(closeReq.method == .windowsClose)
    #expect(closeReq.params["windowId"] == .string("w-9"))
    #expect(closeReq.params["force"] == .bool(true))
  }

  @Test func openCommandMapsFlagsAndRejectsConflictingTabAndNewWindow() throws {
    let parser = makeParser()
    let parsed = try parser.parse([
      "--timeout", "10s", "open", "https://example.com/forms",
      "--profile", "work", "--new-window", "--space", "sp-1", "--background",
      "--wait-until", "domcontentloaded",
    ])
    #expect(
      parsed.command
        == .open(
          url: "https://example.com/forms",
          tabId: nil,
          newWindow: true,
          windowId: nil,
          spaceId: "sp-1",
          background: true,
          waitUntil: .domcontentloaded))

    let request = try CLIArgumentParser.buildRPCRequest(from: parsed)
    #expect(request.method == .open)
    #expect(request.params["url"] == .string("https://example.com/forms"))
    #expect(request.params["newWindow"] == .bool(true))
    #expect(request.params["spaceId"] == .string("sp-1"))
    #expect(request.params["background"] == .bool(true))
    #expect(request.params["waitUntil"] == .string("domcontentloaded"))
    #expect(request.params["timeoutMs"] == .int(10_000))

    #expect(throws: CLIArgumentError.self) {
      _ = try parser.parse([
        "open", "https://example.com", "--profile", "work", "--tab", "t1", "--new-window",
      ])
    }
    #expect(throws: CLIArgumentError.self) {
      _ = try parser.parse([
        "open", "https://example.com", "--profile", "work", "--new-window", "--window", "w1",
      ])
    }
    #expect(throws: CLIArgumentError.self) {
      _ = try parser.parse([
        "open", "https://example.com", "--profile", "work", "--tab", "t1", "--window", "w1",
      ])
    }
  }

  @Test func snapshotCommandMapsAllOptions() throws {
    let parser = makeParser()
    let parsed = try parser.parse([
      "snapshot", "--profile", "work", "--tab", "tab-1",
      "--max-bytes", "65536", "--interactive-only", "--include-iframes",
    ])
    #expect(
      parsed.command
        == .snapshot(
          tabId: "tab-1", maxBytes: 65536, interactiveOnly: true, includeIframes: true))
    let request = try CLIArgumentParser.buildRPCRequest(from: parsed)
    #expect(request.method == .snapshot)
    #expect(request.params["tabId"] == .string("tab-1"))
    #expect(request.params["maxBytes"] == .int(65536))
    #expect(request.params["interactiveOnly"] == .bool(true))
    #expect(request.params["includeIframes"] == .bool(true))
  }

  @Test func clickCommandMapsRefButtonDoubleAndModifiers() throws {
    let parser = makeParser()
    let parsed = try parser.parse([
      "click", "@e14", "--profile", "work", "--tab", "tab-1", "--snapshot-gen", "d3-12",
      "--button", "right", "--double", "--modifiers", "shift,alt",
    ])
    #expect(
      parsed.command
        == .click(
          ref: "@e14",
          tabId: "tab-1",
          snapshotGen: "d3-12",
          button: .right,
          doubleClick: true,
          modifiers: ["shift", "alt"]))
    let request = try CLIArgumentParser.buildRPCRequest(from: parsed)
    #expect(request.method == .click)
    #expect(request.params["ref"] == .string("@e14"))
    #expect(request.params["snapshotGen"] == .string("d3-12"))
    #expect(request.params["button"] == .string("right"))
    #expect(request.params["doubleClick"] == .bool(true))
    #expect(request.params["modifiers"] == .array([.string("shift"), .string("alt")]))

    // Command/Meta modifiers are consistently rejected on click as well.
    for mod in ["meta", "command", "cmd", "shift,meta"] {
      do {
        _ = try parser.parse([
          "click", "@e14", "--profile", "work", "--tab", "tab-1", "--snapshot-gen", "d3-12",
          "--modifiers", mod,
        ])
        Issue.record("Expected Command/Meta rejection on click for \(mod)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.hint?.contains("meta") == false)
      }
    }
  }

  @Test func fillCommandSupportsInlineValueStdinAndClearOnly() throws {
    let parser = makeParser()

    let inline = try parser.parse([
      "fill", "@e10", "hello world", "--profile", "work", "--tab", "t1",
      "--snapshot-gen", "g1", "--append",
    ])
    #expect(
      inline.command
        == .fill(
          ref: "@e10", tabId: "t1", snapshotGen: "g1", valueSource: .inline("hello world"),
          append: true))
    let inlineReq = try CLIArgumentParser.buildRPCRequest(from: inline)
    #expect(inlineReq.method == .fill)
    #expect(inlineReq.params["value"] == .string("hello world"))
    #expect(inlineReq.params["append"] == .bool(true))

    // --value-stdin with omitted value argument
    let stdinOmitted = try parser.parse([
      "fill", "@e10", "--value-stdin", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
    ])
    #expect(
      stdinOmitted.command
        == .fill(ref: "@e10", tabId: "t1", snapshotGen: "g1", valueSource: .stdin, append: false))
    let stdinReq = try CLIArgumentParser.buildRPCRequest(
      from: stdinOmitted, stdinValue: "secret-from-pipe")
    #expect(stdinReq.params["value"] == .string("secret-from-pipe"))

    // --value-stdin with "-" placeholder value argument
    let stdinDash = try parser.parse([
      "fill", "@e10", "-", "--value-stdin", "--profile", "work", "--tab", "t1",
      "--snapshot-gen", "g1",
    ])
    #expect(
      stdinDash.command
        == .fill(ref: "@e10", tabId: "t1", snapshotGen: "g1", valueSource: .stdin, append: false))

    // --clear-only
    let clearOnly = try parser.parse([
      "fill", "@e10", "--clear-only", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
    ])
    #expect(
      clearOnly.command
        == .fill(
          ref: "@e10", tabId: "t1", snapshotGen: "g1", valueSource: .clearOnly, append: false))
    let clearReq = try CLIArgumentParser.buildRPCRequest(from: clearOnly)
    #expect(clearReq.params["clearOnly"] == .bool(true))
    #expect(clearReq.params["value"] == .string(""))

    // Conflicting inline value + --value-stdin rejected with exit 2
    do {
      _ = try parser.parse([
        "fill", "@e10", "leaked-in-argv", "--value-stdin",
        "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
      ])
      Issue.record("Expected conflicting fill value source error")
    } catch let error as CLIArgumentError {
      #expect(error.exitCode == .usageError)
    }

    // Missing value, --value-stdin, and --clear-only rejected with exit 2
    do {
      _ = try parser.parse([
        "fill", "@e10", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
      ])
      Issue.record("Expected missing fill value error")
    } catch let error as CLIArgumentError {
      #expect(error.exitCode == .usageError)
      let hint = try #require(error.hint)
      #expect(!hint.lowercased().contains("sensitive text"))
      #expect(hint.contains("printf '%s'"))
      #expect(hint.lowercased().contains("refused"))
    }
  }

  @Test func fillValueStdinFlowsThroughRunnerWithoutArgv() async throws {
    let capturedRequest = CaptureBox<AgentRPCRequest?>(nil)
    let capturedStdout = CaptureBox<Data>(Data())
    let runner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          capturedRequest.withLock { $0 = request }
          return .success(id: request.id, data: .object(["length": .int(17)]))
        }
      },
      stdinReader: { "top-secret-string" },
      stdoutWriter: { data in capturedStdout.withLock { $0.append(data) } },
      stderrWriter: { _ in })

    let exitCode = await runner.run(arguments: [
      "fill", "@e12", "--value-stdin", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g9",
    ])
    #expect(exitCode == .ok)
    let request = try #require(capturedRequest.withLock { $0 })
    #expect(request.method == .fill)
    #expect(request.params["value"] == .string("top-secret-string"))

    let outData = capturedStdout.withLock { $0 }
    let decoded = try #require(JSONSerialization.jsonObject(with: outData) as? [String: Any])
    #expect(decoded["ok"] as? Bool == true)
    #expect(decoded["schemaVersion"] as? Int == AgentProtocolConstants.schemaVersion)
  }

  @Test func pressCommandMapsOptionalRefAndRejectsHalfPair() throws {
    let parser = makeParser()
    let parsed = try parser.parse([
      "press", "Enter", "--profile", "work", "--tab", "t1",
      "--modifiers", "shift", "--ref", "@e10", "--snapshot-gen", "g1",
    ])
    #expect(
      parsed.command
        == .press(
          key: "Enter", tabId: "t1", modifiers: ["shift"], ref: "@e10", snapshotGen: "g1"))
    let request = try CLIArgumentParser.buildRPCRequest(from: parsed)
    #expect(request.method == .press)
    #expect(request.params["key"] == .string("Enter"))
    #expect(request.params["ref"] == .string("@e10"))
    #expect(request.params["snapshotGen"] == .string("g1"))

    #expect(throws: CLIArgumentError.self) {
      _ = try parser.parse([
        "press", "Enter", "--profile", "work", "--tab", "t1", "--ref", "@e10",
      ])
    }

    for rejected in [
      ["press", "Enter", "--profile", "work", "--tab", "t1", "--modifiers", "cmd"],
      ["press", "Enter", "--profile", "work", "--tab", "t1", "--modifiers", "command,shift"],
      ["press", "Enter", "--profile", "work", "--tab", "t1", "--modifiers", "meta"],
      ["press", "Enter", "--profile", "work", "--tab", "t1", "--modifiers", "super"],
      ["press", "Enter", "--profile", "work", "--tab", "t1", "--modifiers", "⌘"],
      ["press", "Cmd", "--profile", "work", "--tab", "t1"],
      ["press", "Command", "--profile", "work", "--tab", "t1"],
      ["press", "Meta", "--profile", "work", "--tab", "t1"],
      ["press", "MetaLeft", "--profile", "work", "--tab", "t1"],
      ["press", "MetaRight", "--profile", "work", "--tab", "t1"],
      ["press", "OS", "--profile", "work", "--tab", "t1"],
      ["press", "OSLeft", "--profile", "work", "--tab", "t1"],
      ["press", "OSRight", "--profile", "work", "--tab", "t1"],
      ["press", "Super", "--profile", "work", "--tab", "t1"],
      ["press", "Win", "--profile", "work", "--tab", "t1"],
      ["press", "ControlOrMeta", "--profile", "work", "--tab", "t1"],
      ["press", "CmdOrCtrl", "--profile", "work", "--tab", "t1"],
      ["press", "⌘", "--profile", "work", "--tab", "t1"],
      ["press", "Cmd+Enter", "--profile", "work", "--tab", "t1"],
      ["press", "Command+Enter", "--profile", "work", "--tab", "t1"],
      ["press", "Meta+Enter", "--profile", "work", "--tab", "t1"],
      ["press", "Shift+Meta", "--profile", "work", "--tab", "t1"],
      ["press", "Enter+Cmd", "--profile", "work", "--tab", "t1"],
      ["press", "Cmd-Enter", "--profile", "work", "--tab", "t1"],
      ["press", "Command-c", "--profile", "work", "--tab", "t1"],
      ["press", "Meta-Enter", "--profile", "work", "--tab", "t1"],
      ["press", "Shift-MetaRight", "--profile", "work", "--tab", "t1"],
      ["press", "ControlOrMeta+c", "--profile", "work", "--tab", "t1"],
      ["press", "CmdOrCtrl-Enter", "--profile", "work", "--tab", "t1"],
      ["press", "Super+l", "--profile", "work", "--tab", "t1"],
      ["press", "OSLeft-k", "--profile", "work", "--tab", "t1"],
      ["press", "Win-r", "--profile", "work", "--tab", "t1"],
      ["press", "⌘+v", "--profile", "work", "--tab", "t1"],
      ["press", "⌘-Enter", "--profile", "work", "--tab", "t1"],
      ["press", "CommandOrControl", "--profile", "work", "--tab", "t1"],
      ["press", "CommandOrControl+c", "--profile", "work", "--tab", "t1"],
      ["press", "CommandOrCtrl", "--profile", "work", "--tab", "t1"],
      ["press", "CommandOrCtrl-v", "--profile", "work", "--tab", "t1"],
      ["press", "CmdOrControl", "--profile", "work", "--tab", "t1"],
      ["press", "CmdOrControl+a", "--profile", "work", "--tab", "t1"],
      ["press", "ControlOrCommand", "--profile", "work", "--tab", "t1"],
      ["press", "ControlOrCommand+s", "--profile", "work", "--tab", "t1"],
      ["press", "CtrlOrCmd", "--profile", "work", "--tab", "t1"],
      ["press", "CtrlOrCmd+z", "--profile", "work", "--tab", "t1"],
      ["press", "MetaOrControl", "--profile", "work", "--tab", "t1"],
      ["press", "MetaOrControl+x", "--profile", "work", "--tab", "t1"],
      ["press", "CommandLeft", "--profile", "work", "--tab", "t1"],
      ["press", "CommandRight", "--profile", "work", "--tab", "t1"],
      ["press", "SuperLeft", "--profile", "work", "--tab", "t1"],
      ["press", "SuperRight", "--profile", "work", "--tab", "t1"],
      ["press", "WinLeft", "--profile", "work", "--tab", "t1"],
      ["press", "WinRight", "--profile", "work", "--tab", "t1"],
      ["press", "Windows", "--profile", "work", "--tab", "t1"],
      ["press", "LeftMeta", "--profile", "work", "--tab", "t1"],
      ["press", "RightMeta", "--profile", "work", "--tab", "t1"],
      ["press", "LeftCommand", "--profile", "work", "--tab", "t1"],
      ["press", "RightCommand", "--profile", "work", "--tab", "t1"],
      ["press", "MetaKey", "--profile", "work", "--tab", "t1"],
      ["press", "CommandKey", "--profile", "work", "--tab", "t1"],
      ["press", "Meta_L", "--profile", "work", "--tab", "t1"],
      ["press", "Super_R", "--profile", "work", "--tab", "t1"],
      ["press", "Cmd,Enter", "--profile", "work", "--tab", "t1"],
      ["press", "Command Enter", "--profile", "work", "--tab", "t1"],
      ["press", "Meta\tc", "--profile", "work", "--tab", "t1"],
      ["press", "\u{E03D}", "--profile", "work", "--tab", "t1"],
      ["press", "\u{E053}", "--profile", "work", "--tab", "t1"],
      ["press", "\u{E03D}+c", "--profile", "work", "--tab", "t1"],
      ["press", "\u{E053}-v", "--profile", "work", "--tab", "t1"],
      ["press", "\u{E03D}c", "--profile", "work", "--tab", "t1"],
      ["press", "Enter", "--profile", "work", "--tab", "t1", "--modifiers", "CommandOrControl"],
      ["press", "Enter", "--profile", "work", "--tab", "t1", "--modifiers", "Left_Meta"],
      ["press", "Enter", "--profile", "work", "--tab", "t1", "--modifiers", "\u{E03D}"],
    ] {
      do {
        _ = try parser.parse(rejected)
        Issue.record("Expected Command/Meta rejection for \(rejected)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.message.contains("Command/Meta modifier key events are not supported"))
      }
    }

    // Invalid modifier hint on `press` lists only non-command modifiers (never meta/command/cmd).
    do {
      _ = try parser.parse([
        "press", "Enter", "--profile", "work", "--tab", "t1", "--modifiers", "bogus",
      ])
      Issue.record("Expected invalid modifier rejection")
    } catch let error as CLIArgumentError {
      #expect(error.code == .invalidArgument)
      let hint = try #require(error.hint)
      #expect(hint == "Allowed modifiers: shift, control, ctrl, alt, option.")
    }

    // Literal "+", "-", "_", ",", and space keys remain valid.
    let plusParsed = try parser.parse(["press", "+", "--profile", "work", "--tab", "t1"])
    #expect(
      plusParsed.command
        == .press(key: "+", tabId: "t1", modifiers: [], ref: nil, snapshotGen: nil))
    let minusParsed = try parser.parse(["press", "--profile", "work", "--tab", "t1", "--", "-"])
    #expect(
      minusParsed.command
        == .press(key: "-", tabId: "t1", modifiers: [], ref: nil, snapshotGen: nil))
    for literalKey in ["_", ",", " "] {
      let literalParsed = try parser.parse([
        "press", literalKey, "--profile", "work", "--tab", "t1",
      ])
      #expect(
        literalParsed.command
          == .press(key: literalKey, tabId: "t1", modifiers: [], ref: nil, snapshotGen: nil))
    }
  }

  @Test func scrollCommandSupportsDirectionAndElementRef() throws {
    let parser = makeParser()

    let dir = try parser.parse([
      "scroll", "down", "--profile", "work", "--tab", "t1", "--amount", "640",
    ])
    #expect(dir.command == .scroll(target: .direction(.down), tabId: "t1", amountPx: 640))
    let dirReq = try CLIArgumentParser.buildRPCRequest(from: dir)
    #expect(dirReq.method == .scroll)
    #expect(dirReq.params["direction"] == .string("down"))
    #expect(dirReq.params["amountPx"] == .int(640))

    let ref = try parser.parse([
      "scroll", "@e20", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g2",
    ])
    #expect(
      ref.command
        == .scroll(target: .ref("@e20", snapshotGen: "g2"), tabId: "t1", amountPx: nil))
    let refReq = try CLIArgumentParser.buildRPCRequest(from: ref)
    #expect(refReq.params["ref"] == .string("@e20"))
    #expect(refReq.params["snapshotGen"] == .string("g2"))

    // Ref target without --snapshot-gen rejected
    #expect(throws: CLIArgumentError.self) {
      _ = try parser.parse(["scroll", "@e20", "--profile", "work", "--tab", "t1"])
    }
  }

  @Test func waitCommandRequiresAtLeastOneConditionAndMapsTimeout() throws {
    let parser = makeParser()
    let parsed = try parser.parse([
      "wait", "--profile", "work", "--tab", "t1",
      "--selector", "#done", "--text", "Complete", "--url", "https://example.com/*",
      "--load-state", "load", "--state", "visible", "--timeout", "1500ms",
    ])
    let request = try CLIArgumentParser.buildRPCRequest(from: parsed)
    #expect(request.method == .wait)
    #expect(request.params["selector"] == .string("#done"))
    #expect(request.params["text"] == .string("Complete"))
    #expect(request.params["url"] == .string("https://example.com/*"))
    #expect(request.params["loadState"] == .string("load"))
    #expect(request.params["state"] == .string("visible"))
    #expect(request.params["timeoutMs"] == .int(1500))

    #expect(throws: CLIArgumentError.self) {
      _ = try parser.parse(["wait", "--profile", "work", "--tab", "t1"])
    }
  }

  @Test func uploadCommandCanonicalizesPathsWithFGetPathAndEnforcesDenylistAndProfileFirst() throws
  {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("shaar-cli-upload-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let regularFile = tempDir.appendingPathComponent("invoice.txt")
    try Data("invoice".utf8).write(to: regularFile)

    let symlinkFile = tempDir.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: regularFile)

    let nestedDir = tempDir.appendingPathComponent("nested", isDirectory: true)
    try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
    let nestedFile = nestedDir.appendingPathComponent("doc.txt")
    try Data("doc".utf8).write(to: nestedFile)
    let symlinkParentDir = tempDir.appendingPathComponent("dir-link")
    try FileManager.default.createSymbolicLink(at: symlinkParentDir, withDestinationURL: nestedDir)

    let parser = CLIArgumentParser(environment: [:])
    let parsed = try parser.parse([
      "upload", "@e13", regularFile.path,
      "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
    ])
    let request = try CLIArgumentParser.buildRPCRequest(from: parsed)
    #expect(request.method == .upload)
    guard case .array(let paths) = request.params["paths"],
      paths.count == 1,
      case .string(let canonicalPath) = paths[0]
    else {
      Issue.record("Expected canonicalized paths array")
      return
    }
    #expect(canonicalPath.hasPrefix("/"))
    #expect(canonicalPath.hasSuffix("/invoice.txt"))

    // Symlink upload leaf and symlinked ancestor directory refused with policy exit code 6.
    for refusedPath in [
      symlinkFile.path,
      symlinkParentDir.appendingPathComponent("doc.txt").path,
    ] {
      do {
        _ = try parser.parse([
          "upload", "@e13", refusedPath,
          "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
        ])
        Issue.record("Expected symlink refusal for upload path \(refusedPath)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .fileAccessRefused)
        #expect(error.exitCode == .policyRefused)
      }
    }

    // Shared restricted-directory and case-insensitive APFS denylist blocks sensitive uploads.
    let fakeHome = tempDir.appendingPathComponent("home", isDirectory: true)
    let places = AgentFilePlaceRule(
      homeFolder: fakeHome.path, temporaryFolder: FileManager.default.temporaryDirectory.path)
    let restrictedDirs = [
      ".ssh",
      ".gnupg",
      ".aws",
      ".kube",
      ".docker",
      "Library/Keychains",
      "Library/Cookies",
      "Library/Containers/com.example.app",
      "Library/Group Containers/group.example",
      "Library/Application Support/Arcusis Browser",
      "Library/Application Support/Shaar Engine Preview",
      "Library/Application Support/1Password",
      "Library/Application Support/1Password 4",
      "Library/Application Support/1Password 7",
      "Library/Mail",
      "Library/Messages",
    ]
    for relative in restrictedDirs {
      let dir = fakeHome.appendingPathComponent(relative, isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let secretFile = dir.appendingPathComponent("secret.dat")
      try Data("secret".utf8).write(to: secretFile)
      do {
        _ = try CLIPathCanonicalizer.canonicalizeUploadPath(
          secretFile.path, places: places)
        Issue.record("Expected upload refusal for restricted path \(relative)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .fileAccessRefused)
        #expect(error.exitCode == .policyRefused)
      }
    }
    for dotfile in [".netrc", ".zsh_history", ".bash_history", ".python_history"] {
      let file = fakeHome.appendingPathComponent(dotfile)
      try Data("secret-history".utf8).write(to: file)
      do {
        _ = try CLIPathCanonicalizer.canonicalizeUploadPath(
          file.path, places: places)
        Issue.record("Expected upload refusal for \(dotfile)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .fileAccessRefused)
      }
    }
    for envName in [".env", ".env.local", ".env.production", ".envrc", ".envrc.local"] {
      let envFile = tempDir.appendingPathComponent(envName)
      try Data("API_KEY=secret".utf8).write(to: envFile)
      do {
        _ = try CLIPathCanonicalizer.canonicalizeUploadPath(
          envFile.path, places: places)
        Issue.record("Expected upload refusal for \(envName)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .fileAccessRefused)
        #expect(error.exitCode == .policyRefused)
      }
    }

    // No existence oracle: non-existent files in restricted directories/dotfiles/env files
    // MUST fail with fileAccessRefused BEFORE lstat/open (never ENOENT / invalidArgument).
    for nonexistentRestricted in [
      fakeHome.appendingPathComponent(".ssh/does-not-exist-key").path,
      fakeHome.appendingPathComponent("Library/Application Support/1Password/missing.sqlite").path,
      fakeHome.appendingPathComponent("Library/Application Support/1Password 4/missing.sqlite")
        .path,
      fakeHome.appendingPathComponent("Library/Application Support/1Password 7/missing.sqlite")
        .path,
      fakeHome.appendingPathComponent("Library/Mail/V10/missing.emlx").path,
      fakeHome.appendingPathComponent("Library/Messages/missing-chat.db").path,
      tempDir.appendingPathComponent("nonexistent-project/.env").path,
      tempDir.appendingPathComponent("nonexistent-project/.env.staging").path,
      tempDir.appendingPathComponent("nonexistent-project/.envrc").path,
      fakeHome.appendingPathComponent(".zsh_history/x/y").path,
    ] {
      do {
        _ = try CLIPathCanonicalizer.canonicalizeUploadPath(
          nonexistentRestricted, places: places)
        Issue.record("Expected pre-open restricted refusal for \(nonexistentRestricted)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .fileAccessRefused)
        #expect(error.exitCode == .policyRefused)
      }
    }

    // No `..` traversal existence oracle on restricted files or dotfiles:
    // both existing and non-existent intermediate targets fail identically upfront before lstat/open.
    let fakeTmp = fakeHome.appendingPathComponent("tmp", isDirectory: true)
    try FileManager.default.createDirectory(at: fakeTmp, withIntermediateDirectories: true)
    let decoyExisting = fakeTmp.appendingPathComponent("existing.txt")
    try Data("decoy".utf8).write(to: decoyExisting)
    let idRSA = fakeHome.appendingPathComponent(".ssh/id_rsa")
    try Data("private-key".utf8).write(to: idRSA)

    for traversalPath in [
      "\(fakeHome.path)/.ssh/id_rsa/x/../../../tmp/existing.txt",
      "\(fakeHome.path)/.ssh/nonexistent_key/x/../../../tmp/existing.txt",
      "\(fakeHome.path)/.zsh_history/x/../../tmp/existing.txt",
      "\(fakeHome.path)/.missing_history/x/../../tmp/existing.txt",
      "\(nestedDir.path)/../invoice.txt",
      "../invoice.txt",
    ] {
      do {
        _ = try CLIPathCanonicalizer.canonicalizeUploadPath(
          traversalPath, places: places)
        Issue.record("Expected upfront '..' traversal rejection for \(traversalPath)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.exitCode == .usageError)
      }
      #expect(throws: SafeFileWriteError.invalidPath(traversalPath)) {
        try SafeFileWriter.validateNewOutputPath(traversalPath, places: places)
      }
    }

    // Filenames containing literal ".." inside a single path component remain valid.
    let doubleDotFile = tempDir.appendingPathComponent("report..v2.txt")
    try Data("report".utf8).write(to: doubleDotFile)
    let canonicalDoubleDot = try CLIPathCanonicalizer.canonicalizeUploadPath(
      doubleDotFile.path, places: places)
    #expect(canonicalDoubleDot.hasSuffix("/report..v2.txt"))

    // Case-variant APFS path bypass attempt (e.g. .SSH) is also refused.
    let upperSSHPath = fakeHome.appendingPathComponent(".SSH/secret.dat").path
    if FileManager.default.fileExists(atPath: upperSSHPath) {
      do {
        _ = try CLIPathCanonicalizer.canonicalizeUploadPath(
          upperSSHPath, places: places)
        Issue.record("Expected case-insensitive upload refusal for .SSH")
      } catch let error as CLIArgumentError {
        #expect(error.code == .fileAccessRefused)
      }
    }

    // Missing --profile MUST fail with profileRequired BEFORE touching the filesystem.
    let touchedFS = CaptureBox<Bool>(false)
    let guardedParser = CLIArgumentParser(
      environment: [:],
      pathCanonicalizer: { raw in
        touchedFS.withLock { $0 = true }
        return raw
      })
    do {
      _ = try guardedParser.parse([
        "upload", "@e13", "/etc/passwd", "--tab", "t1", "--snapshot-gen", "g1",
      ])
      Issue.record("Expected profileRequired before touching filesystem")
    } catch let error as CLIArgumentError {
      #expect(error.code == .profileRequired)
      #expect(!touchedFS.withLock { $0 })
    }

    // Named pipe (FIFO) MUST fail immediately via O_NONBLOCK + S_IFREG without hanging.
    let fifoPath = tempDir.appendingPathComponent("upload.fifo").path
    #expect(Darwin.mkfifo(fifoPath, 0o600) == 0)
    do {
      _ = try CLIPathCanonicalizer.canonicalizeUploadPath(fifoPath)
      Issue.record("Expected non-regular FIFO upload refusal")
    } catch let error as CLIArgumentError {
      #expect(error.code == .fileAccessRefused)
      #expect(error.exitCode == .policyRefused)
    }

    // Empty and NUL upload paths rejected with exit 2.
    for badPath in ["", "bad\0path"] {
      do {
        _ = try parser.parse([
          "upload", "@e13", badPath,
          "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
        ])
        Issue.record("Expected rejection for invalid upload path")
      } catch let error as CLIArgumentError {
        #expect(error.exitCode == .usageError)
      }
    }
  }

  @Test func screenshotCommandMapsOptionsAndRefusesSymlinkOutPath() async throws {
    let parser = makeParser()
    let parsed = try parser.parse([
      "screenshot", "--profile", "work", "--tab", "t1",
      "--out", "/tmp/shot.jpg", "--full-page", "--ref", "@e5", "--snapshot-gen", "g3",
      "--format", "jpeg", "--quality", "85", "--inline",
    ])
    let request = try CLIArgumentParser.buildRPCRequest(from: parsed)
    #expect(request.method == .screenshot)
    // Single-writer ownership: CLI writes `--out` locally and NEVER sends `outPath` to server.
    #expect(request.params["outPath"] == nil)
    #expect(request.params["fullPage"] == .bool(true))
    #expect(request.params["ref"] == .string("@e5"))
    #expect(request.params["snapshotGen"] == .string("g3"))
    #expect(request.params["format"] == .string("jpeg"))
    #expect(request.params["quality"] == .int(85))
    #expect(request.params["inline"] == .bool(true))

    // --quality is rejected when --format png is specified
    do {
      _ = try parser.parse([
        "screenshot", "--profile", "work", "--tab", "t1", "--format", "png", "--quality", "80",
      ])
      Issue.record("Expected rejection for --format png --quality 80")
    } catch let error as CLIArgumentError {
      #expect(error.code == .invalidArgument)
      #expect(error.exitCode == .usageError)
    }

    // Real filesystem symlink refusal test (both live symlink and dangling symlink)
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("shaar-cli-shot-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let protectedTarget = tempDir.appendingPathComponent("protected.txt")
    try Data("DO-NOT-OVERWRITE".utf8).write(to: protectedTarget)

    let liveSymlink = tempDir.appendingPathComponent("out-live.png")
    try FileManager.default.createSymbolicLink(
      at: liveSymlink, withDestinationURL: protectedTarget)

    let danglingSymlink = tempDir.appendingPathComponent("out-dangling.png")
    let nonexistentTarget = tempDir.appendingPathComponent("must-not-be-created.png")
    try FileManager.default.createSymbolicLink(
      at: danglingSymlink, withDestinationURL: nonexistentTarget)

    #expect(throws: SafeFileWriteError.symlinkRefused(liveSymlink.path)) {
      try SafeFileWriter.writeNewFile(Data("png".utf8), to: liveSymlink.path)
    }
    #expect(try Data(contentsOf: protectedTarget) == Data("DO-NOT-OVERWRITE".utf8))

    #expect(throws: SafeFileWriteError.symlinkRefused(danglingSymlink.path)) {
      try SafeFileWriter.writeNewFile(Data("png".utf8), to: danglingSymlink.path)
    }
    #expect(!FileManager.default.fileExists(atPath: nonexistentTarget.path))

    // End-to-end runner test: refuses symlink --out BEFORE contacting server
    let serverCalled = CaptureBox<Bool>(false)
    let capturedStdout = CaptureBox<Data>(Data())
    let runner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          serverCalled.withLock { $0 = true }
          return .success(id: request.id, data: .object([:]))
        }
      },
      stdoutWriter: { data in capturedStdout.withLock { $0.append(data) } },
      stderrWriter: { _ in })

    let exitCode = await runner.run(arguments: [
      "screenshot", "--profile", "work", "--tab", "t1", "--out", danglingSymlink.path,
    ])
    #expect(exitCode == .policyRefused)
    #expect(exitCode.rawValue == 6)
    #expect(!serverCalled.withLock { $0 })
    let errorJSON = try #require(
      JSONSerialization.jsonObject(with: capturedStdout.withLock { $0 }) as? [String: Any])
    #expect(errorJSON["ok"] as? Bool == false)
    let errDict = try #require(errorJSON["error"] as? [String: Any])
    #expect(errDict["code"] as? String == AgentErrorCode.fileAccessRefused.rawValue)

    // Legitimate new output path writes private 0600 file from `untrusted` base64 and strips it when !inline
    let newOutPath = tempDir.appendingPathComponent("clean-shot.png").path
    let expectedCanonicalOut = try SafeFileWriter.canonicalizeNewOutputPath(newOutPath)
    let expectedBytes = Data([0x89, 0x50, 0x4E, 0x47])
    let cleanStdout = CaptureBox<Data>(Data())
    let cleanRunner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          #expect(request.params["outPath"] == nil)
          #expect(request.params["inline"] == .bool(true))
          return .success(
            id: request.id,
            data: .object(["format": .string("png")]),
            untrusted: .object([
              "pngBase64": .string(expectedBytes.base64EncodedString())
            ]))
        }
      },
      stdoutWriter: { data in cleanStdout.withLock { $0.append(data) } },
      stderrWriter: { _ in })

    let writeExit = await cleanRunner.run(arguments: [
      "screenshot", "--profile", "work", "--tab", "t1", "--out", newOutPath,
    ])
    #expect(writeExit == .ok)
    #expect(try Data(contentsOf: URL(fileURLWithPath: newOutPath)) == expectedBytes)
    var st = stat()
    #expect(Darwin.lstat(newOutPath, &st) == 0)
    #expect((st.st_mode & 0o777) == 0o600)
    let cleanJSON = try #require(
      JSONSerialization.jsonObject(with: cleanStdout.withLock { $0 }) as? [String: Any])
    let cleanData = try #require(cleanJSON["data"] as? [String: Any])
    #expect(cleanData["outputFile"] as? String == expectedCanonicalOut)
    #expect(cleanJSON["untrusted"] == nil)

    // Fail closed with .internalError when --out is requested but server returns missing/invalid base64
    let missingB64Out = tempDir.appendingPathComponent("missing-b64.png").path
    let missingB64Stdout = CaptureBox<Data>(Data())
    let missingB64Runner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          .success(id: request.id, data: .object(["format": .string("png")]))
        }
      },
      stdoutWriter: { data in missingB64Stdout.withLock { $0.append(data) } },
      stderrWriter: { _ in })
    let missingB64Exit = await missingB64Runner.run(arguments: [
      "screenshot", "--profile", "work", "--tab", "t1", "--out", missingB64Out,
    ])
    #expect(missingB64Exit == .internalError)
    #expect(!FileManager.default.fileExists(atPath: missingB64Out))

    // Restricted directories (including case variants and newly added entries) are refused
    let fakeHome = tempDir.appendingPathComponent("home", isDirectory: true)
    let places = AgentFilePlaceRule(
      homeFolder: fakeHome.path, temporaryFolder: FileManager.default.temporaryDirectory.path)
    let fakeSSH = fakeHome.appendingPathComponent(".ssh", isDirectory: true)
    let fakeDocker = fakeHome.appendingPathComponent(".docker", isDirectory: true)
    let fakeLaunchAgents = fakeHome.appendingPathComponent(
      "Library/LaunchAgents", isDirectory: true)
    let fakeGroupContainers = fakeHome.appendingPathComponent(
      "Library/Group Containers/group.example", isDirectory: true)
    let fakeContainers = fakeHome.appendingPathComponent(
      "Library/Containers/com.example.app", isDirectory: true)
    let fakeServices = fakeHome.appendingPathComponent("Library/Services", isDirectory: true)
    let fakeGitHooks = tempDir.appendingPathComponent("repo/.git/hooks", isDirectory: true)
    for dir in [
      fakeSSH, fakeDocker, fakeLaunchAgents, fakeGroupContainers, fakeContainers, fakeServices,
      fakeGitHooks,
    ] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    let restrictedTargets = [
      "/etc/shaar-shot.png",
      "/var/at/shaar-shot.png",
      "/private/var/at/shaar-shot.png",
      fakeSSH.appendingPathComponent("authorized_keys").path,
      fakeHome.appendingPathComponent(".SSH/authorized_keys").path,
      fakeDocker.appendingPathComponent("config.json").path,
      fakeLaunchAgents.appendingPathComponent("com.example.agent.plist").path,
      fakeHome.appendingPathComponent("LIBRARY/launchagents/com.example.agent.plist").path,
      fakeGroupContainers.appendingPathComponent("data.bin").path,
      fakeContainers.appendingPathComponent("data.bin").path,
      fakeServices.appendingPathComponent("evil.workflow").path,
      fakeHome.appendingPathComponent(".zshrc").path,
      fakeHome.appendingPathComponent(".ZLOGOUT").path,
      fakeHome.appendingPathComponent(".bash_login").path,
      fakeHome.appendingPathComponent(".bash_logout").path,
      fakeHome.appendingPathComponent(".zsh_history").path,
      fakeHome.appendingPathComponent(".bash_history").path,
      fakeHome.appendingPathComponent(".python_history").path,
      fakeHome.appendingPathComponent(".git-credentials").path,
      fakeHome.appendingPathComponent("Library/Application Support/1Password/vault.db").path,
      fakeHome.appendingPathComponent("Library/Application Support/1Password 4/vault.db").path,
      fakeHome.appendingPathComponent("Library/Application Support/1Password 7/vault.db").path,
      fakeHome.appendingPathComponent("Library/Mail/message.emlx").path,
      fakeHome.appendingPathComponent("Library/Messages/chat.db").path,
      tempDir.appendingPathComponent(".env").path,
      tempDir.appendingPathComponent(".env.local").path,
      tempDir.appendingPathComponent(".envrc").path,
      fakeGitHooks.appendingPathComponent("pre-commit").path,
    ]
    for target in restrictedTargets {
      #expect(throws: SafeFileWriteError.restrictedDirectoryRefused(target)) {
        try SafeFileWriter.validateNewOutputPath(target, places: places)
      }
      #expect(throws: SafeFileWriteError.restrictedDirectoryRefused(target)) {
        try SafeFileWriter.writeNewFile(
          Data("blocked".utf8), to: target, places: places)
      }
    }

    // Symlinked parent directory AND symlinked deeper ancestor are refused
    let innocentDir = tempDir.appendingPathComponent("innocent/sub", isDirectory: true)
    try FileManager.default.createDirectory(at: innocentDir, withIntermediateDirectories: true)
    let symlinkParent = tempDir.appendingPathComponent("parent-link")
    try FileManager.default.createSymbolicLink(
      at: symlinkParent, withDestinationURL: tempDir.appendingPathComponent("innocent"))
    let throughSymlinkParent = symlinkParent.appendingPathComponent("shot.png").path
    let throughSymlinkAncestor = symlinkParent.appendingPathComponent("sub/shot.png").path
    #expect(throws: SafeFileWriteError.symlinkRefused(throughSymlinkParent)) {
      try SafeFileWriter.writeNewFile(Data("blocked".utf8), to: throughSymlinkParent)
    }
    #expect(throws: SafeFileWriteError.symlinkRefused(throughSymlinkAncestor)) {
      try SafeFileWriter.writeNewFile(Data("blocked".utf8), to: throughSymlinkAncestor)
    }

    // Non-existent parent directory maps ENOENT -> .invalidPath (exit 2)
    let missingParentPath = tempDir.appendingPathComponent("does-not-exist/shot.png").path
    do {
      try SafeFileWriter.validateNewOutputPath(missingParentPath)
      Issue.record("Expected invalidPath for non-existent parent directory")
    } catch let error as SafeFileWriteError {
      #expect(error == .invalidPath(missingParentPath))
      #expect(error.agentErrorCode == .invalidArgument)
      #expect(error.agentErrorCode.exitCode == .usageError)
    }

    // Quarantine xattr applied when SafeFileWriter materializes a download file
    let quarantinedFile = tempDir.appendingPathComponent("downloaded.bin").path
    try SafeFileWriter.writeNewFile(
      Data("payload".utf8), to: quarantinedFile, applyQuarantine: true)
    var xattrBuf = [CChar](repeating: 0, count: 256)
    let xattrLen = Darwin.getxattr(
      quarantinedFile, "com.apple.quarantine", &xattrBuf, xattrBuf.count, 0, XATTR_NOFOLLOW)
    #expect(xattrLen > 0)
    let xattrValue = String(
      decoding: xattrBuf.prefix(Int(xattrLen)).map(UInt8.init(bitPattern:)),
      as: UTF8.self
    ).trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    #expect(xattrValue.hasPrefix("0081;"))
    #expect(xattrValue.contains(";Shaar;"))

    // download --save-as also enforces restricted-dir denylist and symlink refusal before RPC
    let downloadServerCalled = CaptureBox<Bool>(false)
    let downloadRunner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          downloadServerCalled.withLock { $0 = true }
          return .success(id: request.id, data: .object([:]))
        }
      },
      stdoutWriter: { _ in },
      stderrWriter: { _ in })

    let saveAsRestrictedExit = await downloadRunner.run(arguments: [
      "download", "--profile", "work", "--tab", "t1", "--wait", "--save-as", "/etc/evil.csv",
    ])
    #expect(saveAsRestrictedExit == .policyRefused)
    #expect(saveAsRestrictedExit.rawValue == 6)
    #expect(!downloadServerCalled.withLock { $0 })

    let saveAsSymlinkExit = await downloadRunner.run(arguments: [
      "download", "--profile", "work", "--tab", "t1", "--wait", "--save-as", danglingSymlink.path,
    ])
    #expect(saveAsSymlinkExit == .policyRefused)
    #expect(saveAsSymlinkExit.rawValue == 6)
    #expect(!downloadServerCalled.withLock { $0 })
  }

  @Test func downloadCommandSupportsListGetAndWaitModes() throws {
    let parser = makeParser()

    let listParsed = try parser.parse([
      "download", "--profile", "work", "--list", "--tab", "t1", "--limit", "5",
    ])
    let listReq = try CLIArgumentParser.buildRPCRequest(from: listParsed)
    #expect(listReq.method == .downloadsList)
    #expect(listReq.params["tabId"] == .string("t1"))
    #expect(listReq.params["limit"] == .int(5))

    let getParsed = try parser.parse(["download", "--profile", "work", "--id", "dl-42"])
    let getReq = try CLIArgumentParser.buildRPCRequest(from: getParsed)
    #expect(getReq.method == .downloadGet)
    #expect(getReq.params["downloadId"] == .string("dl-42"))

    let waitParsed = try parser.parse([
      "download", "--profile", "work", "--tab", "t1", "--wait", "--save-as", "/tmp/report.csv",
    ])
    let waitReq = try CLIArgumentParser.buildRPCRequest(from: waitParsed)
    #expect(waitReq.method == .downloadWait)
    #expect(waitReq.params["tabId"] == .string("t1"))
    #expect(waitReq.params["saveAs"] == .string("/tmp/report.csv"))

    // Conflicting modes rejected
    #expect(throws: CLIArgumentError.self) {
      _ = try parser.parse(["download", "--profile", "work", "--list", "--id", "dl-1"])
    }
    #expect(throws: CLIArgumentError.self) {
      _ = try parser.parse(["download", "--profile", "work", "--wait"])
    }
  }

  @Test func closeCommandMapsTabIdAndForce() throws {
    let parser = makeParser()
    let parsed = try parser.parse(["close", "--profile", "work", "--tab", "tab-7", "--force"])
    #expect(parsed.command == .close(tabId: "tab-7", force: true))
    let request = try CLIArgumentParser.buildRPCRequest(from: parsed)
    #expect(request.method == .closeTab)
    #expect(request.params["tabId"] == .string("tab-7"))
    #expect(request.params["force"] == .bool(true))
  }

  // MARK: - Profile Required, Duration Parsing, Invalid Flags, Formatting

  @Test func missingProfileOnProfileScopedCommandsExitsWithCode2() throws {
    let parser = makeParser(environment: [:])
    let profileScopedCommands: [[String]] = [
      ["tabs"],
      ["windows", "list"],
      ["open", "https://example.com"],
      ["snapshot", "--tab", "t1"],
      ["click", "@e1", "--tab", "t1", "--snapshot-gen", "g1"],
      ["fill", "@e1", "abc", "--tab", "t1", "--snapshot-gen", "g1"],
      ["press", "Enter", "--tab", "t1"],
      ["scroll", "down", "--tab", "t1"],
      ["wait", "--tab", "t1", "--load-state", "load"],
      ["upload", "@e1", "file.txt", "--tab", "t1", "--snapshot-gen", "g1"],
      ["screenshot", "--tab", "t1"],
      ["download", "--list"],
      ["close", "--tab", "t1"],
    ]

    for args in profileScopedCommands {
      do {
        _ = try parser.parse(args)
        Issue.record("Expected profileRequired error for \(args)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .profileRequired)
        #expect(error.exitCode == .usageError)
        #expect(error.exitCode.rawValue == 2)
      }
    }
  }

  @Test func environmentFallbacksAndFlagOverrides() throws {
    let parser = makeParser(environment: [
      "SHAAR_PROFILE": "env-profile",
      "SHAAR_TIMEOUT": "1500ms",
      "SHAAR_SOCKET": "/tmp/env.sock",
      "SHAAR_CHANNEL": "preview",
    ])
    let fromEnv = try parser.parse(["tabs"])
    #expect(fromEnv.global.profileSelector == "env-profile")
    #expect(fromEnv.global.timeout == .milliseconds(1500))
    #expect(fromEnv.global.socketPath == "/tmp/env.sock")
    #expect(fromEnv.global.channel == .preview)

    let overridden = try parser.parse([
      "--profile=cli-profile", "--timeout=5s", "--socket=/tmp/cli.sock", "--channel=stable",
      "tabs",
    ])
    #expect(overridden.global.profileSelector == "cli-profile")
    #expect(overridden.global.timeout == .seconds(5))
    #expect(overridden.global.socketPath == "/tmp/cli.sock")
    #expect(overridden.global.channel == .stable)
  }

  @Test func durationParserHandlesValidAndInvalidInputs() throws {
    #expect(CLIDurationParser.maxDurationMilliseconds == 300_000)
    #expect(try CLIDurationParser.parse("1ms") == .milliseconds(1))
    #expect(try CLIDurationParser.parse("1500ms") == .milliseconds(1500))
    #expect(try CLIDurationParser.parse("5s") == .milliseconds(5000))
    #expect(try CLIDurationParser.parse("1.5s") == .milliseconds(1500))
    #expect(try CLIDurationParser.parse("2m") == .milliseconds(120_000))
    #expect(try CLIDurationParser.parse("300000ms") == .milliseconds(300_000))
    #expect(try CLIDurationParser.parse("300s") == .milliseconds(300_000))
    #expect(try CLIDurationParser.parse("5m") == .milliseconds(300_000))
    #expect(CLIDurationParser.milliseconds(of: .seconds(600)) == 300_000)

    for invalid in [
      "", "0s", "0.5ms", "-5s", "10", "10h", "NaNs", "infs", "+5s",
      "300001ms", "300.1s", "301s", "5.01m", "6m", "1440m", "86400s", "86400000ms",
      "999999999m", "0x1p3s", "1e3s", "1E2ms", ".5s", "5.s", "1_000ms",
    ] {
      do {
        _ = try CLIDurationParser.parse(invalid)
        Issue.record("Expected invalid duration rejection for '\(invalid)'")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.exitCode == .usageError)
      }
    }

    // Exceeding 5m via CLI --timeout or SHAAR_TIMEOUT fails with invalidArgument.
    let parser = makeParser()
    #expect(
      try parser.parse(["--timeout", "5m", "status"]).global.timeout == .milliseconds(300_000))
    for overCapArgs in [
      ["--timeout", "6m", "status"],
      ["--timeout", "301s", "status"],
      ["wait", "--profile", "work", "--tab", "t1", "--text", "ok", "--timeout", "300001ms"],
    ] {
      do {
        _ = try parser.parse(overCapArgs)
        Issue.record("Expected over-cap timeout rejection for \(overCapArgs)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.exitCode == .usageError)
        #expect(error.message.contains("1ms to 5m"))
      }
    }
    let envOverCapParser = makeParser(environment: ["SHAAR_TIMEOUT": "6m"])
    #expect(throws: CLIArgumentError.self) {
      _ = try envOverCapParser.parse(["status"])
    }
  }

  @Test func unknownAndDisallowedFlagsExitWithCode2() throws {
    let parser = makeParser()
    let rejectedInvocations: [[String]] = [
      ["--unknown-flag", "status"],
      ["status", "--unknown-flag"],
      ["--token", "secret", "status"],
      ["status", "--probe-mode"],
      ["status", "--smoke-check"],
      ["tabs", "--profile", "work", "--channel", "nightly"],
    ]

    for args in rejectedInvocations {
      do {
        _ = try parser.parse(args)
        Issue.record("Expected invalidArgument error for \(args)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.exitCode == .usageError)
        #expect(error.exitCode.rawValue == 2)
      }
    }
  }

  @Test func jsonEnvelopeFormattingAndStderrOnlyDiagnostics() async throws {
    let response = AgentRPCResponse.success(
      id: .int(1),
      data: .object(["url": .string("https://example.com/a/b")]),
      untrusted: .object(["title": .string("Untrusted Page Title")]))
    let compact = try CLIOutputFormatter.formatResponse(response, pretty: false)
    let compactText = try #require(String(data: compact, encoding: .utf8))
    #expect(!compactText.contains("\n"))
    #expect(compactText.contains("https://example.com/a/b"))
    #expect(compactText.contains("Untrusted Page Title"))

    let pretty = try CLIOutputFormatter.formatResponse(response, pretty: true)
    let prettyText = try #require(String(data: pretty, encoding: .utf8))
    #expect(prettyText.contains("\n"))

    // Verify --verbose logs ONLY to stderr and keeps stdout valid JSON
    let capturedStdout = CaptureBox<Data>(Data())
    let capturedStderr = CaptureBox<String>("")
    let runner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          .success(id: request.id, data: .object(["app": .string("Shaar")]))
        }
      },
      stdoutWriter: { data in capturedStdout.withLock { $0.append(data) } },
      stderrWriter: { text in capturedStderr.withLock { $0.append(text) } })

    let exitCode = await runner.run(arguments: ["--verbose", "status"])
    #expect(exitCode == .ok)
    #expect(!capturedStderr.withLock { $0 }.isEmpty)
    let stdoutObj = try #require(
      JSONSerialization.jsonObject(with: capturedStdout.withLock { $0 }) as? [String: Any])
    #expect(stdoutObj["ok"] as? Bool == true)
    #expect((stdoutObj["data"] as? [String: Any])?["app"] as? String == "Shaar")
  }

  // MARK: - Adversarial Parser, Stdin, Transport Margin, and Anti-Enumeration Tests

  @Test func duplicateFlagsFlagInjectionEndOfOptionsAndNulGuardsAreEnforced() throws {
    let parser = makeParser(environment: ["SHAAR_PROFILE": "env-profile"])

    // Duplicate explicit value flags rejected (both global and subcommand)
    let duplicateCases: [[String]] = [
      ["--profile", "a", "--profile", "b", "tabs"],
      ["--profile", "a", "tabs", "--profile", "b"],
      ["--socket", "/tmp/a.sock", "--socket", "/tmp/b.sock", "status"],
      ["--channel", "stable", "--channel", "preview", "status"],
      ["--timeout", "1s", "--timeout", "2s", "status"],
      ["tabs", "--profile", "a", "--window", "w1", "--window", "w2"],
      ["snapshot", "--profile", "a", "--tab", "t1", "--tab", "t2"],
      [
        "screenshot", "--profile", "a", "--tab", "t1", "--out", "/tmp/a.png", "--out", "/tmp/b.png",
      ],
      ["screenshot", "--profile", "a", "--tab", "t1", "--format", "png", "--format", "jpeg"],
      ["screenshot", "--profile", "a", "--tab", "t1", "--quality", "80", "--quality", "90"],
      [
        "click", "@e1", "--profile", "a", "--tab", "t1", "--snapshot-gen", "g1", "--snapshot-gen",
        "g2",
      ],
      ["download", "--profile", "a", "--id", "d1", "--id", "d2"],
      [
        "download", "--profile", "a", "--tab", "t1", "--wait", "--save-as", "/tmp/a", "--save-as",
        "/tmp/b",
      ],
    ]
    for args in duplicateCases {
      do {
        _ = try parser.parse(args)
        Issue.record("Expected duplicate flag rejection for \(args)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.exitCode == .usageError)
      }
    }

    // Space-separated flag injection rejected; inline --flag=-value accepted
    let injectionCases: [[String]] = [
      ["tabs", "--profile", "--window"],
      ["tabs", "--profile", "-h"],
      ["tabs", "--profile", "--"],
      ["snapshot", "--profile", "work", "--tab", "--interactive-only"],
      ["screenshot", "--profile", "work", "--tab", "t1", "--out", "--full-page"],
      ["wait", "--profile", "work", "--tab", "t1", "--selector", "--"],
    ]
    for args in injectionCases {
      do {
        _ = try parser.parse(args)
        Issue.record("Expected flag-injection rejection for \(args)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.exitCode == .usageError)
      }
    }

    // Raw `--profile -secret` value is NEVER echoed in error message or hint.
    do {
      _ = try parser.parse(["tabs", "--profile", "-secret-profile-name"])
      Issue.record("Expected rejection for space-separated dash profile")
    } catch let error as CLIArgumentError {
      #expect(error.code == .invalidArgument)
      #expect(!error.message.contains("-secret-profile-name"))
      #expect(!(error.hint ?? "").contains("-secret-profile-name"))
    }

    // Inline --flag=-value works cleanly and does NOT trigger help on `-h`
    let literalDashWait = try parser.parse([
      "wait", "--profile=-dash-profile", "--tab", "t1", "--text=-h",
    ])
    #expect(literalDashWait.global.profileSelector == "-dash-profile")
    #expect(
      literalDashWait.command
        == .wait(
          tabId: "t1", selector: nil, text: "-h", url: nil, loadState: nil, state: nil,
          timeout: nil))

    // `--` before subcommand propagates endOfOptions = true so `-h` is NOT treated as help
    do {
      _ = try parser.parse(["--", "status", "-h"])
      Issue.record("Expected unexpected positional '-h' after '-- status'")
    } catch let error as CLIArgumentError {
      #expect(error.code == .invalidArgument)
    }

    // `--` inside subcommand treats `-h` as positional fill value, NOT help
    let dashFill = try parser.parse([
      "fill", "@e1", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1", "--", "-h",
    ])
    #expect(
      dashFill.command
        == .fill(
          ref: "@e1", tabId: "t1", snapshotGen: "g1", valueSource: .inline("-h"), append: false))

    // Explicit empty/whitespace --profile and NUL bytes rejected with exit 2
    for badArgs in [
      ["status", "--profile", ""],
      ["status", "--profile="],
      ["status", "--profile", "   "],
      ["tabs", "--profile", "bad\0profile"],
      ["fill", "@e1", "hello\0world", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1"],
    ] {
      do {
        _ = try parser.parse(badArgs)
        Issue.record("Expected rejection for \(badArgs)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.exitCode == .usageError)
      }
    }

    // Sanity upper bounds on positive integer flags
    for overLimitArgs in [
      ["snapshot", "--profile", "work", "--tab", "t1", "--max-bytes", "999999999"],
      ["windows", "create", "--profile", "work", "--width", "99999"],
      ["windows", "create", "--profile", "work", "--height", "99999"],
      ["scroll", "down", "--profile", "work", "--tab", "t1", "--amount", "999999"],
      ["download", "--profile", "work", "--list", "--limit", "50000"],
    ] {
      do {
        _ = try parser.parse(overLimitArgs)
        Issue.record("Expected upper-bound rejection for \(overLimitArgs)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.exitCode == .usageError)
      }
    }
  }

  @Test func stdinReaderEnforcesSizeLimitUTF8NulAndPollTimeout() throws {
    // Helper to create a POSIX pipe and write bytes into it before closing the write end.
    func readFromPipe(_ bytes: Data, maxBytes: Int = ShaarCLIRunner.maxStdinBytes) throws -> String
    {
      var fds: [Int32] = [-1, -1]
      #expect(Darwin.pipe(&fds) == 0)
      let readFD = fds[0]
      let writeFD = fds[1]
      defer { _ = Darwin.close(readFD) }

      DispatchQueue.global(qos: .userInitiated).async {
        bytes.withUnsafeBytes { rawBuffer in
          guard let base = rawBuffer.baseAddress else { return }
          var offset = 0
          while offset < rawBuffer.count {
            let n = Darwin.write(writeFD, base.advanced(by: offset), rawBuffer.count - offset)
            if n > 0 {
              offset += n
            } else if n < 0 && errno == EINTR {
              continue
            } else {
              break
            }
          }
        }
        _ = Darwin.close(writeFD)
      }

      return try ShaarCLIRunner.readStdin(
        from: readFD,
        deadline: ContinuousClock.now.advanced(by: .seconds(5)),
        maxBytes: maxBytes)
    }

    // 1. Valid UTF-8 succeeds
    #expect(try readFromPipe(Data("hello-secret".utf8)) == "hello-secret")

    // 2. > 1 MiB rejected with .tooLarge
    let oversized = Data(repeating: 0x41, count: ShaarCLIRunner.maxStdinBytes + 1)
    #expect(throws: CLIStdinError.tooLarge(maxBytes: ShaarCLIRunner.maxStdinBytes)) {
      _ = try readFromPipe(oversized)
    }

    // 3. Invalid UTF-8 rejected with .invalidUTF8
    #expect(throws: CLIStdinError.invalidUTF8) {
      _ = try readFromPipe(Data([0xFF, 0xFE, 0xFD]))
    }

    // 4. NUL byte rejected with .containsNULByte
    #expect(throws: CLIStdinError.containsNULByte) {
      _ = try readFromPipe(Data([0x61, 0x00, 0x62]))
    }

    // 5. Open stalled pipe hits poll() deadline -> .timeout
    var stalledFDs: [Int32] = [-1, -1]
    #expect(Darwin.pipe(&stalledFDs) == 0)
    defer {
      _ = Darwin.close(stalledFDs[0])
      _ = Darwin.close(stalledFDs[1])
    }
    #expect(throws: CLIStdinError.timeout) {
      _ = try ShaarCLIRunner.readStdin(
        from: stalledFDs[0],
        deadline: ContinuousClock.now.advanced(by: .milliseconds(80)))
    }
  }

  @Test func transportTimeoutMarginAndProfileDisabledAntiEnumerationParity() async throws {
    let observedTimeouts = CaptureBox<[Duration]>([])
    let runner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, timeout in
          observedTimeouts.withLock { $0.append(timeout) }
          return .success(id: request.id, data: .object([:]))
        }
      },
      stdoutWriter: { _ in },
      stderrWriter: { _ in })

    _ = await runner.run(arguments: [
      "--timeout", "3s", "wait", "--profile", "work", "--tab", "t1", "--load-state", "load",
    ])
    _ = await runner.run(arguments: [
      "--timeout", "4s", "open", "https://example.com", "--profile", "work",
    ])
    _ = await runner.run(arguments: [
      "--timeout", "4s", "click", "@e1", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
    ])
    _ = await runner.run(arguments: [
      "--timeout", "5s", "download", "--profile", "work", "--tab", "t1", "--wait",
    ])
    _ = await runner.run(arguments: ["--timeout", "3s", "status"])
    // Interactive profile-scoped commands without --timeout allow >= 125s for 120s approval prompts
    _ = await runner.run(arguments: ["tabs", "--profile", "work"])
    _ = await runner.run(arguments: [
      "click", "@e1", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
    ])
    // --no-prompt and non-profile-scoped commands keep the 30s default (+2s margin where applicable)
    _ = await runner.run(arguments: ["tabs", "--profile", "work", "--no-prompt"])
    _ = await runner.run(arguments: [
      "click", "@e1", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1", "--no-prompt",
    ])
    _ = await runner.run(arguments: ["status"])

    let recorded = observedTimeouts.withLock { $0 }
    #expect(
      recorded == [
        .seconds(5),
        .seconds(6),
        .seconds(6),
        .seconds(7),
        .seconds(3),
        .seconds(125),
        .seconds(127),
        .seconds(30),
        .seconds(32),
        .seconds(30),
      ])

    // Anti-enumeration: profileDisabled maps to exit 4 (.notFound) AND normalizes stdout JSON
    // to AgentProfileSelectionError.profileUnavailableWireError (code: profileNotFound, fixed
    // message/hint, details: nil), identical to profileNotFound.
    #expect(ShaarCLIRunner.exitCode(for: .profileDisabled) == .notFound)
    #expect(ShaarCLIRunner.exitCode(for: .profileNotFound) == .notFound)

    let disabledStdout = CaptureBox<Data>(Data())
    let disabledRunner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          .failure(
            id: request.id,
            code: .profileDisabled,
            message: "Profile 'hidden' is disabled in settings.",
            hint: "Leaked internal hint",
            details: ["profileId": .string("secret-uuid")])
        }
      },
      stdoutWriter: { data in disabledStdout.withLock { $0.append(data) } },
      stderrWriter: { _ in })
    let disabledExit = await disabledRunner.run(arguments: ["tabs", "--profile", "hidden"])
    #expect(disabledExit == .notFound)
    #expect(disabledExit.rawValue == 4)

    let disabledJSON = try #require(
      JSONSerialization.jsonObject(with: disabledStdout.withLock { $0 }) as? [String: Any])
    #expect(disabledJSON["ok"] as? Bool == false)
    let disabledError = try #require(disabledJSON["error"] as? [String: Any])
    #expect(disabledError["code"] as? String == AgentErrorCode.profileNotFound.rawValue)
    #expect(
      disabledError["message"] as? String
        == AgentProfileSelectionError.profileUnavailableWireError.message)
    #expect(
      disabledError["hint"] as? String
        == AgentProfileSelectionError.profileUnavailableWireError.hint)
    #expect(disabledError["retryable"] as? Bool == false)
    #expect(disabledError["details"] == nil)

    let notFoundStdout = CaptureBox<Data>(Data())
    let notFoundRunner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          AgentRPCResponse(
            schemaVersion: AgentProtocolConstants.schemaVersion,
            id: request.id,
            ok: false,
            error: AgentProfileSelectionError.profileUnavailableWireError)
        }
      },
      stdoutWriter: { data in notFoundStdout.withLock { $0.append(data) } },
      stderrWriter: { _ in })
    let notFoundExit = await notFoundRunner.run(arguments: ["tabs", "--profile", "missing"])
    #expect(notFoundExit == disabledExit)
    #expect(disabledStdout.withLock { $0 } == notFoundStdout.withLock { $0 })

    // Defense-in-depth: direct CLIOutputFormatter calls also normalize `.profileDisabled`.
    let rawDisabledError = AgentRPCError(
      code: .profileDisabled,
      message: "Direct disabled message",
      hint: "Direct leaked hint",
      details: ["profileId": .string("direct-secret")])
    let directDisabledErrorBytes = try CLIOutputFormatter.formatError(
      rawDisabledError, pretty: false)
    let directNotFoundErrorBytes = try CLIOutputFormatter.formatError(
      AgentProfileSelectionError.profileUnavailableWireError, pretty: false)
    #expect(directDisabledErrorBytes == directNotFoundErrorBytes)

    let rawDisabledResponse = AgentRPCResponse(
      schemaVersion: AgentProtocolConstants.schemaVersion,
      id: .int(1),
      ok: false,
      error: rawDisabledError)
    let directDisabledResponseBytes = try CLIOutputFormatter.formatResponse(
      rawDisabledResponse, pretty: false)
    #expect(directDisabledResponseBytes == directNotFoundErrorBytes)

    // Relative download --save-as is canonicalized to an absolute path before RPC
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("shaar-cli-rel-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let capturedSaveAs = CaptureBox<String?>(nil)
    let relRunner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          if case .string(let path) = request.params["saveAs"] {
            capturedSaveAs.withLock { $0 = path }
          }
          return .success(id: request.id, data: .object([:]))
        }
      },
      stdoutWriter: { _ in },
      stderrWriter: { _ in })
    let absTarget = tempDir.appendingPathComponent("report.csv").path
    let expectedCanonicalSaveAs = try SafeFileWriter.canonicalizeNewOutputPath(absTarget)
    let relExit = await relRunner.run(arguments: [
      "download", "--profile", "work", "--tab", "t1", "--wait", "--save-as", absTarget,
    ])
    #expect(relExit == .ok)
    #expect(capturedSaveAs.withLock { $0 } == expectedCanonicalSaveAs)

    // CLI download --wait --save-as materializes untrusted.dataBase64 and fails closed on malformed.
    let writtenBytes = CaptureBox<Data?>(nil)
    let untrustedRunner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          .success(
            id: request.id,
            data: .object(["downloadId": .string("dl-cli-u")]),
            untrusted: .object([
              "dataBase64": .string(Data("cli-untrusted-dl".utf8).base64EncodedString())
            ]))
        }
      },
      stdoutWriter: { _ in },
      stderrWriter: { _ in },
      downloadFileWriter: { data, _ in writtenBytes.withLock { $0 = data } })
    let okDownloadExit = await untrustedRunner.run(arguments: [
      "download", "--profile", "work", "--tab", "t1", "--wait", "--save-as",
      tempDir.appendingPathComponent("untrusted.bin").path,
    ])
    #expect(okDownloadExit == .ok)
    #expect(writtenBytes.withLock { $0 } == Data("cli-untrusted-dl".utf8))

    let malformedDownloadStdout = CaptureBox<Data>(Data())
    let malformedRunner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          .success(
            id: request.id,
            data: .object(["downloadId": .string("dl-cli-bad")]),
            untrusted: .object(["dataBase64": .string("!!!bad-b64!!!")]))
        }
      },
      stdoutWriter: { data in malformedDownloadStdout.withLock { $0.append(data) } },
      stderrWriter: { _ in },
      downloadFileWriter: { _, _ in Issue.record("Writer must not run on malformed base64") })
    let badDownloadExit = await malformedRunner.run(arguments: [
      "download", "--profile", "work", "--tab", "t1", "--wait", "--save-as",
      tempDir.appendingPathComponent("malformed.bin").path,
    ])
    #expect(badDownloadExit == .internalError)
    let badObj = try #require(
      JSONSerialization.jsonObject(with: malformedDownloadStdout.withLock { $0 }) as? [String: Any])
    #expect(badObj["ok"] as? Bool == false)
  }

  @Test func downloadMaterializationInspectsUntrustedAndDataAndFailsClosedOnBadBase64() async throws
  {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("shaar-cli-dl-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. Valid inline base64 in `response.untrusted` materializes quarantined file & strips payload
    let untrustedOut = tempDir.appendingPathComponent("from-untrusted.csv").path
    let expectedUntrustedCanonical = try SafeFileWriter.canonicalizeNewOutputPath(untrustedOut)
    let csvBytes = Data("a,b\n1,2\n".utf8)
    let untrustedStdout = CaptureBox<Data>(Data())
    let untrustedRunner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          .success(
            id: request.id,
            data: .object(["filename": .string("from-untrusted.csv")]),
            untrusted: .object([
              "dataBase64": .string(csvBytes.base64EncodedString())
            ]))
        }
      },
      stdoutWriter: { data in untrustedStdout.withLock { $0.append(data) } },
      stderrWriter: { _ in })
    let untrustedExit = await untrustedRunner.run(arguments: [
      "download", "--profile", "work", "--tab", "t1", "--wait", "--save-as", untrustedOut,
    ])
    #expect(untrustedExit == .ok)
    #expect(try Data(contentsOf: URL(fileURLWithPath: untrustedOut)) == csvBytes)
    let untrustedJSON = try #require(
      JSONSerialization.jsonObject(with: untrustedStdout.withLock { $0 }) as? [String: Any])
    let untrustedData = try #require(untrustedJSON["data"] as? [String: Any])
    #expect(untrustedData["outputFile"] as? String == expectedUntrustedCanonical)
    #expect(untrustedJSON["untrusted"] == nil)

    // 2. Valid inline `contentBase64` in `response.data` also materializes cleanly
    let dataOut = tempDir.appendingPathComponent("from-data.txt").path
    let txtBytes = Data("hello download".utf8)
    let dataStdout = CaptureBox<Data>(Data())
    let dataRunner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          .success(
            id: request.id,
            data: .object(["contentBase64": .string(txtBytes.base64EncodedString())]))
        }
      },
      stdoutWriter: { data in dataStdout.withLock { $0.append(data) } },
      stderrWriter: { _ in })
    let dataExit = await dataRunner.run(arguments: [
      "download", "--profile", "work", "--tab", "t1", "--wait", "--save-as", dataOut,
    ])
    #expect(dataExit == .ok)
    #expect(try Data(contentsOf: URL(fileURLWithPath: dataOut)) == txtBytes)

    // 3. Malformed base64 in `response.untrusted` fails closed with .internalError
    let badUntrustedOut = tempDir.appendingPathComponent("bad-untrusted.bin").path
    let badUntrustedStdout = CaptureBox<Data>(Data())
    let badUntrustedRunner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          .success(
            id: request.id,
            data: .object([:]),
            untrusted: .object(["dataBase64": .string("!!!not-valid-base64!!!")]))
        }
      },
      stdoutWriter: { data in badUntrustedStdout.withLock { $0.append(data) } },
      stderrWriter: { _ in })
    let badUntrustedExit = await badUntrustedRunner.run(arguments: [
      "download", "--profile", "work", "--tab", "t1", "--wait", "--save-as", badUntrustedOut,
    ])
    #expect(badUntrustedExit == .internalError)
    #expect(!FileManager.default.fileExists(atPath: badUntrustedOut))
    let badUntrustedJSON = try #require(
      JSONSerialization.jsonObject(with: badUntrustedStdout.withLock { $0 }) as? [String: Any])
    #expect((badUntrustedJSON["error"] as? [String: Any])?["code"] as? String == "internalError")

    // 4. Malformed base64 in `response.data` fails closed with .internalError
    let badDataOut = tempDir.appendingPathComponent("bad-data.bin").path
    let badDataRunner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in
          .success(
            id: request.id,
            data: .object(["contentBase64": .string("***malformed***")]))
        }
      },
      stdoutWriter: { _ in },
      stderrWriter: { _ in })
    let badDataExit = await badDataRunner.run(arguments: [
      "download", "--profile", "work", "--tab", "t1", "--wait", "--save-as", badDataOut,
    ])
    #expect(badDataExit == .internalError)
    #expect(!FileManager.default.fileExists(atPath: badDataOut))
  }

  @Test func helpUsageVersionPrettyBadEnvVarsAndMissingFlagHints() async throws {
    // 1. Global usageText documents subcommand flags and avoids misleading "sensitive text" wording
    #expect(!CLIArgumentParser.usageText.lowercased().contains("sensitive text"))
    #expect(CLIArgumentParser.usageText.contains("printf '%s'"))
    #expect(CLIArgumentParser.usageText.contains("--snapshot-gen"))

    // 2. Subcommand --help prints subcommand-specific flags (including screenshot & fill)
    let screenshotHelpOut = CaptureBox<Data>(Data())
    let helpRunner = ShaarCLIRunner(
      environment: [
        "SHAAR_TIMEOUT": "bad-duration",
        "SHAAR_CHANNEL": "invalid-channel",
        "SHAAR_PROFILE": "bad\0profile",
      ],
      stdoutWriter: { data in screenshotHelpOut.withLock { $0.append(data) } },
      stderrWriter: { _ in })

    let screenshotHelpExit = await helpRunner.run(arguments: ["screenshot", "--help"])
    #expect(screenshotHelpExit == .ok)
    let screenshotHelpText = try #require(
      String(data: screenshotHelpOut.withLock { $0 }, encoding: .utf8))
    #expect(screenshotHelpText.contains("--profile"))
    #expect(screenshotHelpText.contains("--out"))
    #expect(screenshotHelpText.contains("--quality"))

    let fillHelpOut = CaptureBox<Data>(Data())
    let fillHelpRunner = ShaarCLIRunner(
      environment: ["SHAAR_TIMEOUT": "not-a-duration"],
      stdoutWriter: { data in fillHelpOut.withLock { $0.append(data) } },
      stderrWriter: { _ in })
    let fillHelpExit = await fillHelpRunner.run(arguments: ["fill", "--help"])
    #expect(fillHelpExit == .ok)
    let fillHelpText = try #require(String(data: fillHelpOut.withLock { $0 }, encoding: .utf8))
    #expect(!fillHelpText.lowercased().contains("sensitive text"))
    #expect(fillHelpText.contains("printf '%s'"))
    #expect(fillHelpText.lowercased().contains("refused"))

    // 3. Global --help and --version --pretty work even with bad env vars
    let versionOut = CaptureBox<Data>(Data())
    let versionRunner = ShaarCLIRunner(
      environment: ["SHAAR_TIMEOUT": "bad", "SHAAR_CHANNEL": "bad"],
      stdoutWriter: { data in versionOut.withLock { $0.append(data) } },
      stderrWriter: { _ in })
    let versionExit = await versionRunner.run(arguments: ["--version", "--pretty"])
    #expect(versionExit == .ok)
    let versionText = try #require(String(data: versionOut.withLock { $0 }, encoding: .utf8))
    #expect(versionText.contains("\n  "))
    let versionObj = try #require(
      JSONSerialization.jsonObject(with: versionOut.withLock { $0 }) as? [String: Any])
    #expect(versionObj["ok"] as? Bool == true)

    // 4. --version rejects trailing invalid flags and extra arguments
    let parser = makeParser(environment: ["SHAAR_TIMEOUT": "bad"])
    #expect(try parser.parse(["--help"]).command == .help(command: nil))
    #expect(try parser.parse(["click", "--help"]).command == .help(command: "click"))
    let prettyVersion = try parser.parse(["--version", "--pretty"])
    #expect(prettyVersion.command == .version)
    #expect(prettyVersion.global.pretty)

    for badVersion in [
      ["--version", "--bogus"],
      ["--version", "status"],
      ["--version", "--pretty=true"],
      ["--version=1"],
    ] {
      do {
        _ = try parser.parse(badVersion)
        Issue.record("Expected invalidArgument for \(badVersion)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.exitCode == .usageError)
      }
    }

    for badHelp in [
      ["--help=foo"],
      ["-h=foo"],
      ["status", "--help=foo"],
      ["click", "-h=bar"],
      ["--version", "--help=foo"],
    ] {
      do {
        _ = try parser.parse(badHelp)
        Issue.record("Expected invalidArgument for \(badHelp)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.exitCode == .usageError)
        #expect(error.message.contains("does not accept a value"))
      }
    }

    // 5. Missing --tab and --snapshot-gen errors include actionable hints
    let cleanParser = makeParser()
    for missingFlagArgs in [
      ["snapshot", "--profile", "work"],
      ["click", "@e1", "--profile", "work", "--tab", "t1"],
      ["scroll", "@e1", "--profile", "work", "--tab", "t1"],
      ["press", "Enter", "--profile", "work", "--tab", "t1", "--ref", "@e1"],
      ["download", "--profile", "work", "--wait"],
    ] {
      do {
        _ = try cleanParser.parse(missingFlagArgs)
        Issue.record("Expected missing flag error for \(missingFlagArgs)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        let hint = try #require(error.hint)
        #expect(!hint.isEmpty)
      }
    }
  }

  @Test func fillEnforcesMaxUTF8ByteCapOnInlineAndStdinValues() async throws {
    #expect(CLIArgumentParser.maxFillValueUTF8Bytes == 1_048_576)
    #expect(ShaarCLIRunner.maxStdinBytes == CLIArgumentParser.maxFillValueUTF8Bytes)

    let parser = makeParser()
    let exactLimitValue = String(repeating: "a", count: CLIArgumentParser.maxFillValueUTF8Bytes)
    let exactParsed = try parser.parse([
      "fill", "@e10", exactLimitValue,
      "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
    ])
    let exactRequest = try CLIArgumentParser.buildRPCRequest(from: exactParsed)
    #expect(exactRequest.params["value"] == .string(exactLimitValue))

    // One byte over the 1 MiB limit rejected during parsing.
    let overASCII = String(repeating: "a", count: CLIArgumentParser.maxFillValueUTF8Bytes + 1)
    do {
      _ = try parser.parse([
        "fill", "@e10", overASCII,
        "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
      ])
      Issue.record("Expected inline fill byte cap rejection")
    } catch let error as CLIArgumentError {
      #expect(error.code == .invalidArgument)
      #expect(error.exitCode == .usageError)
    }

    // Multi-byte UTF-8 value with fewer than 1 MiB characters but > 1 MiB UTF-8 bytes is rejected.
    let overMultiByte = String(
      repeating: "é", count: (CLIArgumentParser.maxFillValueUTF8Bytes / 2) + 1)
    #expect(overMultiByte.count < CLIArgumentParser.maxFillValueUTF8Bytes)
    #expect(overMultiByte.utf8.count > CLIArgumentParser.maxFillValueUTF8Bytes)
    do {
      _ = try parser.parse([
        "fill", "@e10", overMultiByte,
        "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
      ])
      Issue.record("Expected multi-byte UTF-8 inline fill rejection")
    } catch let error as CLIArgumentError {
      #expect(error.code == .invalidArgument)
      #expect(error.exitCode == .usageError)
    }

    // Defense-in-depth: buildRPCRequest enforces the 1 MiB cap on both .inline and .stdin.
    let manualInline = CLIParsedInvocation(
      global: CLIGlobalOptions(profileSelector: "work"),
      command: .fill(
        ref: "@e10", tabId: "t1", snapshotGen: "g1", valueSource: .inline(overASCII),
        append: false))
    #expect(throws: CLIArgumentError.self) {
      _ = try CLIArgumentParser.buildRPCRequest(from: manualInline)
    }

    let manualStdin = CLIParsedInvocation(
      global: CLIGlobalOptions(profileSelector: "work"),
      command: .fill(
        ref: "@e10", tabId: "t1", snapshotGen: "g1", valueSource: .stdin, append: false))
    #expect(throws: CLIArgumentError.self) {
      _ = try CLIArgumentParser.buildRPCRequest(from: manualStdin, stdinValue: overASCII)
    }

    // Defense-in-depth: ShaarCLIRunner enforces maxStdinBytes on custom stdinReader too.
    let runner = ShaarCLIRunner(
      environment: [:],
      clientFactory: { _ in
        FakeRPCClient { request, _ in .success(id: request.id, data: .object([:])) }
      },
      stdinReader: { overASCII },
      stdoutWriter: { _ in },
      stderrWriter: { _ in })
    let runnerExit = await runner.run(arguments: [
      "fill", "@e10", "--value-stdin", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
    ])
    #expect(runnerExit == .usageError)
  }

  @Test func waitRejectsControlCharsBiDiOverridesAndOversizedArguments() throws {
    let parser = makeParser()

    // Valid selectors, Unicode text (including Hebrew/Arabic/CJK), and URL patterns remain accepted.
    let validParsed = try parser.parse([
      "wait", "--profile", "work", "--tab", "t1",
      "--selector", "div.card > button[data-testid='submit']:not([disabled])",
      "--text", "שלום مرحبا 完了 Complete",
      "--url", "https://example.com/search?q=hello%20world&page=2#results",
    ])
    let validRequest = try CLIArgumentParser.buildRPCRequest(from: validParsed)
    #expect(validRequest.method == .wait)

    // Exact boundary lengths accepted.
    let maxSelector = String(repeating: "a", count: CLIArgumentParser.maxWaitSelectorUTF8Bytes)
    let maxText = String(repeating: "b", count: CLIArgumentParser.maxWaitTextUTF8Bytes)
    let maxURL =
      "https://example.com/"
      + String(
        repeating: "c", count: CLIArgumentParser.maxWaitURLUTF8Bytes - 20)
    #expect(maxURL.utf8.count == CLIArgumentParser.maxWaitURLUTF8Bytes)
    _ = try parser.parse([
      "wait", "--profile", "work", "--tab", "t1",
      "--selector", maxSelector, "--text", maxText, "--url", maxURL,
    ])

    // Oversized selector, text, and url rejected.
    let oversizedCases: [[String]] = [
      [
        "wait", "--profile", "work", "--tab", "t1",
        "--selector", String(repeating: "a", count: CLIArgumentParser.maxWaitSelectorUTF8Bytes + 1),
      ],
      [
        "wait", "--profile", "work", "--tab", "t1",
        "--text", String(repeating: "b", count: CLIArgumentParser.maxWaitTextUTF8Bytes + 1),
      ],
      [
        "wait", "--profile", "work", "--tab", "t1",
        "--url", String(repeating: "c", count: CLIArgumentParser.maxWaitURLUTF8Bytes + 1),
      ],
    ]
    for args in oversizedCases {
      do {
        _ = try parser.parse(args)
        Issue.record("Expected length cap rejection for wait flag")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.exitCode == .usageError)
      }
    }

    // C0/C1 control characters and BiDi overrides/isolates/marks rejected across --selector, --text, --url.
    let badPayloads: [String] = [
      "ok\rbad",
      "ok\nbad",
      "ok\tbad",
      "ok\u{1B}[31mbad",
      "ok\u{7F}bad",
      "ok\u{85}bad",
      "ok\u{9B}31mbad",
      "ok\u{2028}bad",
      "ok\u{2029}bad",
      "ok\u{202E}bad",
      "ok\u{202D}bad",
      "ok\u{202A}bad",
      "ok\u{202B}bad",
      "ok\u{202C}bad",
      "ok\u{2066}bad",
      "ok\u{2067}bad",
      "ok\u{2068}bad",
      "ok\u{2069}bad",
      "ok\u{200E}bad",
      "ok\u{200F}bad",
      "ok\u{061C}bad",
      "\u{202E}",
    ]
    for flag in ["--selector", "--text", "--url"] {
      for payload in badPayloads {
        do {
          _ = try parser.parse([
            "wait", "--profile", "work", "--tab", "t1", flag, payload,
          ])
          Issue.record(
            "Expected control/BiDi rejection for \(flag) payload \(payload.debugDescription)")
        } catch let error as CLIArgumentError {
          #expect(error.code == .invalidArgument)
          #expect(error.exitCode == .usageError)
        }
      }
    }

    // Defense-in-depth: buildRPCRequest rejects control/BiDi/oversized wait fields directly.
    let manualBadWait = CLIParsedInvocation(
      global: CLIGlobalOptions(profileSelector: "work"),
      command: .wait(
        tabId: "t1", selector: "#done\u{202E}", text: nil, url: nil, loadState: nil, state: nil,
        timeout: nil))
    #expect(throws: CLIArgumentError.self) {
      _ = try CLIArgumentParser.buildRPCRequest(from: manualBadWait)
    }
  }

  @Test func commandModifierCheckStripsZeroWidthAndAppliesNFKC() throws {
    let parser = makeParser()

    let bypassedPressInvocations: [[String]] = [
      // Zero-width and invisible character smuggling inside key tokens
      ["press", "M\u{200B}eta+Enter", "--profile", "work", "--tab", "t1"],
      ["press", "C\u{00AD}md+c", "--profile", "work", "--tab", "t1"],
      ["press", "Com\u{FEFF}mand+v", "--profile", "work", "--tab", "t1"],
      ["press", "M\u{200C}e\u{200D}t\u{2060}a", "--profile", "work", "--tab", "t1"],
      ["press", "C\u{202E}md+Enter", "--profile", "work", "--tab", "t1"],
      ["press", "M\u{FE0F}eta", "--profile", "work", "--tab", "t1"],
      ["press", "Cmd\u{E0020}+q", "--profile", "work", "--tab", "t1"],
      ["press", "M\u{034F}eta", "--profile", "work", "--tab", "t1"],
      ["press", "C\u{00AD}ontrolOrM\u{200B}eta+c", "--profile", "work", "--tab", "t1"],
      ["press", "Ctrl\u{200D}OrMeta+v", "--profile", "work", "--tab", "t1"],
      ["press", "L\u{200B}Cmd+q", "--profile", "work", "--tab", "t1"],
      ["press", "R\u{200B}Meta+w", "--profile", "work", "--tab", "t1"],
      // NFKC fullwidth, mathematical alphanumeric, superscript, and fullwidth separators
      ["press", "Ｍｅｔａ+Enter", "--profile", "work", "--tab", "t1"],
      ["press", "Ｃｍｄ＋c", "--profile", "work", "--tab", "t1"],
      ["press", "Ｍｅｔａ－Enter", "--profile", "work", "--tab", "t1"],
      ["press", "Ｃｏｍｍａｎｄ＿L", "--profile", "work", "--tab", "t1"],
      ["press", "Ｍｅｔａ，Enter", "--profile", "work", "--tab", "t1"],
      ["press", "𝐂𝐨𝐧𝐭𝐫𝐨𝐥𝐎𝐫𝐌𝐞𝐭𝐚+c", "--profile", "work", "--tab", "t1"],
      ["press", "𝐌𝐞𝐭𝐚+v", "--profile", "work", "--tab", "t1"],
      ["press", "ᶜᵐᵈ+c", "--profile", "work", "--tab", "t1"],
      ["press", "Ｍ\u{200B}ｅｔａ＋Enter", "--profile", "work", "--tab", "t1"],
      // Abbreviated left/right tokens matching PR 1 + CLI extensions
      ["press", "LCmd+q", "--profile", "work", "--tab", "t1"],
      ["press", "RCmd+w", "--profile", "work", "--tab", "t1"],
      ["press", "LMeta+a", "--profile", "work", "--tab", "t1"],
      ["press", "RMeta+s", "--profile", "work", "--tab", "t1"],
      ["press", "CtrlOrMeta+c", "--profile", "work", "--tab", "t1"],
      ["press", "CtrlOrCommand+v", "--profile", "work", "--tab", "t1"],
      // Zero-width and NFKC obfuscation in --modifiers on press
      ["press", "Enter", "--profile", "work", "--tab", "t1", "--modifiers", "m\u{200B}eta"],
      ["press", "Enter", "--profile", "work", "--tab", "t1", "--modifiers", "Ｍｅｔａ"],
      ["press", "Enter", "--profile", "work", "--tab", "t1", "--modifiers", "shift,c\u{00AD}md"],
      ["press", "Enter", "--profile", "work", "--tab", "t1", "--modifiers", "shift\u{FF0C}meta"],
      ["press", "Enter", "--profile", "work", "--tab", "t1", "--modifiers", "ＣｔｒｌＯｒＭｅｔａ"],
    ]

    for args in bypassedPressInvocations {
      do {
        _ = try parser.parse(args)
        Issue.record("Expected Command/Meta rejection for \(args)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.exitCode == .usageError)
        #expect(error.message.contains("Command/Meta modifier key events are not supported"))
      }
    }

    // Zero-width and NFKC obfuscation in --modifiers on click
    let bypassedClickInvocations: [[String]] = [
      [
        "click", "@e1", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
        "--modifiers", "c\u{00AD}md",
      ],
      [
        "click", "@e1", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
        "--modifiers", "Ｍｅｔａ",
      ],
      [
        "click", "@e1", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
        "--modifiers", "shift\u{FF0C}cmd",
      ],
      [
        "click", "@e1", "--profile", "work", "--tab", "t1", "--snapshot-gen", "g1",
        "--modifiers", "ＣｔｒｌＯｒＭｅｔａ",
      ],
    ]
    for args in bypassedClickInvocations {
      do {
        _ = try parser.parse(args)
        Issue.record("Expected click Command/Meta rejection for \(args)")
      } catch let error as CLIArgumentError {
        #expect(error.code == .invalidArgument)
        #expect(error.exitCode == .usageError)
        #expect(error.message.contains("Command/Meta modifiers are not supported on 'click'"))
      }
    }

    // Legitimate non-command chords remain accepted.
    for allowedKey in ["Control+Enter", "Arrow-Left", "Shift+Tab"] {
      let parsed = try parser.parse(["press", allowedKey, "--profile", "work", "--tab", "t1"])
      #expect(
        parsed.command
          == .press(key: allowedKey, tabId: "t1", modifiers: [], ref: nil, snapshotGen: nil))
    }
  }
}
