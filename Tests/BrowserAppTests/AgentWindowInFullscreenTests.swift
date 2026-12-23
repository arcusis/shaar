// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import BrowserTestSupport
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  // An agent opens a window while the user works in a fullscreen one.
  extension AgentTabsTests {
    @Test func withoutFullscreenANewWindowComesBehindAtOnce() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let (_, window) = try await openBehind(in: fixture)
      #expect(window.places == [.below])
    }

    @Test func aNewWindowComesBehindWhenTheUserLeavesFullscreen() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let front = try front(of: fixture)
      front.isFullscreen = true
      let (_, window) = try await openBehind(in: fixture)
      #expect(window.places.isEmpty)
      front.isFullscreen = false
      front.report(NSWindow.didExitFullScreenNotification)
      #expect(await eventually { window.places == [.below] })
    }

    @Test func anAgentWorksInAWindowThatWaitsForFullscreen() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try front(of: fixture).isFullscreen = true
      let (context, window) = try await openBehind(in: fixture)
      let tab = try #require(context.store.session.selectedPage?.tab.id)
      _ = try await fixture.use(tab, by: "Helper")
      // Without a size nothing on the page has a place to click.
      let page = try #require(fixture.runtime.views[tab.uuidString])
      #expect(page.frame.width > 0 && page.frame.height > 0)
      #expect(window.places.isEmpty)
      fixture.inUse.endAll()
      #expect(context.waitsForFullscreen)
      #expect(fixture.host.workspace.workspace.window(context.id) != nil)
    }

    /// The space of a fullscreen window ends a moment after the window.
    @Test func aNewWindowComesBehindWhenTheFullscreenWindowCloses() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let front = try front(of: fixture)
      front.isFullscreen = true
      let (_, window) = try await openBehind(in: fixture)
      front.report(NSWindow.willCloseNotification)
      await mainQueueTurns()
      #expect(window.places.isEmpty)
      reportOtherSpace()
      #expect(await eventually { window.places == [.below] })
    }

    @Test func aNewWindowComesBehindWhenFullscreenClosesOnAnotherSpace() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let front = try front(of: fixture)
      front.isFullscreen = true
      front.isElsewhere = true
      let (_, window) = try await openBehind(in: fixture)
      front.report(NSWindow.willCloseNotification)
      #expect(await eventually { window.places == [.below] })
    }

    @Test func aNewWindowGoesOnWaitingForASecondFullscreenWindow() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let front = try front(of: fixture)
      let other = PlacedWindow()
      other.isReleasedWhenClosed = false
      other.isFullscreen = true
      front.isFullscreen = true
      fixture.runtime.keyWindow = other
      let (_, window) = try await openBehind(in: fixture)
      front.isFullscreen = false
      front.report(NSWindow.didExitFullScreenNotification)
      await mainQueueTurns()
      #expect(window.places.isEmpty)
      other.isFullscreen = false
      other.report(NSWindow.didExitFullScreenNotification)
      #expect(await eventually { window.places == [.below] })
    }

    @Test func aNewWindowWaitsWhileTheFrontOneIsOnItsWayToFullscreen() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let front = try front(of: fixture)
      // The hidden host leaves this out.
      try #require(fixture.host.contexts.values.first).htmlFullscreen.attach(to: front)
      front.report(NSWindow.willEnterFullScreenNotification)
      let (_, window) = try await openBehind(in: fixture)
      reportOtherSpace()
      await mainQueueTurns()
      #expect(window.places.isEmpty)
      front.isFullscreen = true
      front.report(NSWindow.didEnterFullScreenNotification)
      front.report(NSWindow.willExitFullScreenNotification)
      front.isFullscreen = false
      front.report(NSWindow.didExitFullScreenNotification)
      #expect(await eventually { window.places == [.below] })
    }

    @Test func aWindowThatTheUserWentToDoesNotGoBehind() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let front = try front(of: fixture)
      front.isFullscreen = true
      let (_, window) = try await openBehind(in: fixture)
      window.report(NSWindow.didBecomeKeyNotification)
      front.isFullscreen = false
      front.report(NSWindow.didExitFullScreenNotification)
      await mainQueueTurns()
      #expect(window.places.isEmpty)
    }

    @Test func aWindowThatClosesUnseenDoesNotComeBack() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let front = try front(of: fixture)
      front.isFullscreen = true
      let (context, window) = try await openBehind(in: fixture)
      window.report(NSWindow.willCloseNotification)
      #expect(fixture.host.contexts[context.id] == nil)
      front.isFullscreen = false
      front.report(NSWindow.didExitFullScreenNotification)
      await mainQueueTurns()
      #expect(window.places.isEmpty)
    }

    private func front(of fixture: AgentTabsFixture) throws -> PlacedWindow {
      let context = try #require(fixture.host.contexts.values.first)
      return try #require(context.window as? PlacedWindow)
    }

    /// The hidden host leaves out the last step, so the test does it.
    private func openBehind(
      in fixture: AgentTabsFixture
    ) async throws -> (NativeBrowserContext, PlacedWindow) {
      let opened = try await fixture.ask(.windowOpen, ["url": "https://new.example"])
      let id = try #require(opened["id"]?.stringValue.flatMap(UUID.init(uuidString:)))
      let context = try #require(fixture.host.contexts[id])
      fixture.host.placeBehind(context)
      return (context, try #require(context.window as? PlacedWindow))
    }

    private func reportOtherSpace() {
      NSWorkspace.shared.notificationCenter.post(
        name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
    }
  }
#endif
