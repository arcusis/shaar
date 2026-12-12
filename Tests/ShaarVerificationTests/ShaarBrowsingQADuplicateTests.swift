// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ShaarVerification

@Suite @MainActor struct ShaarBrowsingQADuplicateTests {
  private let source = BrowserTab(url: URL(string: "http://127.0.0.1:8123/light?n=1")!)
  private let sibling = BrowserTab(url: URL(string: "http://127.0.0.1:8123/light?n=2")!)

  private var space: BrowserSpace {
    BrowserSpace(
      profileID: UUID(), name: "Fixture", symbol: "star", tint: .ocean, tabs: [source, sibling],
      splits: [BrowserSplit(tabIDs: [source.id, sibling.id])])
  }

  @Test func requiresSelectedLoopbackFixture() {
    var original = space
    original.selectedTabID = nil
    #expect(ShaarBrowsingQA.DuplicateTabEvidence(original) == nil)
    original.selectedTabID = source.id
    original.tabs[0].url = URL(string: "https://example.invalid/light?n=1")!
    #expect(ShaarBrowsingQA.DuplicateTabEvidence(original) == nil)
  }

  @Test func copyMustPreserveSourceAndSelectExactURLInSameProfile() throws {
    let original = space
    let evidence = try #require(ShaarBrowsingQA.DuplicateTabEvidence(original))
    let copy = BrowserTab(url: source.url)
    var current = original
    current.tabs.append(copy)
    #expect(!evidence.copied(copy.id, in: current))
    current.selectedTabID = copy.id
    #expect(evidence.copied(copy.id, in: current))
    let otherProfile = BrowserSpace(
      id: original.id, profileID: UUID(), name: "Other", symbol: "star", tint: .ocean,
      tabs: current.tabs, selectedTabID: copy.id)
    #expect(!evidence.copied(copy.id, in: otherProfile))
    current.tabs[2].url = sibling.url
    #expect(!evidence.copied(copy.id, in: current))
    current.tabs[2] = copy
    current.tabs[0].url = sibling.url
    #expect(!evidence.copied(copy.id, in: current))
    current.tabs[0] = source
    current.tabs.remove(at: 1)
    #expect(!evidence.copied(copy.id, in: current))
  }

  @Test func restoringOriginalRequiresSelectionSplitAndTabIdentities() throws {
    let original = space
    let evidence = try #require(ShaarBrowsingQA.DuplicateTabEvidence(original))
    #expect(evidence.restored(original))
    var current = original
    current.splits = []
    #expect(!evidence.restored(current))
    current = original
    current.selectedTabID = sibling.id
    #expect(!evidence.restored(current))
    current = original
    current.tabs[1] = BrowserTab(url: sibling.url)
    #expect(!evidence.restored(current))
  }
}
