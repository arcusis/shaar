// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Network
import Observation

#if !SHAAR_APPSTORE
  import Darwin
#endif

/// Only a visible launcher requests work. A completed scan (including an empty one) is
/// reusable for four seconds. There is no scheduled refresh.
@MainActor @Observable
final class LocalhostPortRadar {
  typealias Probe = @Sendable (Int) async -> LocalhostServer?
  typealias Listeners = @Sendable () -> [Int: LocalProcess]

  private(set) var servers: [LocalhostServer] = []
  @ObservationIgnored private(set) var scan: Task<Void, Never>?
  private var completed: ContinuousClock.Instant?
  private var profile: UUID?
  private let now: () -> ContinuousClock.Instant
  private let probe: Probe
  private let listeners: Listeners

  init(
    now: @escaping () -> ContinuousClock.Instant = { .now },
    probe: @escaping Probe = LoopbackProbe.server,
    listeners: @escaping Listeners = LocalProcess.listeners
  ) {
    self.now = now
    self.probe = probe
    self.listeners = listeners
  }

  isolated deinit { scan?.cancel() }

  func refresh(
    session: BrowserSession, history: [BrowserHistoryEntry],
    onUpdate: @escaping @MainActor () -> Void = {}
  ) {
    let profileID = session.selectedSpace.profileID
    if profile != profileID {
      cancel()
      profile = profileID
      completed = nil
    }
    guard scan == nil, completed.map({ $0.duration(to: now()) >= .seconds(4) }) ?? true
    else { return }
    servers = []
    scan = Task { [weak self, probe, listeners] in
      guard !Task.isCancelled else { return }
      let results = await Self.discover(
        session: session, history: history, probe: probe, listeners: listeners)
      guard let self, !Task.isCancelled else { return }
      servers = results
      completed = now()
      scan = nil
      onUpdate()
    }
  }

  func cancel() {
    scan?.cancel()
    scan = nil
  }

  nonisolated static let commonPorts: Set<Int> = {
    var ports: Set<Int> = [
      3333, 4000, 4173, 4200, 4321, 5000, 5001, 5050, 6006, 8000, 8787, 8788, 8888, 9000, 54321,
    ]
    for range in [3000...3010, 5173...5179, 8080...8088] { ports.formUnion(range) }
    return ports
  }()

  @concurrent private static func discover(
    session: BrowserSession, history: [BrowserHistoryEntry], probe: @escaping Probe,
    listeners: Listeners
  ) async -> [LocalhostServer] {
    let profile = session.selectedSpace.profileID
    var ports = commonPorts
    for space in session.spaces where space.profileID == profile {
      ports.formUnion(space.tabs.compactMap { LocalhostServer.port(of: $0.url) })
    }
    for favorite in session.favorites where favorite.profileID == profile {
      if let tab = session.favoritePage(for: favorite.id)?.tab,
        let port = LocalhostServer.port(of: tab.url)
      {
        ports.insert(port)
      }
    }
    for entry in history where entry.profileID == profile {
      guard !Task.isCancelled else { return [] }
      if let url = entry.destination, let port = LocalhostServer.port(of: url) {
        ports.insert(port)
      }
    }
    let processes = listeners()
    ports.formUnion(processes.keys)
    // Bound simultaneous sockets even with a large history. Only confirmed HTTP(S)
    // listeners can become rows, regardless of what libproc found.
    return await withTaskGroup(of: LocalhostServer?.self) { group in
      var found: [LocalhostServer] = []
      var pending = ports.sorted().makeIterator()
      func enqueue() {
        if !Task.isCancelled, let port = pending.next() {
          group.addTask { await probe(port) }
        }
      }
      for _ in 0..<24 { enqueue() }
      for await server in group {
        enqueue()
        guard let server else { continue }
        let process = processes[server.port]
        found.append(
          LocalhostServer(
            host: server.host, port: server.port, scheme: server.scheme, title: server.title,
            framework: server.framework, runtime: process?.runtime,
            projectName: process?.projectName, gitBranch: process?.gitBranch))
      }
      return found.sorted { $0.port < $1.port }
    }
  }
}

/// A direct request to the numeric loopback address. No system proxy, cookies, credentials,
/// redirects, or requests to paths from history.
enum LoopbackProbe {
  static let responseLimit = 16 * 1024
  private static let queue = DispatchQueue(label: "shaar.localhost", qos: .utility)

  static func server(port: Int) async -> LocalhostServer? {
    async let v4 = probe(.ipv4(.loopback), port: port)
    async let v6 = probe(.ipv6(.loopback), port: port)
    let replies = await (v4, v6)
    return replies.0 ?? replies.1
  }

  private static func probe(_ host: NWEndpoint.Host, port: Int) async -> LocalhostServer? {
    guard let endpoint = NWEndpoint.Port(rawValue: UInt16(port)), !Task.isCancelled else {
      return nil
    }
    let plain = await request(host, port: endpoint, secure: false)
    guard let plain, !Task.isCancelled else { return nil }
    if let server = parse(plain, port: port, scheme: "http") { return server }
    guard let secure = await request(host, port: endpoint, secure: true) else { return nil }
    return parse(secure, port: port, scheme: "https")
  }

  /// nil means TCP never connected. A listener closing on a plaintext request may expect TLS.
  private static func request(
    _ host: NWEndpoint.Host, port: NWEndpoint.Port, secure: Bool
  ) async -> Data? {
    let tls = secure ? NWProtocolTLS.Options() : nil
    if let tls {
      sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, "localhost")
    }
    let connection = NWConnection(
      host: host, port: port, using: NWParameters(tls: tls, tcp: NWProtocolTCP.Options()))
    let (states, continuation) = AsyncStream<NWConnection.State>.makeStream()
    connection.stateUpdateHandler = { state in continuation.yield(state) }
    connection.start(queue: queue)
    let timeout = Task {
      try await Task.sleep(for: .milliseconds(150))
      connection.cancel()
    }
    defer {
      timeout.cancel()
      connection.cancel()
      continuation.finish()
    }
    return await withTaskCancellationHandler {
      for await state in states {
        switch state {
        case .ready:
          timeout.cancel()
          return await readResponse(connection, port: port)
        case .failed, .cancelled, .waiting: return nil
        default: continue
        }
      }
      return nil
    } onCancel: {
      connection.cancel()
    }
  }

  private static func readResponse(_ connection: NWConnection, port: NWEndpoint.Port) async -> Data
  {
    let timeout = Task {
      try await Task.sleep(for: .milliseconds(500))
      connection.cancel()
    }
    defer { timeout.cancel() }
    let request = "GET / HTTP/1.1\r\nHost: localhost:\(port.rawValue)\r\nConnection: close\r\n\r\n"
    connection.send(content: Data(request.utf8), completion: .idempotent)
    var bytes = Data()
    while bytes.count < responseLimit && !Task.isCancelled {
      let remaining = responseLimit - bytes.count
      let (chunk, done): (Data?, Bool) = await withCheckedContinuation { continuation in
        connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) {
          data, _, complete, error in
          continuation.resume(returning: (data, complete || error != nil))
        }
      }
      if let chunk { bytes.append(chunk) }
      if done || chunk == nil { break }
    }
    return bytes
  }

  static func parse(_ data: Data, port: Int, scheme: String) -> LocalhostServer? {
    let text = String(decoding: data.prefix(responseLimit), as: UTF8.self)
    guard text.hasPrefix("HTTP/1."), let status = text.split(separator: " ").dropFirst().first,
      let code = Int(status), (100...599).contains(code)
    else { return nil }
    if code == 400 && text.localizedCaseInsensitiveContains("HTTPS") { return nil }
    let split = text.range(of: "\r\n\r\n")
    let headers = String(text[..<(split?.lowerBound ?? text.endIndex)])
    let body = String(text[(split?.upperBound ?? text.endIndex)...])
    let markers = DevelopmentPageMarkers(
      responseHeaders: ["response": headers], resourcePaths: [body], documentMarkers: [body])
    let url = LocalhostServer(port: port, scheme: scheme).url
    let framework = DevelopmentPage.detect(url: url, markers: markers).detectedFramework?.rawValue
    var title: String?
    if let start = body.range(
      of: #"<title\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]),
      let end = body[start.upperBound...].range(of: "</title>", options: .caseInsensitive)
    {
      let value = body[start.upperBound..<end.lowerBound].split(whereSeparator: \.isWhitespace)
        .joined(separator: " ").replacingOccurrences(of: "&amp;", with: "&")
      if !value.isEmpty { title = String(value.prefix(120)) }
    }
    return LocalhostServer(port: port, scheme: scheme, title: title, framework: framework)
  }
}

struct LocalProcess: Sendable {
  let runtime: String?
  let projectName: String?
  let gitBranch: String?

  static func listeners() -> [Int: Self] {
    #if SHAAR_APPSTORE
      return [:]
    #else
      var result: [Int: Self] = [:]
      let pids = list(empty: pid_t(0)) {
        proc_listpids(UInt32(PROC_UID_ONLY), getuid(), $0, $1)
      }
      for pid in pids where pid > 0 && pid != getpid() {
        guard !Task.isCancelled else { break }
        let descriptors = list(empty: proc_fdinfo()) {
          proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0, $1)
        }
        var process: Self?
        for fd in descriptors where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
          guard !Task.isCancelled else { return [:] }
          var info = socket_fdinfo()
          let size = Int32(MemoryLayout.size(ofValue: info))
          guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
            let port = listeningPort(info.psi), result[port] == nil
          else { continue }
          if process == nil { process = metadata(pid) }
          result[port] = process
        }
      }
      return result
    #endif
  }
}

#if !SHAAR_APPSTORE
  extension LocalProcess {
    /// Both list APIs return byte counts. Leave room for new processes or FDs between calls.
    private static func list<T>(
      empty: T, read: (UnsafeMutableRawPointer?, Int32) -> Int32
    ) -> ArraySlice<T> {
      let bytes = Int(read(nil, 0))
      guard bytes > 0 else { return [] }
      let stride = MemoryLayout<T>.stride
      var items = Array(repeating: empty, count: bytes / stride + 16)
      let count = items.withUnsafeMutableBytes { read($0.baseAddress, Int32($0.count)) }
      return items.prefix(max(0, Int(count) / stride))
    }

    /// Wildcard listeners can also accept a loopback connection. The probe confirms it.
    static func listeningPort(_ socket: socket_info) -> Int? {
      guard socket.soi_kind == SOCKINFO_TCP else { return nil }
      let tcp = socket.soi_proto.pri_tcp
      guard tcp.tcpsi_state == TSI_S_LISTEN else { return nil }
      let ip = tcp.tcpsi_ini
      switch socket.soi_family {
      case AF_INET:
        let address = UInt32(bigEndian: ip.insi_laddr.ina_46.i46a_addr4.s_addr)
        guard address == INADDR_LOOPBACK || address == INADDR_ANY else { return nil }
      case AF_INET6:
        let local = ip.insi_laddr.ina_6
        guard
          withUnsafeBytes(
            of: local,
            { bytes in
              bytes.prefix(15).allSatisfy { $0 == 0 } && (bytes.last == 0 || bytes.last == 1)
            })
        else { return nil }
      default: return nil
      }
      let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: ip.insi_lport))
      return port == 0 ? nil : Int(port)
    }

    private static func metadata(_ pid: pid_t) -> Self {
      var name = [UInt8](repeating: 0, count: 256)
      let count = proc_name(pid, &name, UInt32(name.count))
      let executable = String(decoding: name.prefix(max(0, Int(count))), as: UTF8.self).lowercased()
      let runtime = ["docker", "vite", "node", "bun", "python", "ruby", "cargo"].first {
        executable.hasPrefix($0) || executable.hasPrefix("com.\($0)")
      }
      var paths = proc_vnodepathinfo()
      let size = Int32(MemoryLayout.size(ofValue: paths))
      guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, size) == size else {
        return Self(runtime: runtime, projectName: nil, gitBranch: nil)
      }
      let path = withUnsafeBytes(of: paths.pvi_cdir.vip_path) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
      }
      guard path.hasPrefix("/"), path != "/" else {
        return Self(runtime: runtime, projectName: nil, gitBranch: nil)
      }
      return Self(
        runtime: runtime, projectName: URL(filePath: path).lastPathComponent,
        gitBranch: branch(in: path))
    }

    static func branch(in directory: String) -> String? {
      let fd = open(directory + "/.git/HEAD", O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
      guard fd >= 0 else { return nil }
      defer { close(fd) }
      var attributes = stat()
      guard fstat(fd, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
        (1...1024).contains(attributes.st_size)
      else { return nil }
      var bytes = [UInt8](repeating: 0, count: Int(attributes.st_size))
      guard read(fd, &bytes, bytes.count) == bytes.count else { return nil }
      let ref = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .newlines)
      let prefix = "ref: refs/heads/"
      guard ref.hasPrefix(prefix) else { return nil }
      let branch = ref.dropFirst(prefix.count)
      guard !branch.isEmpty, !branch.contains(where: \.isWhitespace) else { return nil }
      return String(branch)
    }
  }
#endif
