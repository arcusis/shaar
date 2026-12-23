// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct SidebarPointerTests {
  @Test func aNewRowEndsTheOneBeforeAndTellsNoOther() {
    let pointer = SidebarPointer()
    let rows = (0..<3).map { _ in UUID() }
    var ended: [UUID] = []
    func enter(_ row: UUID) { pointer.enter(row) { ended.append(row) } }
    enter(rows[0])
    enter(rows[0])
    #expect(ended.isEmpty)
    // Nobody said that the pointer left the first row.
    enter(rows[1])
    #expect(ended == [rows[0]])
    // That word can also come late.
    pointer.leave(rows[0])
    enter(rows[2])
    #expect(ended == [rows[0], rows[1]])
    pointer.leave(rows[2])
    enter(rows[0])
    #expect(ended == [rows[0], rows[1]])
  }
}
