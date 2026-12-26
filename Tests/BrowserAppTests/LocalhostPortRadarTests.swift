// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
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
    }
  #endif
}
