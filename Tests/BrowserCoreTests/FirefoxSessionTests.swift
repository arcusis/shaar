// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Compression
import Foundation
import Testing

@testable import BrowserCore

/// All pages are invented. The shape follows the public source of Firefox.
struct FirefoxSessionTests {
  @Test func windowsGroupsAndSavedGroupsArrive() throws {
    let session = try FirefoxSessionReader.read(
      packedSession(
        """
        {"windows":[
          {"tabs":[
            {"pinned":true,"index":1,"entries":[{"url":"https://mail.example/","title":"Mail"}]},
            {"index":2,"groupId":"g1","entries":[
              {"url":"https://before.example/","title":"Before"},
              {"url":"https://plan.example/","title":"Plan"},
              {"url":"https://after.example/","title":"After"}]},
            {"index":9,"entries":[{"url":"https://last.example/"}]},
            {"entries":[]}, "loose text"],
           "groups":[{"id":"g1","name":"Summer","color":"blue"},{"id":3},"loose text"]},
          {"isPopup":true,"tabs":[{"entries":[{"url":"https://popup.example/"}]}]},
          {"isPrivate":true,"tabs":[{"entries":[{"url":"https://private.example/"}]}]},
          7],
         "savedGroups":[
          {"id":"g2","name":"Later","tabs":[
            {"state":{"index":1,"entries":[{"url":"https://later.example/","title":"Later"}]}},
            {"index":1,"entries":[{"url":"https://flat.example/","title":"Flat"}]}]}]}
        """))

    #expect(
      session.tabs == [
        .init(address: "https://mail.example/", title: "Mail", isPinned: true),
        .init(address: "https://plan.example/", title: "Plan", group: "g1"),
        .init(address: "https://last.example/"), .init(),
        .init(address: "https://later.example/", title: "Later", group: "g2"),
        .init(address: "https://flat.example/", title: "Flat", group: "g2"),
      ])
    #expect(session.groupNames == ["g1": "Summer", "g2": "Later"])
  }

  @Test(arguments: [Int.min, -1, 0, 3, Int.max])
  func aPlaceOutsideThePagesGivesTheLastPage(_ place: Int) throws {
    let pages = #"[{"url":"https://first.example/"},{"url":"https://last.example/"}]"#
    let session = try FirefoxSessionReader.read(
      packedSession(#"{"windows":[{"tabs":[{"index":\#(place),"entries":\#(pages)}]}]}"#))

    #expect(session.tabs == [.init(address: "https://last.example/")])
  }

  @Test func otherAndDamagedFilesAreRefused() throws {
    let good = try packedSession(#"{"windows":[]}"#)
    #expect(try FirefoxSessionReader.read(good) == ForeignTabs())

    var wrongSize = good
    wrongSize[8] += 1
    var hugeSize = good
    hugeSize[11] = 0xFF
    let refused = [
      Data(), Data("mozLz40\0".utf8), good.prefix(12), good.dropLast(3), wrongSize, hugeSize,
      Data("other".utf8) + good, try packedSession("[]"), try packedSession("no JSON"),
      try packedSession(#"{"windows":{}}"#),
    ]
    for data in refused {
      #expect(throws: BrowserImport.ImportError.self) { try FirefoxSessionReader.read(data) }
    }
  }
}

/// JSON in the packing that Firefox gives its files.
func packedSession(_ json: String) throws -> Data {
  let source = Data(json.utf8)
  var packed = Data(count: source.count * 2 + 64)
  let size = packed.withUnsafeMutableBytes { target in
    source.withUnsafeBytes { source in
      compression_encode_buffer(
        target.bindMemory(to: UInt8.self).baseAddress!, target.count,
        source.bindMemory(to: UInt8.self).baseAddress!, source.count, nil, COMPRESSION_LZ4_RAW)
    }
  }
  if size == 0 {
    // Too short to pack. Such a block has the number of bytes and then the bytes as they are.
    try #require(source.count < 15)
    packed = Data([UInt8(source.count << 4)]) + source
  } else {
    packed = packed.prefix(size)
  }
  var file = Data("mozLz40\0".utf8)
  file.append(littleEndian: UInt32(source.count))
  return file + packed
}
