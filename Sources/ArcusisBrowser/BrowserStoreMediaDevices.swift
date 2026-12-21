// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// A private window's device choice for one site in one tab.
struct VisitMediaDeviceKey: Hashable {
  let tabID: UUID
  let origin: String
}

/// The camera and microphone a site uses, saved with the site's Allow in a profile and kept for
/// the visit only in a private window.
extension BrowserStore {
  /// The saved (or visit) choice for the request's site, before checking connected devices.
  func savedMediaDeviceChoice(for request: WebsitePermissionRequest) -> MediaDeviceChoice {
    guard let origin = SiteOrigin.string(for: request.requestingOrigin) else {
      return MediaDeviceChoice()
    }
    if isPrivate || !request.isSameOriginWithPage {
      return visitMediaDeviceChoices[VisitMediaDeviceKey(tabID: request.tabID, origin: origin)]
        ?? MediaDeviceChoice()
    }
    return preferences.mediaDeviceChoice(on: origin, for: request.profileID)
  }

  /// The devices to grant: requested kinds whose chosen device is still connected. Anything
  /// else uses the system default.
  func grantedMediaDevices(for request: WebsitePermissionRequest) -> MediaDeviceChoice {
    mediaDevices.connected(savedMediaDeviceChoice(for: request), for: request.mediaCaptureKinds)
  }

  /// Allows, dismisses, or blocks the request. On Allow, the kinds the user picked are
  /// remembered first.
  func resolveWebsitePermission(
    _ request: WebsitePermissionRequest, decision: WebsitePermissionDecision,
    pickedDevices: MediaDeviceChoice, pickedKinds: Set<MediaCaptureKind>
  ) {
    if decision == .allow && !pickedKinds.isEmpty && websitePermissionIsCurrent(request) {
      rememberMediaDevices(pickedDevices, kinds: pickedKinds, for: request)
    }
    resolveWebsitePermission(request.id, decision: decision)
  }

  /// Allows or dismisses the request. On Allow, the kinds the user picked are remembered first.
  func resolveWebsitePermission(
    _ request: WebsitePermissionRequest, accepted: Bool,
    pickedDevices: MediaDeviceChoice, pickedKinds: Set<MediaCaptureKind>
  ) {
    resolveWebsitePermission(
      request, decision: accepted ? .allow : .dismiss, pickedDevices: pickedDevices,
      pickedKinds: pickedKinds)
  }

  /// The saved choice Site Controls edits for a page's origin in its profile.
  func mediaDeviceChoice(forOrigin origin: String, profileID: UUID) -> MediaDeviceChoice {
    preferences.mediaDeviceChoice(on: origin, for: profileID)
  }

  /// Saves a profile's choice for a site. Private windows never save one.
  func setMediaDevice(
    _ deviceID: String?, for kind: MediaCaptureKind, origin: String, profileID: UUID
  ) {
    guard !isPrivate else { return }
    var choice = preferences.mediaDeviceChoice(on: origin, for: profileID)
    choice[kind] = deviceID
    preferences.setMediaDeviceChoice(choice, on: origin, for: profileID)
  }

  private func rememberMediaDevices(
    _ picked: MediaDeviceChoice, kinds: Set<MediaCaptureKind>, for request: WebsitePermissionRequest
  ) {
    guard let origin = SiteOrigin.string(for: request.requestingOrigin) else { return }
    let kinds = kinds.intersection(request.mediaCaptureKinds)
    let choice = savedMediaDeviceChoice(for: request).replacing(kinds, from: picked)
    if isPrivate || !request.isSameOriginWithPage {
      visitMediaDeviceChoices[VisitMediaDeviceKey(tabID: request.tabID, origin: origin)] = choice
    } else {
      preferences.setMediaDeviceChoice(choice, on: origin, for: request.profileID)
    }
  }
}
