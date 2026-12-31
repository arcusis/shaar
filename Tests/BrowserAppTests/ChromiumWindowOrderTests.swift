// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge
import Testing

/// The bridge looks up the engine's Objective-C class by name and installs its hook once.
/// Each incompatible engine needs a fresh process so it cannot consume the other tests' once token.
@Suite @MainActor
struct ChromiumWindowOrderTests {
  @Test func closingHoldsOnlyTheClosingHostsNotification() throws {
    let host = try OrderWindow.registerHost(method: #selector(OrderWindow.recordOrder))
    let derived = try OrderWindow.register("WindowOrderObservingSubclass", of: host)
    let other = host.init(probe: ())
    let unrelated = UnrelatedOrderWindow(probe: ())

    for type in [host, derived] {
      let window = type.init(probe: ())
      window.duringOrder = {
        other.sendOrder()
        #expect(ARCOrderOutClosingWindow(unrelated) == nil)
      }
      let prior = other.deliveries
      let notify = try #require(ARCOrderOutClosingWindow(window))
      #expect(!window.isVisible && window.deliveries == 0)
      #expect(other.deliveries == prior + 1 && unrelated.deliveries == prior + 1)
      notify()
      #expect(window.deliveries == 1)

      // A normal order must not inherit the closing marker.
      window.orderOut(nil)
      #expect(window.deliveries == 2)
      window.shown = true
      let cancelled = try #require(ARCOrderOutClosingWindow(window))
      window.shown = true
      window.sendOrder()
      cancelled()
      #expect(window.deliveries == 3)

      // A nested close posts twice but the outer call owns the only deferred update.
      window.duringOrder = { [weak window] in
        guard let window else { return }
        #expect(ARCOrderOutClosingWindow(window) == nil)
      }
      let again = try #require(ARCOrderOutClosingWindow(window))
      #expect(window.deliveries == 3 && window.orders == 5)
      again()
      #expect(window.deliveries == 4)

      window.posts = false
      #expect(ARCOrderOutClosingWindow(window) == nil)
      #expect(window.deliveries == 4)
    }
  }

  @Test func preparePreWarmsAndOrderOutTogglesEngineVisibilityDeferral() async {
    await #expect(processExitsWith: .success) { @MainActor in
      let host = try OrderWindow.registerHost(method: #selector(OrderWindow.recordOrder))
      let deferredType = try OrderWindow.register("VisibilityDeferringOrderWindow", of: host)
      let setter = NSSelectorFromString("setShaarDeferVisibilityUpdates:")
      let impl = try #require(
        class_getInstanceMethod(
          OrderWindow.self, #selector(OrderWindow.recordVisibilityDeferral(_:))))
      _ = class_addMethod(
        deferredType, setter, method_getImplementation(impl), method_getTypeEncoding(impl))

      let window = deferredType.init(probe: ())
      ARCPrepareClosingWindowOrderDeferral(window)
      window.posts = false
      window.duringOrder = { [weak window] in
        try? #require(window?.visibilityDeferred == true)
      }
      let notify = try #require(ARCOrderOutClosingWindow(window))
      try #require(!window.visibilityDeferred)
      try #require(window.visibilityDeferralLog == [true, false])
      try #require(window.deliveries == 0)
      notify()
      try #require(window.deliveries == 1)
    }
  }

  @Test func missingSelectorOrdersOutNormally() async {
    await #expect(processExitsWith: .success) { @MainActor in
      let host = try OrderWindow.registerHost(method: nil)
      let window = host.init(probe: ())
      try #require(ARCOrderOutClosingWindow(window) == nil)
      try #require(window.orders == 1 && !window.isVisible)
      try #require(!window.responds(to: OrderWindow.ordered))
    }
  }

  @Test func incompatibleSelectorKeepsItsImplementation() async {
    await #expect(processExitsWith: .success) { @MainActor in
      let host = try OrderWindow.registerHost(method: #selector(OrderWindow.orderResult))
      let window = host.init(probe: ())
      try #require(ARCOrderOutClosingWindow(window) == nil)
      try #require(window.orders == 1 && !window.isVisible && window.deliveries == 1)
    }
  }
}

/// These windows never enter the AppKit window list. Only the simulated visibility changes.
@MainActor
private class OrderWindow: NSWindow {
  static let ordered = NSSelectorFromString("postOrdered")
  var shown = true
  var posts = true
  var orders = 0
  var deliveries = 0
  var visibilityDeferred = false
  var visibilityDeferralLog: [Bool] = []
  var duringOrder: (() -> Void)?

  @objc func recordVisibilityDeferral(_ deferred: Bool) {
    visibilityDeferred = deferred
    visibilityDeferralLog.append(deferred)
  }

  required init(probe: Void) {
    _ = NSApplication.shared
    super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
    isReleasedWhenClosed = false
  }

  override var isVisible: Bool { shown }

  override func orderOut(_ sender: Any?) {
    orders += 1
    shown = false
    let action = duringOrder
    duringOrder = nil
    action?()
    if posts { sendOrder() }
  }

  func sendOrder() {
    if responds(to: Self.ordered) { _ = perform(Self.ordered) }
  }

  @objc func recordOrder() { deliveries += 1 }

  @objc func orderResult() -> NSString {
    recordOrder()
    return "ordered"
  }

  static func registerHost(method: Selector?) throws -> OrderWindow.Type {
    try register("ShaarPageHostWindow", of: OrderWindow.self, method: method)
  }

  static func register(
    _ name: String, of parent: OrderWindow.Type, method: Selector? = nil
  ) throws -> OrderWindow.Type {
    let type: AnyClass = try #require(objc_allocateClassPair(parent, name, 0))
    if let method {
      let source = try #require(class_getInstanceMethod(parent, method))
      try #require(
        class_addMethod(
          type, ordered, method_getImplementation(source), method_getTypeEncoding(source)))
    }
    objc_registerClassPair(type)
    return try #require(type as? OrderWindow.Type)
  }
}

private final class UnrelatedOrderWindow: OrderWindow {
  @objc func postOrdered() { recordOrder() }
}
