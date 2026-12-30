// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct InspectorPanel: View {
  enum HeaderPopover: String, Identifiable {
    case visualOverlays
    #if !SHAAR_APPSTORE
      case agentBridge
    #endif
    var id: String { rawValue }
  }

  enum EscapeOutcome: Equatable {
    case closedCopyMenu
    case clearedSearch
    case closedInspector
  }

  enum AgentIndicatorState: Equatable {
    case hidden
    case connected
    case warning
  }

  @Bindable var model: InspectorModel
  var layout: InspectorLayoutSnapshot? = nil
  @State private var copyButtonFrame = CGRect.zero
  @State private var breadcrumbPosition: Int?
  @State private var breadcrumbContentWidth: CGFloat = 0
  @State private var activePopover: HeaderPopover?
  @State private var viewportWorkbench: DeveloperViewportModel?
  static var titleAccessibilityTraits: AccessibilityTraits { .isHeader }

  static func agentIndicatorState(connected: Bool, revocationUnconfirmed: Bool)
    -> AgentIndicatorState
  {
    if revocationUnconfirmed { return .warning }
    if connected { return .connected }
    return .hidden
  }

  static func allowsDOMNavigation(
    panelMode: InspectorModel.PanelMode,
    tab: InspectorModel.Tab,
    copyMenuOpen: Bool,
    searchFocused: Bool
  ) -> Bool {
    panelMode == .element && tab != .notes && !copyMenuOpen && !searchFocused
  }

  @discardableResult
  static func handleEscape(for model: InspectorModel) -> EscapeOutcome {
    if model.presentation.copyMenuOpen {
      model.presentation.copyMenuOpen = false
      return .closedCopyMenu
    }
    if !model.presentation.searchQuery.isEmpty {
      model.presentation.searchQuery = ""
      return .clearedSearch
    }
    model.close()
    return .closedInspector
  }
  static func searchResultsMaxHeight(matchCount: Int) -> CGFloat {
    guard matchCount > 0 else { return 0 }
    return min(CGFloat(matchCount) * 26, 132)
  }

  private var searchPreloadTaskID: String {
    guard model.presentation.isSearching, let selection = model.selection, selection.locked else {
      return ""
    }
    return "\(selection.id):\(model.documentGeneration)"
  }

  var body: some View {
    GeometryReader { geometry in
      VStack(spacing: 0) {
        header
        Divider()
        modeSwitch.padding(.vertical, 6)
        if model.panelMode == .element {
          VStack(alignment: .leading, spacing: 6) {
            if let selection = model.selection { elementHeader(selection) }
            InspectorActionsView(model: model, copyButtonFrame: $copyButtonFrame)
            if model.presentation.isSearching {
              searchResultsStrip
            } else if let selection = model.selection {
              breadcrumb(selection, width: max(0, geometry.size.width - 24))
            }
          }.frame(width: max(0, geometry.size.width - 24), alignment: .leading)
            .padding(.horizontal, 12).padding(.top, 5).padding(.bottom, 8)
          tabs(width: geometry.size.width)
          Divider()
        }
        content.frame(width: geometry.size.width).frame(maxHeight: .infinity).clipped()
          .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named("InspectorPanel"))
          } action: {
            layout?.contentFrame = $0
          }
        if let failure = model.failure ?? model.aiCopy.failure ?? model.sourceActions.failure
          ?? model.sourceActions.location
        {
          Divider()
          Text(failure).font(.system(size: 11)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
        if model.panelMode == .element, model.tab != .notes {
          Divider()
          footer
        }
      }.frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        .clipped()
        .background(Color(nsColor: .windowBackgroundColor))
        .onGeometryChange(for: CGSize.self) {
          $0.size
        } action: {
          layout?.panelSize = $0
        }
    }
    .coordinateSpace(name: "InspectorPanel")
    .background {
      ShaarCSSLengthNudgeHost()
      InspectorFocusHost(presentation: model.presentation)
    }
    .environment(\.inspectorPresentation, model.presentation)
    .environment(\.inspectorSectionScope, model.tab.rawValue)
    .overlay {
      if model.presentation.copyMenuOpen, model.panelMode == .element {
        GeometryReader { geometry in
          let width = min(230, max(180, geometry.size.width - 24))
          ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle()).onTapGesture {
              model.presentation.copyMenuOpen = false
            }
            InspectorCopyMenu(model: model).inspectorLocalization().frame(width: width)
              .offset(
                x: max(
                  12, min(copyButtonFrame.minX, geometry.size.width - width - 12)
                ),
                y: min(
                  copyButtonFrame.maxY + 6, max(6, geometry.size.height - 264))
              )
              .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named("InspectorPanel"))
              } action: {
                layout?.copyMenuFrame = $0
              }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.environment(\.layoutDirection, .leftToRight)
      }
    }
    .overlay(alignment: .bottom) {
      if let message = model.presentation.toast {
        InspectorToast(message: message).padding(.horizontal, 12)
          .padding(.bottom, model.panelMode == .element && model.tab != .notes ? 39 : 12)
      }
    }
    .onChange(of: model.selection?.id) { model.presentation.copyMenuOpen = false }
    .task(id: searchPreloadTaskID) {
      guard !searchPreloadTaskID.isEmpty else { return }
      await model.prepareSearchIfNeeded()
    }
    .onExitCommand { _ = Self.handleEscape(for: model) }
    .onMoveCommand(perform: moveAction)
    .inspectorViewportSheet(workbench: $viewportWorkbench, target: model.viewportTarget)
    .inspectorLocalization()
  }

  private var header: some View {
    HStack(spacing: 6) {
      Image(systemName: "viewfinder").font(.system(size: 12)).foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(InspectorL10n.string("Inspector")).font(.system(size: 12, weight: .semibold))
        .accessibilityAddTraits(Self.titleAccessibilityTraits)
      Spacer()
      InspectorIconButton(
        InspectorL10n.string("Pick an element"), symbol: "cursorarrow.rays"
      ) { model.pick() }
      headerOverflowMenu
      InspectorIconButton(
        InspectorL10n.string("Close Inspector"), symbol: "xmark", action: model.close)
    }.padding(.horizontal, 12).frame(height: 34)
  }

  private var headerOverflowHelp: String {
    #if !SHAAR_APPSTORE
      if let bridge = model.engine?.developerModels[model.target.tabID]?.agentBridge,
        bridge.isConnected || bridge.revocationUnconfirmed
      {
        return InspectorL10n.string("More options") + " · "
          + AgentBridgePresentation(model: bridge).title
      }
    #endif
    return InspectorL10n.string("More options")
  }

  private var agentIndicatorColor: Color? {
    #if !SHAAR_APPSTORE
      guard let bridge = model.engine?.developerModels[model.target.tabID]?.agentBridge else {
        return nil
      }
      switch Self.agentIndicatorState(
        connected: bridge.isConnected,
        revocationUnconfirmed: bridge.revocationUnconfirmed)
      {
      case .warning: return .orange
      case .connected: return .green
      case .hidden: return nil
      }
    #else
      return nil
    #endif
  }

  private var headerOverflowMenu: some View {
    Menu {
      Button {
        model.presentation.showCodeView.toggle()
      } label: {
        if model.presentation.showCodeView {
          Label(InspectorL10n.string("Show CSS code"), systemImage: "checkmark")
        } else {
          Text(InspectorL10n.string("Show CSS code"))
        }
      }
      Button {
        activePopover = .visualOverlays
      } label: {
        Label(InspectorDetailsL10n.string("Visual overlays"), systemImage: "square.2.layers.3d")
      }
      if let engine = model.engine, let target = model.viewportTarget {
        Divider()
        Button {
          viewportWorkbench = DeveloperViewportModel(runtime: engine.runtime, target: target)
        } label: {
          Label(
            InspectorToolsL10n.string("Multi-viewport workbench"),
            systemImage: "rectangle.split.3x1")
        }
      }
      #if !SHAAR_APPSTORE
        if let bridge = model.engine?.developerModels[model.target.tabID]?.agentBridge {
          let presentation = AgentBridgePresentation(model: bridge)
          Button {
            activePopover = .agentBridge
          } label: {
            Label(presentation.title, systemImage: presentation.symbol)
          }
        }
      #endif
    } label: {
      Image(systemName: "ellipsis.circle").font(.system(size: 11)).foregroundStyle(.secondary)
        .frame(width: 22, height: 24).contentShape(Rectangle())
        .overlay(alignment: .topTrailing) {
          if let color = agentIndicatorColor {
            Circle()
              .fill(color)
              .frame(width: 6, height: 6)
              .overlay(
                Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1)
              )
              .offset(x: -2, y: 3)
              .accessibilityHidden(true)
          }
        }
    }
    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    .help(headerOverflowHelp)
    .accessibilityLabel(headerOverflowHelp)
    .popover(item: $activePopover) { popover in
      switch popover {
      case .visualOverlays:
        InspectorOverlaysPopover(inspector: model, model: model.details.overlays) {
          activePopover = nil
        }
        .inspectorLocalization()
      #if !SHAAR_APPSTORE
        case .agentBridge:
          if let bridge = model.engine?.developerModels[model.target.tabID]?.agentBridge {
            AgentBridgeControls(model: bridge).inspectorLocalization()
          }
      #endif
      }
    }
  }

  private var searchResultsStrip: some View {
    let matches = InspectorSearch.search(query: model.presentation.trimmedSearchQuery, in: model)
    return VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(
          matches.isEmpty
            ? InspectorL10n.string("No matches")
            : InspectorL10n.format("%@ matches", arguments: [.string(String(matches.count))])
        )
        .font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
        Spacer()
      }
      if !matches.isEmpty {
        ScrollView {
          VStack(alignment: .leading, spacing: 4) {
            ForEach(matches) { match in
              Button {
                model.presentation.collapsedSections.remove(match.id)
                model.presentation.searchExpandedOverrides[match.id] = true
                model.tab = match.tab
                model.presentation.scrollToSection(match.id)
              } label: {
                HStack(spacing: 6) {
                  Text(match.sectionTitle).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                  Spacer(minLength: 4)
                  Text(match.detail).font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .environment(\.layoutDirection, .leftToRight)
                }
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
              }.buttonStyle(.plain)
            }
          }
        }
        .scrollIndicators(.automatic)
        .frame(maxHeight: Self.searchResultsMaxHeight(matchCount: matches.count))
      }
    }
  }

  private var modeSwitch: some View {
    HStack(spacing: 2) {
      ForEach(
        InspectorModel.PanelMode.allCases.filter { $0 != .page || model.supportsPageTools },
        id: \.self
      ) { value in
        Button {
          model.setPanelMode(value)
        } label: {
          Text(modeTitle(value)).font(
            .system(size: 11, weight: model.panelMode == value ? .medium : .regular)
          )
          .foregroundStyle(model.panelMode == value ? .primary : .secondary)
          .frame(maxWidth: .infinity, minHeight: 24)
          .background(
            model.panelMode == value ? Color(nsColor: .controlBackgroundColor) : .clear,
            in: RoundedRectangle(cornerRadius: 4))
        }.buttonStyle(.plain).accessibilityAddTraits(model.panelMode == value ? .isSelected : [])
      }
    }
    .padding(2)
    .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
    .padding(.horizontal, 12)
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(InspectorL10n.string("Inspector mode"))
  }

  private func modeTitle(_ mode: InspectorModel.PanelMode) -> String {
    switch mode {
    case .element: InspectorL10n.string("Element")
    case .page: InspectorL10n.string("Page")
    case .api: InspectorL10n.string("API")
    }
  }

  private func elementHeader(_ selection: InspectorSelection) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Button(action: model.toggleLock) {
          HStack(spacing: 5) {
            Image(systemName: model.mode == .locked ? "lock.fill" : "lock.open")
              .font(.system(size: 9))
              .foregroundStyle(model.mode == .locked ? Color.accentColor : .secondary)
            Text(elementChip(selection)).font(
              .system(size: 11, weight: .medium, design: .monospaced)
            )
            .lineLimit(1).truncationMode(.middle)
          }
          .padding(.horizontal, 6).padding(.vertical, 3)
          .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 4))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(
          InspectorL10n.string(model.mode == .locked ? "Unlock element" : "Lock element")
            + " · " + String(elementChip(selection).characters)
        )
        .accessibilityLabel(
          InspectorL10n.string(model.mode == .locked ? "Unlock element" : "Lock element")
        )
        .environment(\.layoutDirection, .leftToRight)
        Spacer(minLength: 0)
        Text(selection.dimensions).font(.system(size: 10, design: .monospaced)).foregroundStyle(
          .secondary
        ).fixedSize().environment(\.layoutDirection, .leftToRight)
      }
      if let component = selection.component, InspectorAIFormatter.readableComponent(component) {
        Label(component, systemImage: "cube").font(.system(size: 11)).foregroundStyle(.secondary)
          .lineLimit(1).truncationMode(.middle)
      }
    }
  }

  private func elementChip(_ selection: InspectorSelection) -> AttributedString {
    var tag = AttributedString("<" + selection.tag + ">")
    tag.foregroundColor = .purple
    if selection.identifier != nil || selection.classNames != nil {
      if let id = selection.identifier, !id.isEmpty {
        var text = AttributedString(" #" + id)
        text.foregroundColor = .orange
        tag.append(text)
      }
      for name in (selection.classNames ?? []).prefix(2) {
        var text = AttributedString(" ." + name)
        text.foregroundColor = .blue
        tag.append(text)
      }
      return tag
    }
    let suffix =
      selection.label.hasPrefix(selection.tag)
      ? String(selection.label.dropFirst(selection.tag.count)) : ""
    var identifier = AttributedString(suffix.isEmpty ? "" : " " + suffix)
    identifier.foregroundColor = suffix.hasPrefix("#") ? .orange : .blue
    tag.append(identifier)
    return tag
  }

  private func tabs(width: CGFloat) -> some View {
    HStack(spacing: 2) {
      ForEach(InspectorModel.Tab.allCases, id: \.self) { value in
        Button {
          model.presentation.copyMenuOpen = false
          model.tab = value
        } label: {
          Text(tabTitle(value))
            .font(.system(size: 11, weight: model.tab == value ? .semibold : .regular))
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            .foregroundStyle(model.tab == value ? .primary : .secondary)
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, minHeight: 32)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
              if model.tab == value {
                Rectangle().fill(Color.accentColor).frame(height: 2).padding(.horizontal, 4)
              }
            }
        }
        .buttonStyle(.plain)
        .help(tabAccessibilityTitle(value))
        .accessibilityLabel(tabAccessibilityTitle(value))
        .accessibilityAddTraits(model.tab == value ? .isSelected : [])
        .onGeometryChange(for: CGRect.self) {
          $0.frame(in: .named("InspectorPanel"))
        } action: {
          layout?.tabFrames[value.rawValue] = $0
        }
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, 8)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(InspectorL10n.string("Inspector section"))
  }

  private func tabTitle(_ tab: InspectorModel.Tab) -> String {
    switch tab {
    case .design: InspectorL10n.string("Design")
    case .styles: InspectorL10n.string("Styles")
    case .component: InspectorL10n.string("Comp.")
    case .accessibility: InspectorL10n.string("A11y")
    case .assets: InspectorL10n.string("Assets")
    case .notes: InspectorL10n.string("Notes")
    }
  }

  private func tabAccessibilityTitle(_ tab: InspectorModel.Tab) -> String {
    switch tab {
    case .design: InspectorL10n.string("Design")
    case .styles: InspectorL10n.string("Styles")
    case .component: InspectorL10n.string("Component")
    case .accessibility: InspectorL10n.string("Accessibility")
    case .assets: InspectorL10n.string("Assets")
    case .notes: InspectorL10n.string("Notes")
    }
  }

  private func breadcrumb(_ selection: InspectorSelection, width: CGFloat) -> some View {
    ScrollView(.horizontal) {
      HStack(spacing: 4) {
        ForEach(selection.ancestors) { ancestor in
          HStack(spacing: 4) {
            if ancestor.id != selection.ancestors.first?.id {
              Image(systemName: InspectorL10n.forwardChevron())
                .font(.system(size: 6)).foregroundStyle(.tertiary)
            }
            Button {
              model.selectAncestor(ancestor.id)
            } label: {
              Text(ancestor.displayLabel).font(
                .system(
                  size: 10, weight: ancestor.id == selection.id ? .medium : .regular,
                  design: .monospaced)
              )
              .fixedSize(horizontal: true, vertical: false)
              .foregroundStyle(ancestor.id == selection.id ? .primary : .secondary)
              .padding(.horizontal, 3).frame(height: 20)
              .contentShape(Rectangle())
            }.buttonStyle(.plain).help(
              InspectorL10n.format("Inspect %@", arguments: [.string(ancestor.label)])
            )
            .onGeometryChange(for: CGRect.self) {
              $0.frame(in: .named("InspectorPanel"))
            } action: {
              layout?.breadcrumbFrames[ancestor.id] = $0
            }
          }.id(ancestor.id)
        }
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: { contentWidth in
        breadcrumbContentWidth = contentWidth
        if contentWidth > width {
          breadcrumbPosition = selection.id
        } else {
          breadcrumbPosition = nil
        }
      }
      .frame(minWidth: width, alignment: .leading)
      .scrollTargetLayout()
    }.scrollIndicators(.never)
      .scrollPosition(id: $breadcrumbPosition, anchor: .trailing)
      .defaultScrollAnchor(.leading)
      .frame(width: width, height: 20).environment(\.layoutDirection, .leftToRight)
      .onChange(of: selection.id, initial: true) {
        breadcrumbPosition = breadcrumbContentWidth > width ? selection.id : nil
      }
  }

  @ViewBuilder private var content: some View {
    if model.panelMode == .api, let tools = model.apiTools {
      InspectorAPIView(model: tools)
    } else if model.panelMode == .page, let tools = model.pageTools {
      InspectorPageToolsView(inspector: model, model: tools)
    } else if model.tab == .notes {
      InspectorNotesView(model: model.aiCopy)
    } else if [.component, .accessibility, .assets].contains(model.tab) {
      // Page-wide overlays and coverage work even before an element is locked.
      InspectorDetailsView(inspector: model, model: model.details)
    } else if let selection = model.selection {
      if model.tab == .styles {
        InspectorStylesView(inspector: model, model: model.styles)
      } else {
        InspectorDesignView(model: model, selection: selection)
      }
    } else {
      VStack(spacing: 10) {
        Image(systemName: "cursorarrow.rays").font(.system(size: 24, weight: .light))
          .foregroundStyle(.tertiary)
        Text(InspectorL10n.string("Inspect any element")).font(.system(size: 13, weight: .medium))
        Text(
          InspectorL10n.string(
            "Hover to preview. Click to lock.\nUse arrow keys to explore the DOM.")
        )
        .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
      }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(24)
    }
  }

  private var footer: some View {
    HStack(spacing: 4) {
      InspectorKeycap(key: "↑")
      InspectorKeycap(key: "↓")
      Text(InspectorL10n.string("Parent / child")).font(.system(size: 10))
      Spacer(minLength: 2)
      InspectorKeycap(key: "←")
      InspectorKeycap(key: "→")
      Text(InspectorL10n.string("Siblings")).font(.system(size: 10))
      Spacer(minLength: 2)
      InspectorKeycap(key: "esc")
      Text(InspectorL10n.string("Exit")).font(.system(size: 10))
    }.foregroundStyle(.secondary).padding(.horizontal, 10).frame(height: 29)
      .environment(\.layoutDirection, .leftToRight)
  }

  private var moveAction: ((MoveCommandDirection) -> Void)? {
    guard
      Self.allowsDOMNavigation(
        panelMode: model.panelMode,
        tab: model.tab,
        copyMenuOpen: model.presentation.copyMenuOpen,
        searchFocused: model.presentation.isSearchFocused)
    else {
      return nil
    }
    return { direction in
      switch direction {
      case .up: model.navigate("up")
      case .down: model.navigate("down")
      case .left: model.navigate("left")
      case .right: model.navigate("right")
      @unknown default: break
      }
    }
  }
}
