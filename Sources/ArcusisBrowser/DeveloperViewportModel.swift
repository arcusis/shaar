// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge
import Observation

enum ViewportDevice: String, CaseIterable {
  case iphone15Pro, ipad, pixel8, desktop, desktop1440

  var size: CGSize {
    switch self {
    case .iphone15Pro: CGSize(width: 393, height: 852)
    case .ipad: CGSize(width: 820, height: 1180)
    case .pixel8: CGSize(width: 412, height: 915)
    case .desktop: CGSize(width: 1280, height: 800)
    case .desktop1440: CGSize(width: 1440, height: 900)
    }
  }

  var insets: ViewportInsets {
    switch self {
    case .iphone15Pro: ViewportInsets(top: 59, bottom: 34)
    case .ipad: ViewportInsets(top: 24, bottom: 20)
    case .pixel8: ViewportInsets(top: 24, bottom: 24)
    case .desktop, .desktop1440: ViewportInsets()
    }
  }
}

struct ViewportInsets: Equatable {
  var top = 0
  var right = 0
  var bottom = 0
  var left = 0

  var payload: [String: Int] {
    ["top": top, "right": right, "bottom": bottom, "left": left]
  }

  func rotated(clockwise: Bool) -> Self {
    clockwise
      ? Self(top: left, right: top, bottom: right, left: bottom)
      : Self(top: right, right: bottom, bottom: left, left: top)
  }
}

enum ViewportMatrix: String, CaseIterable {
  case responsive = "Responsive Trio"
  case theme = "Theme Pair"
  case bidi = "BiDi Pair"

  enum Variant: Equatable { case standard, light, dark, english, hebrew }

  var panes: [(ViewportDevice, Variant)] {
    switch self {
    case .responsive: [(.iphone15Pro, .standard), (.ipad, .standard), (.desktop1440, .standard)]
    case .theme: [(.desktop, .light), (.desktop, .dark)]
    case .bidi: [(.desktop, .english), (.desktop, .hebrew)]
    }
  }
}

struct DeveloperViewport: Identifiable {
  let id: Int
  let device: ViewportDevice
  let variant: ViewportMatrix.Variant
  var rotated: Bool
  var insets: ViewportInsets
  var image: NSImage?
  var url: String?
  var frameFailed = false

  var size: CGSize {
    rotated ? CGSize(width: device.size.height, height: device.size.width) : device.size
  }

  var defaultInsets: ViewportInsets {
    rotated ? device.insets.rotated(clockwise: true) : device.insets
  }
}

/// One workbench owns the hidden children of one regular tab. Panel recording has its own
/// lease and event receiver. Never send a panel leaseID to a viewport operation.
@MainActor @Observable
final class DeveloperViewportModel {
  let target: TabPanelLeaseCenter.Target
  private let runtime: ARCChromiumRuntime
  private(set) var matrix = ViewportMatrix.responsive
  private(set) var viewports: [DeveloperViewport] = []
  private(set) var busy = false
  private(set) var failed = false
  private var leaseID: Int?
  @ObservationIgnored private var capturing: Set<Int> = []
  @ObservationIgnored private var revision = 0

  // OPEN is idempotent per tab. A late reply must not close a replacement stage's lease.
  private static var owners: [TabPanelLeaseCenter.Target: UUID] = [:]
  @ObservationIgnored private var owner: UUID?

  init(runtime: ARCChromiumRuntime, target: TabPanelLeaseCenter.Target) {
    self.runtime = runtime
    self.target = target
  }

  isolated deinit { close() }

  var canAdd: Bool { leaseID != nil && !busy && viewports.count < 4 }
  var canRemove: Bool { !busy && viewports.count > 1 }

  func start(_ selection: ViewportMatrix) {
    guard !busy else { return }
    close()
    matrix = selection
    guard Self.owners[target] == nil else {
      failed = true
      return
    }
    busy = true
    let token = UUID()
    owner = token
    Self.owners[target] = token
    runtime.viewportRequest(
      .open, payload: [:], tabID: target.tabID, profileID: target.profileID,
      windowID: target.windowID
    ) { [weak self, runtime, target] reply, error in
      let id = reply?["leaseID"] as? Int
      guard let self, self.owner == token else {
        if Self.owners[target] == nil, let id, id > 0 {
          Self.release(id, runtime: runtime, target: target)
        }
        return
      }
      guard error == nil, let id, id > 0 else { return self.failSetup() }
      self.leaseID = id
      self.installNextPane()
    }
  }

  private func installNextPane() {
    let panes = matrix.panes
    guard viewports.count < panes.count else {
      busy = false
      refresh()
      return
    }
    let (device, variant) = panes[viewports.count]
    insert(device, variant: variant, rotated: false, installing: true)
  }

  func close() {
    if owner == Self.owners[target] { Self.owners[target] = nil }
    owner = nil
    let id = leaseID
    leaseID = nil
    capturing.removeAll()
    viewports.removeAll()
    busy = false
    failed = false
    if let id { Self.release(id, runtime: runtime, target: target) }
  }

  private static func release(
    _ id: Int, runtime: ARCChromiumRuntime, target: TabPanelLeaseCenter.Target
  ) {
    runtime.viewportRequest(
      .close, payload: ["leaseID": id], tabID: target.tabID, profileID: target.profileID,
      windowID: target.windowID
    ) { _, _ in }
  }

  private func failSetup() {
    close()
    failed = true
  }

  private func request(
    _ operation: ARCViewportOperation, _ payload: [String: Any],
    completion: @escaping @MainActor (DeveloperViewportModel, [String: Any]?) -> Void
  ) {
    guard let leaseID, let owner else { return }
    let viewportID = payload["viewportID"] as? Int
    var args = payload
    args["leaseID"] = leaseID
    runtime.viewportRequest(
      operation, payload: args, tabID: target.tabID, profileID: target.profileID,
      windowID: target.windowID
    ) { [weak self] reply, error in
      guard let self, self.owner == owner else { return }
      // The engine cancels pending frames when removing a child. A source navigation
      // instead expires the lease. Stop polling once its target is gone.
      if operation == .frame, let failure = error as NSError?,
        failure.domain == "org.arcusis.shaar.engine.devtools",
        failure.code != 3, failure.code != 11,  // SHAAR_NOT_READY and SHAAR_CANCELLED can retry.
        self.viewports.contains(where: { $0.id == viewportID })
      {
        return self.failSetup()
      }
      completion(self, error == nil ? reply : nil)
    }
  }

  func add(_ device: ViewportDevice, rotated: Bool = false) {
    guard canAdd else { return }
    busy = true
    insert(device, variant: .standard, rotated: rotated, installing: false)
  }

  private func insert(
    _ device: ViewportDevice, variant: ViewportMatrix.Variant, rotated: Bool, installing: Bool
  ) {
    let width = rotated ? device.size.height : device.size.width
    let height = rotated ? device.size.width : device.size.height
    request(.add, ["preset": device.rawValue, "width": Int(width), "height": Int(height)]) {
      model, reply in
      guard let id = reply?["viewportID"] as? Int, id > 0,
        !model.viewports.contains(where: { $0.id == id })
      else {
        if installing || reply != nil { return model.failSetup() }
        model.busy = false
        model.failed = true
        return
      }
      model.viewports.append(
        DeveloperViewport(
          id: id, device: device, variant: variant, rotated: rotated,
          insets: rotated ? device.insets.rotated(clockwise: true) : device.insets))
      model.failed = false
      if installing {
        model.installNextPane()
      } else {
        model.busy = false
        model.refresh()
      }
    }
  }

  func remove(_ id: Int) {
    guard canRemove, let index = viewports.firstIndex(where: { $0.id == id }) else { return }
    busy = true
    request(.remove, ["viewportID": id]) { model, reply in
      model.busy = false
      model.failed = reply == nil
      guard reply != nil else { return }
      model.viewports.remove(at: index)
      model.capturing.remove(id)
    }
  }

  func navigate(_ address: String) {
    guard address.utf8.count <= 8192,
      let url = URL(string: address, encodingInvalidCharacters: false),
      let scheme = url.scheme?.lowercased(), url.user == nil, url.password == nil,
      (scheme == "file" && url.path.hasPrefix("/"))
        || (["http", "https"].contains(scheme) && url.host?.isEmpty == false)
    else {
      failed = true
      return
    }
    action(["kind": "navigate", "url": address]) { model in
      for index in model.viewports.indices {
        model.viewports[index].image = nil
        model.viewports[index].url = nil
      }
    }
  }

  func click(_ id: Int, at point: CGPoint, in bounds: CGSize) {
    guard let pane = viewports.first(where: { $0.id == id }),
      bounds.width.isFinite, bounds.height.isFinite,
      point.x >= 0, point.y >= 0, point.x < bounds.width, point.y < bounds.height
    else { return }
    // Map once to the source's CSS pixels. Chromium scales and broadcasts to all peers.
    action([
      "kind": "click", "viewportID": id,
      "x": Int(point.x / bounds.width * pane.size.width),
      "y": Int(point.y / bounds.height * pane.size.height),
    ])
  }

  func scroll(_ id: Int, deltaX: Int, deltaY: Int) {
    guard viewports.contains(where: { $0.id == id }), (-2000...2000).contains(deltaX),
      (-2000...2000).contains(deltaY), deltaX != 0 || deltaY != 0
    else { return }
    action(["kind": "scroll", "viewportID": id, "deltaX": deltaX, "deltaY": deltaY])
  }

  func rotate(_ id: Int) {
    guard let index = viewports.firstIndex(where: { $0.id == id }) else { return }
    action(["kind": "rotate", "viewportID": id]) { model in
      var pane = model.viewports[index]
      pane.insets = pane.insets.rotated(clockwise: !pane.rotated)
      pane.rotated.toggle()
      pane.image = nil
      model.viewports[index] = pane
    }
  }

  func safeArea(_ id: Int, insets: ViewportInsets) {
    guard let index = viewports.firstIndex(where: { $0.id == id }),
      insets.payload.values.allSatisfy({ (0...200).contains($0) })
    else { return }
    action(["kind": "safeArea", "viewportID": id, "insets": insets.payload]) { model in
      model.viewports[index].insets = insets
    }
  }

  private func action(
    _ payload: [String: Any], update: (@MainActor (DeveloperViewportModel) -> Void)? = nil
  ) {
    guard !busy, leaseID != nil else { return }
    busy = update != nil
    request(.action, payload) { model, reply in
      if update != nil { model.busy = false }
      model.failed = reply == nil
      guard reply != nil, let update else { return }
      model.revision += 1
      update(model)
      model.refresh()
    }
  }

  func refresh() {
    guard !busy else { return }
    let version = revision
    let maxBytes = 8 * 1024 * 1024
    for pane in viewports {
      let id = pane.id
      guard leaseID != nil, capturing.insert(id).inserted else { continue }
      request(.frame, ["viewportID": id]) { model, reply in
        model.capturing.remove(id)
        guard model.revision == version,
          let index = model.viewports.firstIndex(where: { $0.id == id })
        else { return }
        guard let reply, reply["viewportID"] as? Int == id, let url = reply["url"] as? String,
          let encoded = reply["data"] as? String, encoded.utf8.count <= (maxBytes + 2) / 3 * 4,
          let data = Data(base64Encoded: encoded), data.count <= maxBytes,
          data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]), let image = NSImage(data: data)
        else {
          model.viewports[index].frameFailed = true
          return
        }
        model.viewports[index].image = image
        model.viewports[index].url = url
        model.viewports[index].frameFailed = false
      }
    }
  }
}
