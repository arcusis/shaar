// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation
import Synchronization
import Testing

/// The reading of text in pictures once hung in macOS for 18 minutes and held up every test behind
/// it. A stand-in hangs here until the test is over.
@Suite(.timeLimit(.minutes(1))) struct TimeLimitedWorkTests {
  private final class Calls: Sendable {
    let hang = DispatchSemaphore(value: 0)
    private let list = Mutex<[String]>([])
    var all: [String] { list.withLock { $0 } }
    func add(_ call: String) { list.withLock { $0.append(call) } }
  }

  @Test func whatHangsIsDoneInTheOtherWayAndTheNextOnesStartThere() async throws {
    let calls = Calls()
    defer { calls.hang.signal() }
    let work = TimeLimitedWork(name: "Reading", otherWay: "slowly", limit: 1) { calls.add($0) }
    for number in 1...2 {
      let answer = try await work.run { way in
        calls.add("\(number) \(way)")
        if way == .usual { calls.hang.wait() }
        return number
      }
      #expect(answer == number)
    }
    #expect(
      calls.all == [
        "1 usual", "Reading: no answer from macOS in 1 seconds. Trying it slowly.", "1 other",
        "2 other",
      ])
  }

  @Test func workThatHangsInBothWaysFailsWithAClearSentence() async throws {
    let calls = Calls()
    defer { for _ in 0..<2 { calls.hang.signal() } }
    let work = TimeLimitedWork(name: "Reading", otherWay: "slowly", limit: 0.2) { _ in }
    let error = await #expect(throws: TimeLimitedWork.NoAnswer.self) {
      try await work.run { _ in calls.hang.wait() }
    }
    #expect(error?.description.contains("macOS gave no answer") == true)
    // What comes behind it still gets its turn.
    #expect(try await work.run { _ in "next" } == "next")
  }

  @Test func anErrorOfTheWorkIsNoReasonToTryAgain() async throws {
    let calls = Calls()
    let work = TimeLimitedWork(name: "Reading", otherWay: "slowly", limit: 30) { _ in }
    await #expect(throws: VisualTextRecognitionError.unreadableImage) {
      try await work.run { way in
        calls.add("\(way)")
        throw VisualTextRecognitionError.unreadableImage
      }
    }
    #expect(calls.all == ["usual"])
  }
}

/// The other way of reading a picture has to work before it is needed. This test really reads one, so
/// CI has to run it with the others that do (`TEXT_READING_TESTS` in `scripts/ci_support.py`). It is
/// not in the suite above, whose time limit would end it before the reading can say what is wrong.
@Test @MainActor func aPictureIsReadOnTheProcessorOnly() async throws {
  let label = NSTextField(labelWithString: "Forty two windows")
  label.font = .systemFont(ofSize: 40)
  label.textColor = .black
  label.drawsBackground = true
  label.backgroundColor = .white
  label.sizeToFit()
  let picture = try #require(label.bitmapImageRepForCachingDisplay(in: label.bounds))
  label.cacheDisplay(in: label.bounds, to: picture)
  let image = try #require(picture.cgImage)
  let work = TimeLimitedWork(
    name: "Reading a picture on the processor", otherWay: "a second time",
    limit: VisualTextRecognition.limit)
  let read = try await VisualTextRecognition.runWithLockedScreenSkip {
    try await work.run { _ in
      try VisualTextRecognition.recognize(image, way: .other)
        .compactMap { $0.topCandidates(1).first?.string }
    }
  }
  #expect(read == ["Forty two windows"])
}
