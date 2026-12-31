// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The Shaar Inspector occupies layout space inside each page card.
struct InspectorPage: View {
  let engine: BrowserEngine
  let tabID: UUID
  var autofocus = true
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.browserChromeAccessibilityOverrides) private var accessibilityOverrides
  var body: some View {
    InspectorPageLayout(
      model: engine.store?.htmlFullscreenFillsWindow == true ? nil : engine.inspectors[tabID],
      page: {
        VStack(spacing: 0) {
          #if !SHAAR_APPSTORE
            if let bridge = engine.developerModels[tabID]?.agentBridge, bridge.needsBanner {
              AgentBridgeBanner(model: bridge)
            }
          #endif
          ChromiumPage(
            engine: engine, tabID: tabID, autofocus: autofocus,
            isInWebKit: engine.webKitTabs.page(tabID) != nil,
            isNativeFile: engine.nativeFileTabs.page(tabID) != nil
          )
          .overlay(alignment: .bottomTrailing) {
            let pillState = engine.localhostErrorPills[tabID]
            let reducePillMotion = BrowserWindow.reduceMotionEnabled(
              systemSetting: reduceMotion, override: accessibilityOverrides.reduceMotion)
            if let state = pillState,
              Self.showsLocalhostErrorPill(state: state, store: engine.store, tabID: tabID)
            {
              PageFloatingOverlay {
                LocalhostErrorPill(
                  state: state,
                  reduceMotion: reducePillMotion,
                  inspector: { inspector(for: state) }
                )
              }
              .id(tabID)
              .padding(12)
            }
          }
          #if !SHAAR_APPSTORE
            .overlay { AgentPointerLayer(tabID: tabID) }
          #endif
          .overlay {
            if let store = engine.store, store.pageWindowTabID == tabID {
              PageInFullscreenPlaceholder(exit: store.exitHTMLFullscreen)
            }
          }
        }
      }
    )
  }

  static func showsLocalhostErrorPill(
    state: LocalhostErrorPillState?, store: BrowserStore?, tabID: UUID
  ) -> Bool {
    showsLocalhostErrorPill(
      count: state?.count ?? 0,
      htmlFullscreenFillsWindow: store?.htmlFullscreenFillsWindow == true,
      pageWindowTabID: store?.pageWindowTabID,
      tabID: tabID,
      commandIsOpen: store?.commandIsOpen == true,
      hasSheet: store?.sheet != nil
    )
  }

  static func showsLocalhostErrorPill(
    count: Int,
    htmlFullscreenFillsWindow: Bool,
    pageWindowTabID: UUID?,
    tabID: UUID,
    commandIsOpen: Bool,
    hasSheet: Bool
  ) -> Bool {
    count > 0
      && !htmlFullscreenFillsWindow
      && pageWindowTabID != tabID
      && !commandIsOpen
      && !hasSheet
  }

  func inspector(for state: LocalhostErrorPillState) -> InspectorModel? {
    guard engine.localhostErrorPills[tabID] === state,
      let target = engine.siteControlTarget, target.tabID == tabID
    else { return nil }
    if let existing = engine.inspectors[tabID] { return existing }
    let model = InspectorModel(target: target, engine: engine)
    engine.inspectors[tabID] = model
    return model
  }
}

extension InspectorModel {
  var viewportTarget: TabPanelLeaseCenter.Target? {
    guard isOpen, !isPrivate, target.origin != nil, let engine, !engine.isClosed,
      engine.store?.session.profileID(forTabID: target.tabID) == target.profileID,
      engine.webKitTabs.page(target.tabID) == nil,
      engine.nativeFileTabs.page(target.tabID) == nil
    else { return nil }
    return TabPanelLeaseCenter.Target(
      tabID: target.tabID.uuidString, profileID: target.profileID.uuidString,
      windowID: engine.windowID)
  }
}

extension DeveloperViewportModel: Identifiable {}

struct InspectorViewportSheet: ViewModifier {
  @Binding var workbench: DeveloperViewportModel?
  let target: TabPanelLeaseCenter.Target?

  func body(content: Content) -> some View {
    let title = InspectorToolsL10n.string("Multi-viewport workbench")
    content
      .onChange(of: target) { _, _ in workbench = nil }
      .sheet(item: $workbench) { model in
        VStack(spacing: 0) {
          HStack {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Button(ShellL10n.string("Close")) { workbench = nil }
          }.padding(12)
          Divider()
          MultiViewportStageView(model: model)
        }
        .frame(minWidth: 460, idealWidth: 980, minHeight: 320, idealHeight: 640)
        .onExitCommand { workbench = nil }
        .inspectorLocalization()
        .id(target)
      }
  }
}

extension View {
  func inspectorViewportSheet(
    workbench: Binding<DeveloperViewportModel?>,
    target: TabPanelLeaseCenter.Target?
  ) -> some View {
    modifier(InspectorViewportSheet(workbench: workbench, target: target))
  }
}

struct PrivateInspectorPage: View {
  let session: PrivatePageSession
  let tabID: UUID
  var inSplit = false
  var body: some View {
    let isLive = session.liveTabs.contains(tabID)
    InspectorPageLayout(
      model: session.store?.htmlFullscreenFillsWindow == true ? nil : session.inspectors[tabID],
      page: {
        PrivateBrowserPage(session: session, tabID: tabID, isLive: isLive, inSplit: inSplit)
          .overlay {
            if let store = session.store, store.pageWindowTabID == tabID {
              PageInFullscreenPlaceholder(exit: store.exitHTMLFullscreen)
            }
          }
      }
    )
  }
}

struct InspectorPageLayout<Page: View>: View {
  let model: InspectorModel?
  @ViewBuilder let page: () -> Page

  var body: some View {
    GeometryReader { geometry in
      inspectorLayout(in: geometry.size)
    }
  }

  private func inspectorLayout(in size: CGSize) -> some View {
    let vertical = size.width < 560
    let layout =
      vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
    return layout {
      page().frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
      if let model, model.isOpen {
        Divider()
        InspectorPanel(model: model)
          .frame(
            width: vertical ? size.width : 320,
            height: vertical ? min(420, size.height * 0.62) : nil
          )
          .clipped()
      }
    }
    .frame(width: size.width, height: size.height)
    .clipped()
  }

}
