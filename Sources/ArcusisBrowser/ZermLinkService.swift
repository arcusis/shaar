// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import Foundation
  import os

  enum ZermLinkServiceError: Error, Equatable, Sendable {
    case spaceNotFound
    case invalidURL
    case unavailable
  }

  /// Browser operations exposed over the Direct-edition Shaar <-> Zerm local link.
  /// All calls return live state at the moment of invocation and never touch private or mini
  /// windows.
  @MainActor
  protocol ZermLinkHost: AnyObject {
    func zermCurrentPage() -> ZermLinkPage?
    func zermListSpaces() throws -> [ZermLinkSpace]
    func zermSwitchSpace(_ id: UUID) throws
    func zermOpenURL(_ url: URL) throws -> UUID
    func zermNewTab() throws
    func zermDictationStart(connectionID: Int) throws
    func zermDictationPing(connectionID: Int) throws
    func zermDictationEnd(connectionID: Int) throws
    func zermDictationDisconnect(connectionID: Int)
  }

  /// Routes validated NDJSON v1 requests to the live `ZermLinkHost`.
  @MainActor
  final class ZermLinkService {
    private weak var host: (any ZermLinkHost)?

    init(host: any ZermLinkHost) {
      self.host = host
    }

    func handle(_ request: ZermLinkRequest, connectionID: Int = 0) -> ZermLinkResponse {
      guard request.version == ZermLinkProtocol.version else {
        return .failure(
          id: request.id, code: .unsupportedVersion,
          message: "Unsupported protocol version.")
      }
      guard let host else {
        return .failure(
          id: request.id, code: .unavailable,
          message: "Shaar is not ready.")
      }

      do {
        switch request.op {
        case "current_page":
          return .success(id: request.id, result: .currentPage(host.zermCurrentPage()))

        case "list_spaces":
          return .success(id: request.id, result: .spaces(try host.zermListSpaces()))

        case "switch_space":
          guard let rawID = request.params?.spaceID, let spaceID = UUID(uuidString: rawID) else {
            return .failure(
              id: request.id, code: .invalidParams,
              message: "Valid space_id UUID is required.")
          }
          try host.zermSwitchSpace(spaceID)
          return .success(id: request.id, result: .switchedSpace(spaceID.uuidString))

        case "open_url":
          guard let rawURL = request.params?.url else {
            return .failure(
              id: request.id, code: .invalidParams,
              message: "Parameter url is required.")
          }
          guard let url = ZermLinkURLPolicy.validatedOpenURL(rawURL) else {
            return .failure(
              id: request.id, code: .invalidURL,
              message: "Only valid http and https URLs are allowed.")
          }
          let tabID = try host.zermOpenURL(url)
          return .success(id: request.id, result: .openedTab(tabID.uuidString))

        case "new_tab":
          try host.zermNewTab()
          return .success(id: request.id, result: .empty)

        case "dictation_start":
          try host.zermDictationStart(connectionID: connectionID)
          return .success(id: request.id, result: .empty)

        case "dictation_ping":
          try host.zermDictationPing(connectionID: connectionID)
          return .success(id: request.id, result: .empty)

        case "dictation_end":
          try host.zermDictationEnd(connectionID: connectionID)
          return .success(id: request.id, result: .empty)

        default:
          return .failure(
            id: request.id, code: .unknownOp,
            message: "Unknown operation.")
        }
      } catch let error as ZermLinkServiceError {
        switch error {
        case .spaceNotFound:
          return .failure(id: request.id, code: .spaceNotFound, message: "Space not found.")
        case .invalidURL:
          return .failure(
            id: request.id, code: .invalidURL,
            message: "Only valid http and https URLs are allowed.")
        case .unavailable:
          return .failure(id: request.id, code: .unavailable, message: "Shaar is unavailable.")
        }
      } catch {
        return .failure(id: request.id, code: .unavailable, message: "Shaar is unavailable.")
      }
    }

    func handleDisconnect(connectionID: Int) {
      host?.zermDictationDisconnect(connectionID: connectionID)
    }
  }

  /// Lifecycle owner for the Direct-edition Zerm local link socket.
  /// Completely independent of `AgentControl` — starts automatically on launch even when AI
  /// control is off, and unlinks the socket on shutdown.
  @MainActor
  final class ZermLinkControl {
    static let shared = ZermLinkControl(path: ZermLinkServer.defaultSocketPath())

    private let path: String?
    private let verifier: ZermPeerVerifier
    private var server: ZermLinkServer?
    private var service: ZermLinkService?
    private(set) var ducker: ZermAudioDucker?

    private static let log = Logger(subsystem: "com.arcusis.browser", category: "zerm-link")

    init(path: String?, verifier: ZermPeerVerifier = .live) {
      self.path = path
      self.verifier = verifier
    }

    var isListening: Bool { server != nil }

    func start(host: any ZermLinkHost, ducker: ZermAudioDucker? = nil) {
      stop()
      guard let path else { return }
      if let ducker {
        self.ducker = ducker
      } else if let browserHost = host as? NativeBrowserHost {
        self.ducker = ZermAudioDucker(
          engine: NativeBrowserHostAudioDuckingEngine(host: browserHost))
      }
      let service = ZermLinkService(host: host)
      self.service = service
      server = ZermLinkServer(
        path: path,
        verifier: verifier,
        onDisconnect: { connectionID in
          await MainActor.run { service.handleDisconnect(connectionID: connectionID) }
        },
        connectionHandler: { request, connectionID in
          await MainActor.run { service.handle(request, connectionID: connectionID) }
        })
      if server == nil {
        Self.log.error("Zerm local link socket could not start listening.")
      }
    }

    func stop() {
      ducker?.stopAll()
      ducker = nil
      server?.stop()
      server = nil
      service = nil
    }
  }

  extension NativeBrowserHost: ZermLinkHost {
    /// Live active regular-window page only. Returns `nil` when Shaar is not frontmost active,
    /// when the frontmost window is private/mini/Settings/About, or when the URL is not http(s).
    func zermCurrentPage() -> ZermLinkPage? {
      guard !events.runtime.isQuitting, !events.router.isQuitting else { return nil }
      guard zermAppIsActive() else { return nil }
      guard let frontWindow = keyWindow() else { return nil }
      guard
        let context = contexts.values.first(where: {
          $0.window === frontWindow && !$0.engine.hasLeftScreen && !$0.engine.isClosed
            && !$0.store.isPrivate
        })
      else { return nil }
      guard let page = context.store.session.selectedPage,
        let sanitizedURL = ZermLinkURLPolicy.sanitizedPageURL(page.tab.url)
      else { return nil }
      return ZermLinkPage(tabID: page.tab.id.uuidString, url: sanitizedURL)
    }

    func zermListSpaces() throws -> [ZermLinkSpace] {
      guard !events.runtime.isQuitting, !events.router.isQuitting else {
        throw ZermLinkServiceError.unavailable
      }
      let catalog = workspace.workspace.catalog
      let profiles = Dictionary(uniqueKeysWithValues: catalog.profiles.map { ($0.id, $0.name) })
      let openRegular = contexts.values.filter {
        !$0.engine.hasLeftScreen && !$0.engine.isClosed && !$0.store.isPrivate
      }
      let selectedSpaceID =
        openRegular.first(where: { $0.window.isKeyWindow })?.store.session.selectedSpaceID
        ?? openRegular.first(where: { $0.id == workspace.workspace.focusedWindowID })?
        .store.session.selectedSpaceID
        ?? openRegular.first?.store.session.selectedSpaceID
      return catalog.spaces.compactMap { space in
        guard let profileName = profiles[space.profileID] else { return nil }
        return ZermLinkSpace(
          id: space.id.uuidString,
          name: space.name,
          profileName: profileName,
          isSelected: space.id == selectedSpaceID)
      }
    }

    func zermSwitchSpace(_ id: UUID) throws {
      do {
        try selectIntentSpace(id, opening: nil, foreground: true)
      } catch ShaarIntentError.missingSpace {
        throw ZermLinkServiceError.spaceNotFound
      } catch ShaarIntentError.invalidURL {
        throw ZermLinkServiceError.invalidURL
      } catch {
        throw ZermLinkServiceError.unavailable
      }
    }

    func zermOpenURL(_ url: URL) throws -> UUID {
      guard ZermLinkURLPolicy.validatedOpenURL(url.absoluteString) != nil else {
        throw ZermLinkServiceError.invalidURL
      }
      do {
        guard let context = try regularContextForExternalAction(foreground: true) else {
          throw ZermLinkServiceError.unavailable
        }
        guard
          let tabID = try selectSpaceForExternalAction(
            context.store.session.selectedSpaceID, opening: url, foreground: true)
        else {
          throw ZermLinkServiceError.unavailable
        }
        return tabID
      } catch let error as ZermLinkServiceError {
        throw error
      } catch ShaarIntentError.invalidURL {
        throw ZermLinkServiceError.invalidURL
      } catch ShaarIntentError.missingSpace {
        throw ZermLinkServiceError.spaceNotFound
      } catch {
        throw ZermLinkServiceError.unavailable
      }
    }

    func zermNewTab() throws {
      do {
        guard let context = try regularContextForExternalAction(foreground: true) else {
          throw ZermLinkServiceError.unavailable
        }
        bringForward(context)
        perform(.newTab, in: context)
      } catch let error as ZermLinkServiceError {
        throw error
      } catch {
        throw ZermLinkServiceError.unavailable
      }
    }

    func zermDictationStart(connectionID: Int) throws {
      guard !events.runtime.isQuitting, !events.router.isQuitting,
        let ducker = ZermLinkControl.shared.ducker,
        ducker.start(connectionID: connectionID)
      else {
        throw ZermLinkServiceError.unavailable
      }
    }

    func zermDictationPing(connectionID: Int) throws {
      guard !events.runtime.isQuitting, !events.router.isQuitting,
        let ducker = ZermLinkControl.shared.ducker,
        ducker.ping(connectionID: connectionID)
      else {
        throw ZermLinkServiceError.unavailable
      }
    }

    func zermDictationEnd(connectionID: Int) throws {
      guard let ducker = ZermLinkControl.shared.ducker else {
        throw ZermLinkServiceError.unavailable
      }
      ducker.stop(connectionID: connectionID)
    }

    func zermDictationDisconnect(connectionID: Int) {
      ZermLinkControl.shared.ducker?.disconnect(connectionID: connectionID)
    }
  }
#endif
