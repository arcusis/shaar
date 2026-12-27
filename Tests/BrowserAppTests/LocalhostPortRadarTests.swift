// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Network
import Synchronization
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct LocalhostPortRadarTests {
  @Test func deduplicatesCandidatesAndCachesForFourSeconds() async throws {
    let calls = Mutex<[Int: Int]>([:])
    var time = ContinuousClock.now
    let radar = LocalhostPortRadar(
      now: { time },
      probe: { port in
        calls.withLock { $0[port, default: 0] += 1 }
        return port == 5173 ? LocalhostServer(port: port, title: "App", framework: "Vite") : nil
      },
      listeners: { [5173: LocalProcess(runtime: "node", projectName: "demo", gitBranch: "main")] })
    var session = BrowserSession.fresh()
    _ = session.open(URL(string: "http://localhost:5173")!)
    _ = session.open(URL(string: "http://[::1]:43210")!)
    let profile = session.selectedSpace.profileID
    func entry(_ url: String, _ id: UUID) throws -> BrowserHistoryEntry {
      try BrowserHistoryEntry(profileID: id, payload: ["u": url, "t": "", "n": 1, "v": [1000]])
    }
    let history = try [
      entry("http://127.0.0.1:43210/docs", profile),
      entry("https://localhost:43211", profile),
      entry("http://localhost.example:43212", profile),
      entry("http://localhost:43213", UUID()),
    ]
    radar.refresh(session: session, history: history)
    radar.refresh(session: session, history: history)
    await radar.scan?.value
    let first = calls.withLock { $0 }
    #expect(Set(first.keys) == LocalhostPortRadar.commonPorts.union([43210, 43211]))
    #expect(first.values.allSatisfy { $0 == 1 })
    #expect(
      radar.servers == [
        LocalhostServer(
          port: 5173, title: "App", framework: "Vite", runtime: "node",
          projectName: "demo", gitBranch: "main")
      ])
    time += .milliseconds(3999)
    radar.refresh(session: session, history: history)
    #expect(radar.scan == nil)
    time += .milliseconds(1)
    radar.refresh(session: session, history: history)
    await radar.scan?.value
    #expect(calls.withLock { $0[5173] } == 2)
  }

  @Test func arbitraryListenersNeedHTTPConfirmationAndRetainScheme() async {
    let radar = LocalhostPortRadar(
      probe: { port in
        port == 49001 ? LocalhostServer(port: port, scheme: "https", title: "Secure") : nil
      },
      listeners: {
        let process = LocalProcess(runtime: "python", projectName: "docs", gitBranch: nil)
        return [49001: process, 49002: process]
      })
    radar.refresh(session: .fresh(), history: [])
    await radar.scan?.value
    #expect(
      radar.servers == [
        LocalhostServer(
          port: 49001, scheme: "https", title: "Secure", runtime: "python",
          projectName: "docs")
      ])
  }

  @Test func dismissCancelsInFlightWorkAndPreventsStalePublication() async throws {
    let (started, signal) = AsyncStream<Void>.makeStream()
    let store = BrowserStore()
    store.localhostRadar = LocalhostPortRadar(
      probe: { port in
        signal.yield()
        try? await Task.sleep(for: .seconds(10))
        return LocalhostServer(port: port)
      }, listeners: { [:] })
    store.showCommand()
    let scan = try #require(store.localhostRadar.scan)
    for await _ in started { break }
    store.dismissCommand()
    await scan.value
    #expect(scan.isCancelled)
    #expect(store.localhostRadar.scan == nil)
    #expect(store.localhostRadar.servers.isEmpty)
  }

  @Test func enterUsesLiveResultsAndReusesOpenTab() async throws {
    let store = BrowserStore()
    let server = LocalhostServer(port: 5173, framework: "Vite")
    store.localhostRadar = LocalhostPortRadar(
      probe: { $0 == 5173 ? server : nil }, listeners: { [:] })
    store.showCommand()
    store.commandQuery = "5173"
    await store.localhostRadar.scan?.value
    #expect(store.selectedCommandResult?.action == .open(server.url))
    store.acceptCommand()
    let tab = try #require(store.session.selectedPage?.tab)
    #expect(tab.url == server.url)
    store.showCommand()
    store.commandQuery = "5173"
    #expect(
      store.selectedCommandResult?.action == .tab(space: store.session.selectedSpaceID, tab: tab.id)
    )
    store.acceptCommand()
    #expect(store.session.selectedSpace.tabs.count == 1)
    #expect(!store.commandIsOpen)
  }

  @Test func discoveryPreservesAnExplicitKeyboardSelection() async throws {
    let store = BrowserStore()
    let opened = store.session.open(URL(string: "https://example.org/5173")!)
    let id = try #require(opened)
    store.localhostRadar = LocalhostPortRadar(
      probe: { $0 == 5173 ? LocalhostServer(port: $0) : nil }, listeners: { [:] })
    store.showCommand()
    store.commandQuery = "5173"
    store.moveCommandSelection(by: 1)
    let target = CommandAction.tab(space: store.session.selectedSpaceID, tab: id)
    #expect(store.selectedCommandResult?.action == target)
    await store.localhostRadar.scan?.value
    #expect(store.results.first?.isLocalServer == true)
    #expect(store.selectedCommandResult?.action == target)
    store.dismissCommand()
  }

  @Test func sniffsOnlyTheFirstSixteenKiBOfHTTP() {
    func parse(_ response: String) -> LocalhostServer? {
      LoopbackProbe.parse(Data(response.utf8), port: 3000, scheme: "http")
    }
    let header = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n"
    let html = "<TITLE>\n Local &amp; Live </TITLE><script src='/@vite/client'></script>"
    let server = parse(header + html)
    #expect(server?.title == "Local & Live")
    #expect(server?.framework == "Vite")
    #expect(parse("SSH-2.0-OpenSSH") == nil)
    #expect(parse("HTTP/1.1 400 Bad Request\r\n\r\nClient sent HTTP to HTTPS server") == nil)
    let capped = parse(header + String(repeating: " ", count: 16 * 1024) + html)
    #expect(capped?.title == nil)
    #expect(capped?.framework == nil)
  }

  #if !SHAAR_APPSTORE
    @Test func listenerMetadataRequiresLoopbackOrWildcardAndListeningState() {
      var socket = socket_info()
      socket.soi_kind = Int32(SOCKINFO_TCP)
      socket.soi_family = AF_INET
      socket.soi_proto.pri_tcp.tcpsi_ini.insi_lport = Int32(UInt16(32123).bigEndian)
      #expect(LocalProcess.listeningPort(socket) == nil)
      socket.soi_proto.pri_tcp.tcpsi_state = TSI_S_LISTEN
      #expect(LocalProcess.listeningPort(socket) == 32123)
      socket.soi_proto.pri_tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4.s_addr = inet_addr(
        "192.0.2.1")
      #expect(LocalProcess.listeningPort(socket) == nil)
      socket.soi_proto.pri_tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4.s_addr = inet_addr(
        "127.0.0.1")
      #expect(LocalProcess.listeningPort(socket) == 32123)
    }

    @Test func readsBranchWithoutFollowingSymlinks() throws {
      let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: dir) }
      let git = dir.appending(path: ".git")
      try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
      // As with PROC_PIDVNODEPATHINFO, give the reader a physical path, bypassing /var.
      let physical = try #require(realpath(dir.path, nil))
      defer { free(physical) }
      let directory = String(cString: physical)
      let head = git.appending(path: "HEAD")
      try "ref: refs/heads/feature/radar\n".write(to: head, atomically: true, encoding: .utf8)
      #expect(LocalProcess.branch(in: directory) == "feature/radar")
      let target = git.appending(path: "other")
      try FileManager.default.moveItem(at: head, to: target)
      try FileManager.default.createSymbolicLink(at: head, withDestinationURL: target)
      #expect(LocalProcess.branch(in: directory) == nil)

      try FileManager.default.removeItem(at: head)
      try "0123456789abcdef\n".write(to: head, atomically: true, encoding: .utf8)
      #expect(LocalProcess.branch(in: directory) == nil)
      try "ref: refs/heads/\n".write(to: head, atomically: true, encoding: .utf8)
      #expect(LocalProcess.branch(in: directory) == nil)
      try "ref: refs/heads/bad branch\n".write(to: head, atomically: true, encoding: .utf8)
      #expect(LocalProcess.branch(in: directory) == nil)
      try Data().write(to: head)
      #expect(LocalProcess.branch(in: directory) == nil)
      try FileManager.default.removeItem(at: head)
      try FileManager.default.createDirectory(at: head, withIntermediateDirectories: true)
      #expect(LocalProcess.branch(in: directory) == nil)
    }

    @Test func listenerMetadataCoversIPv6AndInvalidSockets() {
      var nonTCP = socket_info()
      nonTCP.soi_kind = 0
      #expect(LocalProcess.listeningPort(nonTCP) == nil)

      var zeroPort = socket_info()
      zeroPort.soi_kind = Int32(SOCKINFO_TCP)
      zeroPort.soi_family = AF_INET
      zeroPort.soi_proto.pri_tcp.tcpsi_state = TSI_S_LISTEN
      zeroPort.soi_proto.pri_tcp.tcpsi_ini.insi_lport = 0
      #expect(LocalProcess.listeningPort(zeroPort) == nil)

      var unixSocket = zeroPort
      unixSocket.soi_family = AF_UNIX
      unixSocket.soi_proto.pri_tcp.tcpsi_ini.insi_lport = Int32(UInt16(8080).bigEndian)
      #expect(LocalProcess.listeningPort(unixSocket) == nil)

      var v6 = zeroPort
      v6.soi_family = AF_INET6
      v6.soi_proto.pri_tcp.tcpsi_ini.insi_lport = Int32(UInt16(4321).bigEndian)
      #expect(LocalProcess.listeningPort(v6) == 4321)

      withUnsafeMutableBytes(of: &v6.soi_proto.pri_tcp.tcpsi_ini.insi_laddr.ina_6) { bytes in
        bytes[15] = 1
      }
      #expect(LocalProcess.listeningPort(v6) == 4321)

      withUnsafeMutableBytes(of: &v6.soi_proto.pri_tcp.tcpsi_ini.insi_laddr.ina_6) { bytes in
        bytes[0] = 0xfe
      }
      #expect(LocalProcess.listeningPort(v6) == nil)
    }

    @Test func discoversChildProcessListenerMetadata() throws {
      let dir = FileManager.default.temporaryDirectory.appending(path: "radar-\(UUID().uuidString)")
      defer { try? FileManager.default.removeItem(at: dir) }
      let git = dir.appending(path: ".git")
      try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
      try "ref: refs/heads/radar-test\n".write(
        to: git.appending(path: "HEAD"), atomically: true, encoding: .utf8)

      let process = Process()
      process.executableURL = URL(filePath: "/usr/bin/python3")
      process.arguments = [
        "-u", "-c",
        "import socket, sys; s = socket.socket(); s.bind(('127.0.0.1', 0)); s.listen(1); "
          + "print(s.getsockname()[1], flush=True); sys.stdin.read()",
      ]
      process.currentDirectoryURL = dir
      let stdout = Pipe()
      let stdin = Pipe()
      process.standardOutput = stdout
      process.standardInput = stdin
      try process.run()
      defer {
        try? stdin.fileHandleForWriting.close()
        process.terminate()
        process.waitUntilExit()
      }

      var line = Data()
      while !line.contains(UInt8(ascii: "\n")) {
        let chunk = stdout.fileHandleForReading.availableData
        if chunk.isEmpty { break }
        line.append(chunk)
      }
      let portText = String(decoding: line, as: UTF8.self).trimmingCharacters(
        in: .whitespacesAndNewlines)
      let port = try #require(Int(portText))

      let listeners = LocalProcess.listeners()
      let meta = try #require(listeners[port])
      #expect(meta.runtime == "python")
      #expect(meta.projectName == dir.lastPathComponent)
      #expect(meta.gitBranch == "radar-test")
    }
  #endif

  @Test func profileSwitchResetsCacheAndIncludesFavoritePorts() async throws {
    let seen = Mutex<Set<Int>>([])
    let radar = LocalhostPortRadar(
      probe: { port in
        seen.withLock { _ = $0.insert(port) }
        return nil
      }, listeners: { [:] })
    var session = BrowserSession.fresh()
    let firstProfile = session.selectedSpace.profileID
    _ = session.addFavorite(
      profileID: firstProfile, originalURL: URL(string: "http://localhost:44123")!)
    radar.refresh(session: session, history: [])
    await radar.scan?.value
    #expect(seen.withLock { $0.contains(44123) })

    _ = session.addSpace(name: "Other")
    seen.withLock { $0.removeAll() }
    radar.refresh(session: session, history: [])
    await radar.scan?.value
    #expect(!seen.withLock { $0.contains(44123) })
    #expect(seen.withLock { $0.contains(3000) })
  }

  @Test func loopbackProbeReadsHTTPFallsBackOnTLSAndIgnoresClosedPorts() async throws {
    func startListener(response: String) async throws -> (NWListener, Int) {
      let params = NWParameters.tcp
      params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
      let listener = try NWListener(using: params)
      let queue = DispatchQueue(label: "shaar.localhost.test.\(UUID().uuidString)")
      let (states, continuation) = AsyncStream<NWListener.State>.makeStream()
      listener.stateUpdateHandler = { continuation.yield($0) }
      let payload = Data(response.utf8)
      listener.newConnectionHandler = { connection in
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
          connection.send(
            content: payload,
            completion: .contentProcessed { _ in connection.cancel() })
        }
      }
      listener.start(queue: queue)
      for await state in states {
        switch state {
        case .ready:
          continuation.finish()
          let port = try #require(listener.port)
          return (listener, Int(port.rawValue))
        case .failed(let error):
          continuation.finish()
          throw error
        default: continue
        }
      }
      throw CancellationError()
    }

    let (httpListener, httpPort) = try await startListener(
      response:
        "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n"
        + "<title>Loopback App</title><script src='/@vite/client'></script>")
    defer { httpListener.cancel() }
    let detected = await LoopbackProbe.server(port: httpPort)
    #expect(detected?.port == httpPort)
    #expect(detected?.scheme == "http")
    #expect(detected?.title == "Loopback App")
    #expect(detected?.framework == "Vite")

    let (tlsListener, tlsPort) = try await startListener(
      response: "HTTP/1.1 400 Bad Request\r\n\r\nClient sent HTTP to HTTPS server")
    defer { tlsListener.cancel() }
    #expect(await LoopbackProbe.server(port: tlsPort) == nil)

    tlsListener.cancel()
    #expect(await LoopbackProbe.server(port: tlsPort) == nil)
  }
}
