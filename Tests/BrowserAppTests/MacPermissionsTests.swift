// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct MacPermissionsCancellationTests {
  @Test func expiredRequestDoesNotStartAPrompt() async {
    let granted = await MacNotifications.answer(within: .zero) {
      Issue.record("Started an expired request")
      return true
    }
    #expect(!granted)
  }

  @Test func cancellationWhileReadingSettingsDiscardsALateGrant() async {
    let request = Task {
      await MacNotifications.waitUntilAllowed {
        withUnsafeCurrentTask { $0?.cancel() }
        return true
      }
    }
    #expect(await request.value == false)
  }

  @Test(.timeLimit(.minutes(1))) func cancellingTheCallerEndsPolling() async {
    let (starts, start) = AsyncStream.makeStream(of: Void.self)
    let (stops, stop) = AsyncStream.makeStream(of: Void.self)
    let request = Task {
      await MacNotifications.answer(within: .seconds(120)) {
        defer { stop.yield() }
        return await MacNotifications.waitUntilAllowed(every: .seconds(120)) {
          start.yield()
          return false
        }
      }
    }
    for await _ in starts { break }
    request.cancel()
    #expect(await request.value == false)
    for await _ in stops { break }
  }
}

@Test func macPermissionsExposeStableIdentityAndPresentation() {
  #expect(
    MacPermission.allCases.map(\.id) == [
      "camera", "microphone", "location", "notifications", "screenRecording",
    ])
  #expect(
    MacPermission.allCases.map(\.symbol) == [
      "camera", "mic", "location", "bell.badge", "rectangle.dashed.badge.record",
    ])
  #expect(
    MacPermission.allCases.map(\.title) == [
      "Camera", "Microphone", "Location", "Notifications", "Screen Recording",
    ])
}

@Test func macPermissionsLinkToTheirSystemSettingsPrivacyPanes() throws {
  let expected: [(MacPermission, String)] = [
    (.camera, "Privacy_Camera"),
    (.microphone, "Privacy_Microphone"),
    (.location, "Privacy_LocationServices"),
    (.screenRecording, "Privacy_ScreenCapture"),
  ]
  for (permission, anchor) in expected {
    let url = try #require(permission.settingsURL)
    #expect(url.scheme == "x-apple.systempreferences")
    #expect(url.absoluteString.hasSuffix(anchor))
  }

  let notifications = try #require(MacPermission.notifications.settingsURL)
  #expect(notifications.scheme == "x-apple.systempreferences")
  #expect(notifications.absoluteString.contains("com.apple.Notifications-Settings.extension?id="))
}

/// Somebody who leaves the question of macOS open has not said yes.
@Test func anOpenQuestionOfMacOSIsNoYes() async {
  let never: @MainActor () async -> Bool = {
    try? await Task.sleep(for: .seconds(60))
    return true
  }
  #expect(await MacNotifications.answer(within: .milliseconds(20), never) == false)
  for isAllowed in [true, false] {
    #expect(await MacNotifications.answer(within: .seconds(60)) { isAllowed } == isAllowed)
  }
}

/// macOS reports a refusal also while its question is open, and the user can answer it late (#4435).
@Test @MainActor func aYesToMacOSCountsWhileTheWebsiteWaits() async {
  var states = [false, false, true]
  #expect(
    await MacNotifications.waitUntilAllowed(every: .milliseconds(1)) { states.removeFirst() })
  #expect(states.isEmpty)
}

@Test @MainActor func aCancelledWaitForMacOSEnds() async {
  var looks = 0
  let waiting = Task {
    await MacNotifications.waitUntilAllowed(every: .milliseconds(1)) {
      looks += 1
      if looks == 3 { withUnsafeCurrentTask { $0?.cancel() } }
      return false
    }
  }
  #expect(await waiting.value == false)
  #expect(looks == 3)
}

/// Otherwise Shaar would go on looking until it quits.
@Test(.timeLimit(.minutes(1))) @MainActor
func theQuestionToMacOSEndsWithTheWaitOfTheWebsite() async {
  let (ends, end) = AsyncStream.makeStream(of: Void.self)
  let answer = await MacNotifications.answer(within: .milliseconds(1)) {
    while !Task.isCancelled { await Task.yield() }
    end.yield()
    return true
  }
  #expect(!answer)
  for await _ in ends { break }  // Runs into the time limit when nobody ends the question.
}

@Test func aProvisionalDenialWhileMacOSAsksIsNotShown() {
  #expect(MacNotifications.noticeStatus(.denied, awaitingAnswer: true) == .notDetermined)
  #expect(MacNotifications.noticeStatus(.denied, awaitingAnswer: false) == .denied)
  #expect(MacNotifications.noticeStatus(.allowed, awaitingAnswer: true) == .allowed)
}

@Test @MainActor func onlyAnAllowedSiteWithDeniedMacAccessShowsTheNotice() {
  for site: SitePermissionValue? in [nil, .ask, .block, .allow] {
    #expect(!NotificationAccessNote.shouldShow(site: site, macOS: .notDetermined))
    #expect(NotificationAccessNote.shouldShow(site: site, macOS: .denied) == (site == .allow))
    #expect(!NotificationAccessNote.shouldShow(site: site, macOS: .allowed))
  }
}

@Test func notificationSettingsActionAndExplanationAreLocalized() {
  for (key, hebrew) in [
    ("macOS is blocking notifications from Shaar.", "מערכת macOS חוסמת התראות מ־Shaar."),
    ("Open Notification Settings", "פתיחת הגדרות ההתראות"),
  ] {
    #expect(PanelsL10n.string(key, language: .english) == key)
    #expect(PanelsL10n.string(key, language: .hebrew) == hebrew)
  }
}
