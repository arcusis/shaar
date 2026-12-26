// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

struct DeveloperSimulation: Codable, Equatable, Sendable {
  enum Device: String, Codable, CaseIterable { case desktop, phone, tablet }
  enum Network: String, Codable, CaseIterable { case normal, fast4G, slow3G, offline }
  enum ColorScheme: String, Codable, CaseIterable { case system, light, dark }
  enum CPU: Int, Codable, CaseIterable {
    case normal = 1
    case four = 4
    case six = 6
  }
  enum Location: String, Codable, CaseIterable { case actual, sanFrancisco, london }
  enum Timezone: String, Codable, CaseIterable { case system, newYork, tokyo }
  enum Language: String, Codable, CaseIterable { case system, english, french, hebrew }

  var device = Device.desktop
  var network = Network.normal
  var cpu = CPU.normal
  var location = Location.actual
  var timezone = Timezone.system
  var language = Language.system
  var colorScheme = ColorScheme.system
  var disableCache = false
  var darkMode: Bool {
    get { colorScheme == .dark }
    set { colorScheme = newValue ? .dark : .system }
  }
  var reducedMotion = false
  var isActive: Bool { self != Self() }

  var locale: String {
    switch language {
    case .system: ""
    case .english: "en-US"
    case .french: "fr-FR"
    case .hebrew: "he-IL"
    }
  }

  /// Every apply includes clear operations, so a tab never carries another site's overrides.
  func commands(userAgent: String? = nil, clearingLanguage: Bool = false) -> [(
    String, [String: Any]
  )] {
    var calls: [(String, [String: Any])] = []
    if device == .desktop {
      calls.append(("Emulation.clearDeviceMetricsOverride", [:]))
    } else {
      let phone = device == .phone
      calls.append(
        (
          "Emulation.setDeviceMetricsOverride",
          [
            "width": phone ? 390 : 820, "height": phone ? 844 : 1180,
            "deviceScaleFactor": phone ? 3 : 2, "mobile": true,
          ]
        ))
    }
    // Latency in milliseconds, throughput in bytes per second.
    let limits: (latency: Int, download: Int, upload: Int) =
      switch network {
      case .normal, .offline: (0, -1, -1)
      case .fast4G: (20, 1_250_000, 625_000)
      case .slow3G: (400, 50_000, 50_000)
      }
    calls += [
      ("Emulation.setTouchEmulationEnabled", ["enabled": device != .desktop]),
      ("Network.setCacheDisabled", ["cacheDisabled": disableCache]),
      // Emulation does not require subscribing the command client to network events.
      (
        "Network.emulateNetworkConditions",
        [
          "offline": network == .offline, "latency": limits.latency,
          "downloadThroughput": limits.download,
          "uploadThroughput": limits.upload,
        ]
      ),
      ("Emulation.setCPUThrottlingRate", ["rate": cpu.rawValue]),
    ]
    switch location {
    case .actual: calls.append(("Emulation.clearGeolocationOverride", [:]))
    case .sanFrancisco:
      calls.append(
        (
          "Emulation.setGeolocationOverride",
          ["latitude": 37.7749, "longitude": -122.4194, "accuracy": 1]
        ))
    case .london:
      calls.append(
        (
          "Emulation.setGeolocationOverride",
          ["latitude": 51.5074, "longitude": -0.1278, "accuracy": 1]
        ))
    }
    let zone =
      switch timezone {
      case .system: ""
      case .newYork: "America/New_York"
      case .tokyo: "Asia/Tokyo"
      }
    calls += [
      ("Emulation.setTimezoneOverride", ["timezoneId": zone]),
      ("Emulation.setLocaleOverride", ["locale": locale]),
      (
        "Emulation.setEmulatedMedia",
        [
          "features": [
            [
              "name": "prefers-color-scheme",
              "value": colorScheme == .system ? "" : colorScheme.rawValue,
            ],
            ["name": "prefers-reduced-motion", "value": reducedMotion ? "reduce" : ""],
          ]
        ]
      ),
    ]
    // An empty UA is rejected. Omitting acceptLanguage clears an existing override.
    if let userAgent, language != .system || clearingLanguage {
      var params = ["userAgent": userAgent]
      if language != .system { params["acceptLanguage"] = locale }
      calls.append(("Emulation.setUserAgentOverride", params))
    }
    return calls
  }
}

extension DeveloperSimulation {
  /// Rendering diagnostics belong to the open inspector, never to saved site preferences.
  enum RenderingOverlay: String, CaseIterable {
    case paint = "Overlay.setShowPaintRects"
    case shifts = "Overlay.setShowLayoutShiftRegions"
    case fps = "Overlay.setShowFPSCounter"

    func parameters(enabled: Bool) -> [String: Bool] {
      [self == .fps ? "show" : "result": enabled]
    }

    var title: String {
      switch self {
      case .paint: InspectorToolsL10n.string("Paint flashing")
      case .shifts: InspectorToolsL10n.string("CLS regions")
      case .fps: InspectorToolsL10n.string("FPS overlay")
      }
    }
  }

  init(darkMode: Bool) {
    self.init(colorScheme: darkMode ? .dark : .system)
  }

  init(from decoder: Decoder) throws {
    enum LegacyKey: CodingKey { case darkMode }
    let values = try decoder.container(keyedBy: CodingKeys.self)
    device = try values.decodeIfPresent(Device.self, forKey: .device) ?? .desktop
    network = try values.decodeIfPresent(Network.self, forKey: .network) ?? .normal
    cpu = try values.decodeIfPresent(CPU.self, forKey: .cpu) ?? .normal
    location = try values.decodeIfPresent(Location.self, forKey: .location) ?? .actual
    timezone = try values.decodeIfPresent(Timezone.self, forKey: .timezone) ?? .system
    language = try values.decodeIfPresent(Language.self, forKey: .language) ?? .system
    disableCache = try values.decodeIfPresent(Bool.self, forKey: .disableCache) ?? false
    reducedMotion = try values.decodeIfPresent(Bool.self, forKey: .reducedMotion) ?? false
    if let scheme = try values.decodeIfPresent(ColorScheme.self, forKey: .colorScheme) {
      colorScheme = scheme
    } else {
      let legacy = try decoder.container(keyedBy: LegacyKey.self)
      darkMode = try legacy.decodeIfPresent(Bool.self, forKey: .darkMode) ?? false
    }
  }
}
