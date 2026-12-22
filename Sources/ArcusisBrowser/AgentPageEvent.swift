// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  /// One thing the engine reports about a page while its console and requests are recorded.
  struct AgentPageEvent: Decodable {
    /// The numbers are those of `shaar_devtools_panel_event_id`.
    enum Kind: Int {
      case consoleCall = 1
      case exception = 2
      case logEntry = 3
      case request = 4
      case response = 5
      case finished = 6
      case failed = 7
      /// The engine had to leave out some reports.
      case dropped = 11
      case socketOpened = 31
      case socketAnswered = 32
      case socketClosed = 35
    }

    struct Details: Decodable {
      struct Frame: Decodable, Equatable {
        let function: String
        let source: String
      }

      var level: String?
      var text: String?
      var stack: [Frame]?
      var requestID: String?
      var url: String?
      var method: String?
      var status: Double?
      var mimeType: String?
      var encodedBytes: Double?
      var truncated: Bool?
    }

    let kind: Kind
    /// Each recording has its own number.
    let leaseID: Int
    var details: Details

    private enum CodingKeys: String, CodingKey {
      case kind = "eventID"
      case leaseID
      case details = "data"
    }

    init(from decoder: any Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      guard let kind = Kind(rawValue: try values.decode(Int.self, forKey: .kind)) else {
        throw DecodingError.dataCorruptedError(
          forKey: .kind, in: values, debugDescription: "Not about the console or a request.")
      }
      self.kind = kind
      leaseID = try values.decode(Int.self, forKey: .leaseID)
      details = try values.decode(Details.self, forKey: .details)
    }
  }
#endif
