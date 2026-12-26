// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

extension BrowserEngine {
  /// Current local-page state for the selected tab. Framework tools and the agent bridge can
  /// consume this without coupling to toolbar presentation.
  var selectedDevelopmentPage: DevelopmentPage? {
    guard DevelopmentModePreference.isEnabled, let target = siteControlTarget else { return nil }
    let page =
      developmentPageURLs[target.tabID] == target.url
      ? developmentPages[target.tabID] ?? DevelopmentPage.detect(url: target.url)
      : DevelopmentPage.detect(url: target.url)
    return page.isDevelopmentPage ? page : nil
  }

  var isDevelopmentPage: Bool { selectedDevelopmentPage?.isDevelopmentPage == true }
  var detectedFramework: DevelopmentFramework? { selectedDevelopmentPage?.detectedFramework }

  func updateDevelopmentPage(tabID: UUID, url: URL, loading: Bool) {
    let page = DevelopmentPage.detect(url: url)
    let previousURL = developmentPageURLs[tabID]
    if loading || previousURL != url {
      cancelDevelopmentProbe(tabID: tabID)
      developmentProbeRequests[tabID] = UUID()
    }
    if loading || developmentProbedURLs[tabID] != url { developmentPages[tabID] = page }
    developmentPageURLs[tabID] = url
    if loading { developmentProbedURLs[tabID] = nil }
    guard !loading, page.isDevelopmentPage,
      developmentProbedURLs[tabID] != url,
      let profileID = store?.session.profileID(forTabID: tabID)
    else { return }
    developmentProbedURLs[tabID] = url
    let request = developmentProbeRequests[tabID] ?? UUID()
    developmentProbeRequests[tabID] = request
    developmentProbeTasks[tabID] = Task { [weak self] in
      // The navigation callback may arrive before the document exposes its framework markers.
      do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      guard !Task.isCancelled else { return }
      defer { self?.finishDevelopmentProbe(tabID: tabID, request: request) }
      guard
        self?.developmentProbeRequests[tabID] == request,
        self?.store?.session.page(forTabID: tabID)?.tab.url == url,
        self?.store?.session.profileID(forTabID: tabID) == profileID,
        let runtime = self?.runtime, let windowID = self?.windowID,
        runtime.windowID(forTabID: tabID.uuidString) == windowID
      else { return }
      do {
        let result = try await DeveloperPageModel.call(
          "Runtime.evaluate",
          params: ["expression": Self.frameworkMarkerScript, "returnByValue": true],
          target: SiteControlTarget(tabID: tabID, profileID: profileID, url: url),
          runtime: runtime, windowID: windowID)
        guard let text = (result["result"] as? [String: Any])?["value"] as? String,
          let data = text.data(using: .utf8),
          let markers = try? JSONDecoder().decode(PageMarkerSnapshot.self, from: data),
          !Task.isCancelled,
          self?.developmentProbeRequests[tabID] == request,
          self?.store?.session.profileID(forTabID: tabID) == profileID,
          self?.store?.session.page(forTabID: tabID)?.tab.url == url
        else { return }
        self?.developmentPages[tabID] = DevelopmentPage.detect(
          url: url,
          markers: DevelopmentPageMarkers(
            resourcePaths: markers.resourcePaths, documentMarkers: markers.documentMarkers))
      } catch {
        // The local page can navigate while the probe runs; URL eligibility remains valid.
      }
    }
  }

  private func finishDevelopmentProbe(tabID: UUID, request: UUID) {
    guard developmentProbeRequests[tabID] == request else { return }
    developmentProbeTasks[tabID] = nil
  }

  func cancelDevelopmentProbe(tabID: UUID) {
    developmentProbeTasks.removeValue(forKey: tabID)?.cancel()
  }

  func cancelDevelopmentProbeTasks() {
    for task in developmentProbeTasks.values { task.cancel() }
    developmentProbeTasks.removeAll()
  }

  private static let frameworkMarkerScript = """
    JSON.stringify({
      resourcePaths: performance.getEntriesByType('resource').slice(0, 200).map(x => {
        try { return new URL(x.name).pathname; } catch { return ''; }
      }),
      documentMarkers: [
        document.querySelector('#__next') ? '__next' : '',
        document.querySelector('[ng-version]') ? 'ng-version' : '',
        document.querySelector('#__nuxt') ? '__nuxt' : '',
        document.querySelector('astro-island') ? 'astro-island' : '',
        typeof window.__remixContext !== 'undefined' ? '__remix' : '',
        document.querySelector('[data-sveltekit-preload-data]') ? 'sveltekit' : ''
      ].filter(Boolean)
    })
    """
}

private struct PageMarkerSnapshot: Decodable {
  let resourcePaths: [String]
  let documentMarkers: [String]
}

enum DevelopmentModePreference {
  static let key = "developmentModeEnabled"
  static var isEnabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
}
