// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import ShaarAgentProtocol
  import Synchronization

  /// Lets callers connect and gives each of them a thread of its own.
  ///
  /// The numbers are small on purpose. A program that connects again and again and says nothing uses
  /// up only the few places for callers that have not asked anything yet.
  final class AgentControlServer: Sendable {
    struct Configuration: Sendable {
      var socketURL: URL
      var endpointFileURL: URL?
      var channel: AgentReleaseChannel = .stable
      var connections = AgentProtocolConstants.maxConcurrentConnections
      /// Our tool opens a connection for every call, and an MCP server makes eight calls at once.
      var silentConnections = 16
      /// Callers without a proven name share these, so that they cannot shut out the others.
      var unprovenConnections = AgentProtocolConstants.maxUnauthenticatedConnections
      var limits = AgentConnection.Limits()
    }

    private struct Guest {
      let connection: AgentConnection
      var hasAsked = false
      var isUnproven = false
    }

    private struct State {
      var place: AgentControlPlace?
      var arrivals: (any DispatchSourceRead)?
      var guests: [UUID: Guest] = [:]
    }

    private let configuration: Configuration
    private let verifier: any PeerVerifierProtocol
    private let readCaller: @Sendable (Int32) throws -> AgentCallerToken
    private let onHangUp: @Sendable (VerifiedAgentPeer) -> Void
    private let handler: AgentConnection.Handler
    private let queue = DispatchQueue(
      label: "com.arcusis.browser.agent-control", qos: .userInitiated)
    private let state = Mutex(State())

    init(
      configuration: Configuration, verifier: any PeerVerifierProtocol,
      readCaller: @escaping @Sendable (Int32) throws -> AgentCallerToken = {
        try AgentCallerToken(ofConnection: $0)
      },
      onHangUp: @escaping @Sendable (VerifiedAgentPeer) -> Void = { _ in },
      handler: @escaping AgentConnection.Handler
    ) {
      self.configuration = configuration
      self.verifier = verifier
      self.readCaller = readCaller
      self.onHangUp = onHangUp
      self.handler = handler
    }

    deinit { stop() }

    var socketPath: String? { state.withLock { $0.place?.socketPath } }
    var connectionCount: Int { state.withLock { $0.guests.count } }

    func start() throws {
      try state.withLock { state in
        guard state.place == nil else { return }
        let place = try AgentControlPlace.open(
          socketURL: configuration.socketURL, endpointFileURL: configuration.endpointFileURL,
          channel: configuration.channel, backlog: 16)
        let listener = place.listener
        let arrivals = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        arrivals.setEventHandler { [weak self] in self?.letIn(from: listener) }
        arrivals.setCancelHandler { Darwin.close(listener) }
        arrivals.resume()
        state.place = place
        state.arrivals = arrivals
      }
    }

    /// Nobody can connect any more, and everybody who is connected is cut off.
    func stop() {
      state.withLock { state in
        state.arrivals?.cancel()
        state.arrivals = nil
        state.place?.leave()
        state.place = nil
        for guest in state.guests.values { guest.connection.hangUp() }
      }
    }

    private func letIn(from listener: Int32) {
      while true {
        let descriptor = accept(listener, nil, nil)
        if descriptor < 0, errno == EINTR { continue }
        guard descriptor >= 0 else { return }
        guard AgentSocket.prepare(descriptor) else {
          Darwin.close(descriptor)
          continue
        }
        let connection = AgentConnection(
          descriptor: descriptor, limits: configuration.limits, readCaller: readCaller)
        guard let id = seat(connection) else {
          Darwin.close(descriptor)
          continue
        }
        let thread = Thread { [self] in talk(connection, id: id) }
        thread.qualityOfService = .userInitiated
        thread.start()
      }
    }

    private func seat(_ connection: AgentConnection) -> UUID? {
      state.withLock { state in
        guard state.place != nil, state.guests.count < configuration.connections,
          state.guests.values.count(where: { !$0.hasAsked }) < configuration.silentConnections
        else { return nil }
        let id = UUID()
        state.guests[id] = Guest(connection: connection)
        return id
      }
    }

    private func talk(_ connection: AgentConnection, id: UUID) {
      let peer = connection.run(
        verifier: verifier,
        admit: { admit($0, id: id) },
        onRequest: { state.withLock { $0.guests[id]?.hasAsked = true } },
        handler: handler)
      state.withLock { _ = $0.guests.removeValue(forKey: id) }
      if let peer { onHangUp(peer) }
    }

    private func admit(_ peer: VerifiedAgentPeer, id: UUID) -> Bool {
      guard peer.rateLimitBucket == .localUnverifiedBucket, !peer.isSharedCLIBucket else {
        return true
      }
      return state.withLock { state in
        guard
          state.guests.values.count(where: \.isUnproven) < configuration.unprovenConnections
        else { return false }
        state.guests[id]?.isUnproven = true
        return true
      }
    }
  }
#endif
