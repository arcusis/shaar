// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import Testing

  @testable import ArcusisBrowser

  /// The check of a caller with real programs, which these tests build, start and end themselves.
  @Suite(.timeLimit(.minutes(1))) struct AgentPeerProcessTests {
    /// Writes the number of the process to look at and stays until its input is closed, but never
    /// longer than half a minute.
    private static let source = """
      #include <signal.h>
      #include <stdio.h>
      #include <string.h>
      #include <sys/ptrace.h>
      #include <sys/wait.h>
      #include <unistd.h>
      static int is(const char *mode, const char *name) { return !strcmp(mode, name); }
      static void show(pid_t process) { printf("%d\\n", process); fflush(stdout); }
      static void stay(void) { char byte; while (read(0, &byte, 1) > 0) {} }
      int main(int count, char **arguments) {
        const char *mode = count > 1 ? arguments[1] : "";
        int hasDebugger = is(mode, "debugged") || is(mode, "once debugged");
        pid_t child = hasDebugger || is(mode, "child") || is(mode, "orphan") ? fork() : -1;
        alarm(30);
        if (child == 0) {
          if (hasDebugger) { ptrace(PT_TRACE_ME, 0, 0, 0); raise(SIGSTOP); }
          if (is(mode, "orphan")) { while (getppid() != 1) usleep(1000); show(getpid()); }
          stay();
          return 0;
        }
        if (is(mode, "orphan")) return 0;
        if (hasDebugger) waitpid(child, 0, WUNTRACED);
        if (is(mode, "once debugged")) ptrace(PT_DETACH, child, (caddr_t)1, 0);
        show(child > 0 ? child : getpid());
        stay();
        if (hasDebugger) kill(child, SIGKILL);
        return 0;
      }
      """

    /// A folder with the program. Both are gone after the test.
    private final class Workshop {
      let folder = URL(
        fileURLWithPath: "/private/tmp/shaar-peer-\(UUID().uuidString.prefix(8))",
        isDirectory: true)

      init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data(AgentPeerProcessTests.source.utf8).write(to: folder.appending(path: "program.c"))
      }

      deinit { try? FileManager.default.removeItem(at: folder) }

      func build(_ name: String) async throws -> URL {
        let program = folder.appending(path: name)
        try FileManager.default.createDirectory(
          at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await run(
          "/usr/bin/clang", folder.appending(path: "program.c").path, "-o", program.path)
        return program
      }

      func run(_ tool: String, _ arguments: String...) async throws {
        let status = try await onOwnThread {
          let process = try Process.run(URL(fileURLWithPath: tool), arguments: arguments)
          process.waitUntilExit()
          return process.terminationStatus
        }
        try #require(status == 0, "\(tool) failed")
      }
    }

    /// A program that runs until the test is over.
    private final class Running {
      let pid: pid_t
      private let input = Pipe()

      init(_ program: URL, _ arguments: String...) async throws {
        let (process, output) = (Process(), Pipe())
        process.executableURL = program
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let said = try await onOwnThread { output.fileHandleForReading.availableData }
        let line = String(decoding: said, as: UTF8.self)
        pid = try #require(pid_t(line.trimmingCharacters(in: .newlines)))
      }

      /// A program of macOS that waits for its input.
      init(system path: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        pid = process.processIdentifier
      }

      deinit { try? input.fileHandleForWriting.close() }

      /// Keeps the program running while it is looked at. One that has ended is refused as well.
      func look<Result>(_ body: (AgentCallerToken) throws -> Result) throws -> Result {
        try withExtendedLifetime(self) { try body(caller()) }
      }

      /// The name of the process as the system gives it for a connection too.
      private func caller() throws -> AgentCallerToken {
        var port = mach_port_name_t()
        try #require(task_name_for_pid(mach_task_self_, pid, &port) == KERN_SUCCESS)
        defer { mach_port_deallocate(mach_task_self_, port) }
        var token = audit_token_t()
        let size = MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size
        var count = mach_msg_type_number_t(size)
        let status = withUnsafeMutablePointer(to: &token) {
          $0.withMemoryRebound(to: integer_t.self, capacity: size) {
            task_info(port, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
          }
        }
        try #require(status == KERN_SUCCESS)
        return AgentCallerToken(token)
      }
    }

    private let verifier = AgentPeerVerifier(expectedCLITeamID: nil, channel: .stable)
    private let workshop: Workshop

    init() throws { workshop = try Workshop() }

    // MARK: - Refused

    /// A debugger can change what the program does, and it can have done so before it let go.
    @Test(arguments: ["debugged", "once debugged"])
    func aProgramWithADebuggerIsRefused(mode: String) async throws {
      let program = try await workshop.build("tool")
      let plain = try await Running(program)
      #expect(try plain.look(verifier.verify).trustTier == .adHocOrUnsigned)
      let running = try await Running(program, mode)
      #expect(throws: AgentPeerVerificationError.peerDebugged) {
        try running.look(verifier.verify)
      }
    }

    /// Otherwise a program could show the signature of another one.
    @Test func aProgramWhoseFileWasExchangedIsRefused() async throws {
      let program = try await workshop.build("tool")
      let running = try await Running(program)
      #expect(throws: Never.self) { try running.look(verifier.verify) }

      let other = try await workshop.build("other")
      try await workshop.run("/usr/bin/codesign", "--force", "--sign", "-", other.path)
      try #require(rename(other.path, program.path) == 0)
      let error = #expect(throws: AgentPeerVerificationError.self) {
        try running.look(verifier.verify)
      }
      guard case .codeSignatureInvalid = error else {
        Issue.record("Refused for another reason: \(String(describing: error))")
        return
      }
    }

    // MARK: - What a program is

    @Test func aProgramOfTheSystemIsProvenByAppleAndKeepsNothing() throws {
      let running = try Running(system: "/bin/cat")
      let facts = try running.look {
        try AgentPeerVerifier.inspectCodeSignature(of: $0, ownBundlePath: nil)
      }
      #expect(facts.hasAppleGenericAnchor && facts.isApplePlatformBinary)
      #expect(!facts.isAdHoc)
      let peer = try running.look(verifier.verify)
      #expect(peer.trustTier == .applePlatformBinary)
      #expect(peer.displayName == "cat")
      #expect(!peer.isEligibleForAlwaysApproval)
    }

    @Test func rightsThatLetOtherCodeInAreSeen() async throws {
      let program = try await workshop.build("tool")
      let rights = workshop.folder.appending(path: "rights.plist")
      let (open, closed) = (
        "com.apple.security.cs.disable-library-validation",
        "com.apple.security.cs.allow-dyld-environment-variables"
      )
      try PropertyListSerialization.data(
        fromPropertyList: [open: true, closed: false], format: .xml, options: 0
      ).write(to: rights)
      try await workshop.run(
        "/usr/bin/codesign", "--force", "--sign", "-", "--entitlements", rights.path, program.path)
      let running = try await Running(program)
      let facts = try running.look {
        try AgentPeerVerifier.inspectCodeSignature(of: $0, ownBundlePath: nil)
      }
      #expect(facts.dangerousEntitlements == [open])
    }

    /// What is neither yes nor no counts as yes.
    @Test func onlyAClearNoTurnsARightOff() {
      #expect(!AgentPeerVerifier.isTruthyEntitlement(false))
      #expect(!AgentPeerVerifier.isTruthyEntitlement(0))
      for value in [true, 1, 2, "false", ["x"]] as [Any] {
        #expect(AgentPeerVerifier.isTruthyEntitlement(value), "\(value)")
      }
    }

    // MARK: - Our own tool

    /// Only the one file in the app that was built here counts.
    @Test func theToolInALocalAppIsKnownByItsPlace() async throws {
      let app = workshop.folder.appending(path: "Shaar.app").path
      func peer(_ name: String) async throws -> VerifiedAgentPeer {
        let facts = try await Running(workshop.build(name), "child").look {
          try AgentPeerVerifier.inspectCodeSignature(of: $0, ownBundlePath: app)
        }
        return AgentPeerVerifier.classify(facts, ownBundlePath: app, allowAdHocDevSibling: true)
      }
      let tool = try await peer("Shaar.app/Contents/MacOS/shaar")
      #expect(tool.trustTier == .cliWrapper)
      #expect(tool.launcherDisplayName == "shaar", "it was started by a program of this name")
      #expect(!tool.isSharedCLIBucket)
      #expect(!tool.isEligibleForAlwaysApproval)

      let copy = try await peer("Other.app/Contents/MacOS/shaar")
      #expect(copy.trustTier == .adHocOrUnsigned)
      #expect(copy.launcherDisplayName == nil)
    }

    @Test func theStarterIsNamedAndNotTheShellBetween() async throws {
      let program = try await workshop.build("Notes")
      let child = try await Running(program, "child")
      #expect(try starter(of: child) == "Notes")

      let behindAShell = try await Running(
        URL(fileURLWithPath: "/bin/sh"), "-c", "\"$0\"; true", program.path)
      let ownPath = try #require(AgentPeerVerifier.executablePath(forPID: getpid()))
      #expect(
        try starter(of: behindAShell) == AgentPeerVerifier.programName(forExecutablePath: ownPath))
    }

    private func starter(of running: Running) throws -> String? {
      try running.look { _ in
        AgentPeerVerifier.resolveLauncherDisplayName(startingAt: running.pid)
      }
    }

    @Test func nobodyIsNamedIfTheStarterIsGoneOrTheProgramIsOfAnotherUser() async throws {
      let orphan = try await Running(workshop.build("Notes"), "orphan")
      #expect(try starter(of: orphan) == nil)
      #expect(AgentPeerVerifier.resolveLauncherDisplayName(startingAt: 1) == nil)
    }

    /// macOS tells nothing about a program of another user, so these programs are made up.
    private struct Program {
      var name: String
      var parent: pid_t
      var user = geteuid()
      var realUser = getuid()

      var facts: proc_bsdinfo {
        var facts = proc_bsdinfo()
        (facts.pbi_ppid, facts.pbi_uid, facts.pbi_ruid) = (UInt32(parent), user, realUser)
        return facts
      }
    }

    private func starter(of pid: pid_t, among programs: [pid_t: Program]) -> String? {
      AgentPeerVerifier.resolveLauncherDisplayName(
        startingAt: pid, facts: { programs[$0]?.facts },
        path: { programs[$0].map { "/usr/local/bin/\($0.name)" } })
    }

    @Test(arguments: [\Program.user, \.realUser])
    private func aProgramOfAnotherUserIsNeitherAskedNorNamed(
      user: WritableKeyPath<Program, uid_t> & Sendable
    ) {
      let programs: [pid_t: Program] = [
        10: Program(name: "Notes", parent: 1),
        20: Program(name: "zsh", parent: 10),
        30: Program(name: "shaar", parent: 20),
      ]
      #expect(starter(of: 30, among: programs) == "Notes")

      func named(ifAnotherUserHas pid: pid_t) -> String? {
        var programs = programs
        programs[pid]?[keyPath: user] += 1
        return starter(of: 30, among: programs)
      }
      #expect(named(ifAnotherUserHas: 30) == nil)
      #expect(named(ifAnotherUserHas: 20) == nil)
      #expect(named(ifAnotherUserHas: 10) == "zsh")
    }

    /// Process 1 takes over every program whose starter is gone.
    @Test func theFirstProcessOfTheSystemIsNotNamed() {
      let programs: [pid_t: Program] = [
        1: Program(name: "launchd", parent: 0),
        30: Program(name: "shaar", parent: 1),
      ]
      #expect(starter(of: 30, among: programs) == nil)
    }

    // MARK: - Names

    @Test(arguments: [
      ("python-3.12", true), ("node.20", true), ("ruby3.3", true),
      ("python-", false), ("python-tool", false), ("node20x", false),
    ])
    func aLanguageIsKnownWithItsVersion(name: String, isLanguage: Bool) {
      #expect(
        AgentPeerVerifier.isInterpreterOrShell(signingID: nil, executableBasename: name)
          == isLanguage)
    }

    @Test func aProvenAppDoesNotHaveTheKeyOfOurTool() {
      #expect(
        AgentPeerVerifier.isSharedCLIBucketKey(
          .pairedGrant(grantID: AgentPeerVerifier.sharedCLIBucketID)))
      #expect(!AgentPeerVerifier.isSharedCLIBucketKey(.pairedGrant(grantID: UUID())))
      #expect(
        !AgentPeerVerifier.isSharedCLIBucketKey(
          .verifiedCode(
            teamID: "TEAM123456", signingID: AgentPeerVerifier.cliWrapperSigningID,
            requirementHashHex: "aa")))
    }
  }
#endif
