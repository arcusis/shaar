// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol
  import Synchronization
  import Testing

  @testable import ArcusisBrowser

  @MainActor @Suite struct AgentPageWaitTests {
    private static let loaded = AgentPageWait.Tab(
      address: "https://site.example/orders/7?token=abc#top", isLoading: false)

    private func isMet(
      _ condition: AgentWaitCondition, on body: String = "<p>Text</p>",
      tab: AgentPageWait.Tab = loaded
    ) async throws -> Bool {
      let page = try AgentPage(body)
      do {
        _ = try await AgentPageWait(for: condition, milliseconds: 0).run(
          tab: { tab }, read: { page })
        return true
      } catch let error as AgentControlError where error.code == .timeout {
        return false
      }
    }

    private func code(_ condition: AgentWaitCondition) -> AgentErrorCode? {
      do throws(AgentControlError) { _ = try AgentPageWait(for: condition) } catch {
        return error.code
      }
      return nil
    }

    @Test func aTextIsFoundAsASnapshotShowsIt() async throws {
      let body = "<p>Your <b>order</b>\n is ready</p><p>Thank you</p>"
      for text in ["order", "Your  order is", "ready Thank"] {
        #expect(try await isMet(.text(text), on: body), "\(text)")
      }
      for text in ["Order", "your order", "shipped"] {
        #expect(try await !isMet(.text(text), on: body), "\(text)")
      }
    }

    /// Whoever may ask for one letter after the other finds out everything.
    @Test func whatASnapshotWithholdsCannotBeWaitedFor() async throws {
      let card = "4111 1111 1111 1111"
      #expect(try await !isMet(.text("4"), on: "<p>\(card)</p>"))
      #expect(try await !isMet(.text("Secret"), on: "<p unseen=''>Secret</p>"))
      #expect(
        try await !isMet(.text("Ad"), on: "<iframe src='https://ads.example/'><p>Ad</p></iframe>"))
      #expect(try await isMet(.address("site.example/orders/")))
      #expect(try await !isMet(.address("abc")))
      #expect(try await !isMet(.address("top")))
      #expect(code(.address("orders/7?token=a")) == .invalidArgument)
      #expect(code(.address("7#t")) == .invalidArgument)
    }

    @Test func nothingIsNoCondition() {
      #expect(code(.text("")) == .invalidArgument && code(.text(" \n")) == .invalidArgument)
      #expect(code(.address("")) == .invalidArgument)
      #expect(code(.loaded) == nil && code(.text("a")) == nil)
    }

    @Test func aPageThatLoadsIsNotLoaded() async throws {
      #expect(try await isMet(.loaded))
      let loading = AgentPageWait.Tab(address: Self.loaded.address, isLoading: true)
      #expect(try await !isMet(.loaded, tab: loading))
    }

    @Test func nobodyWaitsLongerThanAllowed() throws {
      let longest = AgentMethod.longestWaitMilliseconds
      #expect(try AgentPageWait(for: .loaded, milliseconds: .max).timeout == .milliseconds(longest))
      #expect(try AgentPageWait(for: .loaded, milliseconds: -5).timeout == .zero)
    }

    @Test func itLooksAgainUntilThePageIsReady() async throws {
      var pages = [try AgentPage("<p>Please wait</p>"), nil, try AgentPage("<p>Ready</p>")]
      let took = try await AgentPageWait(for: .text("Ready")).run(
        clock: SleepClock(),
        tab: { Self.loaded },
        read: {
          guard let page = pages.removeFirst() else {
            throw AgentControlError(.staleRef, "The page changed while Shaar read it. Try again.")
          }
          return page
        })
      #expect(pages.isEmpty && took == AgentPageWait.pause * 2)
    }

    @Test func itGivesUpWhenTheTimeIsOver() async throws {
      let clock = SleepClock()
      let start = clock.now
      var looks = 0
      let wait = try AgentPageWait(for: .loaded, milliseconds: 600)
      let error = await #expect(throws: AgentControlError.self) {
        _ = try await wait.run(
          clock: clock,
          tab: {
            looks += 1
            return AgentPageWait.Tab(address: Self.loaded.address, isLoading: true)
          }, read: { try AgentPage("") })
      }
      #expect(error?.code == .timeout)
      // At 0, 250, 500 and 600 milliseconds.
      #expect(looks == 4 && start.duration(to: clock.now) == .milliseconds(600))
    }

    @Test func itWaitsForAPageThatHasNotArrivedYet() async throws {
      var hasArrived = false
      _ = try await AgentPageWait(for: .loaded).run(
        clock: SleepClock(),
        tab: {
          defer { hasArrived = true }
          guard hasArrived else { throw AgentControlError(.busy, "The page has not arrived yet.") }
          return Self.loaded
        }, read: { try AgentPage("") })
      #expect(hasArrived)
    }

    @Test func anotherErrorEndsIt() async throws {
      let wait = try AgentPageWait(for: .text("Ready"))
      let refused = AgentControlError(.restrictedURLRefused, "Agents cannot read this page.")
      await #expect(throws: refused) {
        _ = try await wait.run(tab: { Self.loaded }, read: { throw refused })
      }
      await #expect(throws: refused) {
        _ = try await wait.run(tab: { throw refused }, read: { try AgentPage("<p>Ready</p>") })
      }
    }

    @Test(.timeLimit(.minutes(1)))
    func aStopEndsItAtOnce() async throws {
      let (asked, wasAsked) = AsyncStream.makeStream(of: Void.self)
      let task = Task {
        try await AgentPageWait(for: .text("Ready")).run(
          tab: { Self.loaded },
          read: {
            wasAsked.yield()
            return try AgentPage("<p>Please wait</p>")
          })
      }
      for await _ in asked { break }
      task.cancel()
      await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
  }

  /// Its time passes only while somebody sleeps, so a busy computer changes nothing.
  private final class SleepClock: Clock {
    private let time = Mutex(ContinuousClock.now)

    var now: ContinuousClock.Instant { time.withLock { $0 } }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
      try Task.checkCancellation()
      time.withLock { $0 = max($0, deadline) }
    }
  }
#endif
