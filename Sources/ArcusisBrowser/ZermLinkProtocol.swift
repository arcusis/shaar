// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  enum ZermLinkProtocol {
    static let version = 1
    static let maxLineBytes = 16 * 1024
    static let maxURLLength = 8192
    static let maxConnections = 8
  }

  /// Echoed verbatim from client requests (either JSON string or integer).
  enum ZermLinkRequestID: Equatable, Hashable, Sendable, Codable {
    case string(String)
    case integer(Int64)

    init(from decoder: any Decoder) throws {
      let container = try decoder.singleValueContainer()
      if let value = try? container.decode(Int64.self) {
        self = .integer(value)
      } else if let value = try? container.decode(String.self) {
        self = .string(value)
      } else {
        throw DecodingError.typeMismatch(
          Self.self,
          .init(codingPath: decoder.codingPath, debugDescription: "Expected string or integer id."))
      }
    }

    func encode(to encoder: any Encoder) throws {
      var container = encoder.singleValueContainer()
      switch self {
      case .string(let value): try container.encode(value)
      case .integer(let value): try container.encode(value)
      }
    }
  }

  struct ZermLinkParams: Equatable, Sendable, Codable {
    let spaceID: String?
    let url: String?

    enum CodingKeys: String, CodingKey {
      case spaceID = "space_id"
      case url
    }

    init(spaceID: String? = nil, url: String? = nil) {
      self.spaceID = spaceID
      self.url = url
    }
  }

  struct ZermLinkRequest: Equatable, Sendable, Codable {
    let version: Int
    let id: ZermLinkRequestID?
    let op: String
    let params: ZermLinkParams?

    init(
      version: Int = ZermLinkProtocol.version, id: ZermLinkRequestID? = nil, op: String,
      params: ZermLinkParams? = nil
    ) {
      self.version = version
      self.id = id
      self.op = op
      self.params = params
    }
  }

  /// Lightweight header decode so error responses still echo the request `id` on bad JSON fields.
  struct ZermLinkRequestHeader: Decodable, Sendable {
    let id: ZermLinkRequestID?
  }

  struct ZermLinkPage: Equatable, Sendable, Codable {
    let tabID: String
    let url: String

    enum CodingKeys: String, CodingKey {
      case tabID = "tab_id"
      case url
    }
  }

  struct ZermLinkSpace: Equatable, Sendable, Codable {
    let id: String
    let name: String
    let profileName: String
    let isSelected: Bool

    enum CodingKeys: String, CodingKey {
      case id
      case name
      case profileName = "profile_name"
      case isSelected = "is_selected"
    }
  }

  enum ZermLinkResult: Equatable, Sendable, Encodable {
    case currentPage(ZermLinkPage?)
    case spaces([ZermLinkSpace])
    case switchedSpace(String)
    case openedTab(String)
    case empty

    private enum CodingKeys: String, CodingKey {
      case page
      case spaces
      case spaceID = "space_id"
      case tabID = "tab_id"
    }

    func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      switch self {
      case .currentPage(let page):
        if let page {
          try container.encode(page, forKey: .page)
        } else {
          try container.encodeNil(forKey: .page)
        }
      case .spaces(let spaces):
        try container.encode(spaces, forKey: .spaces)
      case .switchedSpace(let spaceID):
        try container.encode(spaceID, forKey: .spaceID)
      case .openedTab(let tabID):
        try container.encode(tabID, forKey: .tabID)
      case .empty:
        break
      }
    }
  }

  enum ZermLinkErrorCode: String, Equatable, Sendable, Codable {
    case unsupportedVersion = "unsupported_version"
    case unknownOp = "unknown_op"
    case invalidJSON = "invalid_json"
    case invalidParams = "invalid_params"
    case invalidURL = "invalid_url"
    case spaceNotFound = "space_not_found"
    case frameTooLarge = "frame_too_large"
    case busy = "busy"
    case unavailable = "unavailable"
  }

  struct ZermLinkErrorPayload: Equatable, Sendable, Codable {
    let code: ZermLinkErrorCode
    let message: String
  }

  struct ZermLinkResponse: Equatable, Sendable, Encodable {
    let version: Int
    let id: ZermLinkRequestID?
    let ok: Bool
    let result: ZermLinkResult?
    let error: ZermLinkErrorPayload?

    static func success(id: ZermLinkRequestID?, result: ZermLinkResult) -> Self {
      Self(version: ZermLinkProtocol.version, id: id, ok: true, result: result, error: nil)
    }

    static func failure(
      id: ZermLinkRequestID?, code: ZermLinkErrorCode, message: String
    ) -> Self {
      Self(
        version: ZermLinkProtocol.version, id: id, ok: false, result: nil,
        error: ZermLinkErrorPayload(code: code, message: message))
    }
  }

  /// Strict URL policy for Zerm local link. Never logs URLs.
  enum ZermLinkURLPolicy {
    /// Returns an `http` or `https` URL string stripped of query, fragment, and credentials, or
    /// `nil` for any non-http(s) scheme (`file`, `chrome-extension`, `devtools`, `data`, `blob`,
    /// internal pages, etc.).
    static func sanitizedPageURL(_ url: URL) -> String? {
      guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
        let scheme = components.scheme?.lowercased(),
        scheme == "http" || scheme == "https",
        let host = components.host, !host.isEmpty
      else { return nil }
      components.scheme = scheme
      components.user = nil
      components.password = nil
      components.query = nil
      components.fragment = nil
      guard let sanitized = components.url?.absoluteString,
        sanitized.utf8.count <= ZermLinkProtocol.maxURLLength
      else { return nil }
      return sanitized
    }

    /// Validates an `open_url` input: `http` or `https` only, non-empty host, <= 8192 bytes,
    /// no ASCII control characters or embedded whitespace.
    static func validatedOpenURL(_ raw: String) -> URL? {
      guard !raw.isEmpty, raw.utf8.count <= ZermLinkProtocol.maxURLLength else { return nil }
      guard !raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
        return nil
      }
      guard let url = URL(string: raw, encodingInvalidCharacters: false),
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
        let scheme = components.scheme?.lowercased(),
        scheme == "http" || scheme == "https",
        let host = components.host, !host.isEmpty
      else { return nil }
      return url
    }
  }
#endif
