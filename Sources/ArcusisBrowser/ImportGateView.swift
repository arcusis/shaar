// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI
import UniformTypeIdentifiers

extension BrowserStore {
  /// Reading the other browser again needs an explicit choice, including after a restart.
  func offerHistoryImportRecovery(in window: NSWindow) {
    guard let importGateActions else { return }
    let text = ImportGateText()
    let alert = NSAlert()
    alert.messageText = text.string("History import was interrupted.")
    alert.informativeText = text.string(
      "Choose the same browser and profile, then select history in Choose Items. Shaar skips visits you already have."
    )
    alert.addButton(withTitle: text.string("Import from Another Browser…"))
    alert.addButton(withTitle: text.string("Cancel")).keyEquivalent = "\u{1b}"
    alert.beginSheetModal(for: window) { [weak self] response in
      importGateActions.workspace.acknowledgeInterruptedImport()
      if response == .alertFirstButtonReturn { self?.openImportGate() }
    }
  }
}

/// The window of the import: the gate with the Spaces in it, and the words beside it. At the end it
/// only covers the page, so that the person already sees their own sidebar.
struct ImportGateView: View {
  @Bindable var model: ImportGateModel
  /// Where the page is in the window. The welcome lies on it.
  let pageFrame: CGRect
  let onClose: () -> Void
  @State private var pictures = GatePictures()
  @State private var frames = ImportGateFrames()
  @FocusState private var hasKeyboard: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.gateText) private var text

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .topLeading) {
        if case .arrived(let receipt) = model.step {
          ImportGateArrival(
            model: model, receipt: receipt, pictures: pictures, window: geometry.size,
            page: pageFrame, onClose: onClose
          )
          .transition(.opacity)
        } else {
          gate(in: geometry.size).transition(.opacity)
        }
      }
      .animation(animation, value: model.step.number)
    }
    .ignoresSafeArea()
    .task { await model.begin() }
    .fileImporter(
      isPresented: $model.isChoosingFile,
      allowedContentTypes: [.folder, .json, .text, .html, .propertyList]
    ) { result in
      guard case .success(let url) = result else { return }
      Task { await model.readChosen(url) }
    }
    .fileDialogDefaultDirectory(
      model.source == .arc
        ? ArcSidebar.usualFolder : BrowserProfileList.usualFolder(of: model.source)
    )
    .confirmationDialog(
      text.string("Undo the import?"), isPresented: $model.asksBeforeUndo
    ) {
      Button(text.string("Undo Import"), role: .destructive) {
        Task { await model.undoWithoutAsking() }
      }
      Button(text.string("Keep"), role: .cancel) {}
        .keyboardShortcut(.cancelAction)
    } message: {
      if case .arrived(let receipt) = model.step {
        Text(
          text.undoQuestion(
            kept: model.keptHistory, wasUsed: model.wasUsed, libraryOnly: receipt.isEmpty))
      }
    }
  }

  private func gate(in size: CGSize) -> some View {
    let layout = GateLayout(
      size: size, titleBarHeight: pageFrame.minY, sidebarWidth: pageFrame.minX)
    let column = ImportGateColumn.Measures(layout)
    return ZStack(alignment: .topLeading) {
      ImportGateStage(
        model: model, pictures: pictures, layout: layout, page: pageFrame, frames: frames,
        motion: motion)
      if case .walking(let receipt) = model.step {
        ImportGateSkip(action: model.arrive).task { await walk(receipt) }
      } else {
        ImportGateColumn(model: model, measures: column, onClose: onClose)
          .frame(width: column.width, alignment: .leading)
          .padding(.leading, column.leading).padding(.top, column.top)
          .id(model.step.number)
          .transition(.opacity.animation(.smooth(duration: 0.3)))
      }
    }
    .focusable().focusEffectDisabled().focused($hasKeyboard)
    .onAppear { hasKeyboard = true }
    .onMoveCommand(perform: turn)
    // The gate itself has the keyboard for the arrow keys, so these two would not reach a button.
    .onKeyPress(.escape) { press(back) }
    .onKeyPress(.return) { press(goOn) }
  }

  private func press(_ action: () -> Void) -> KeyPress.Result {
    action()
    return .handled
  }

  private func back() {
    switch model.step {
    case .walking: model.arrive()
    case .start: onClose()
    default: model.goBack()
    }
  }

  /// What the main button of the step does.
  private func goOn() {
    switch model.step {
    case .found: model.bringOver(withWalk: !reduceMotion)
    case .choosing: model.endChoosing()
    case .walking: model.arrive()
    case .missing: model.isChoosingFile = true
    case .refused: model.openSystemSettings()
    case .start, .reading, .arrived: break
    }
  }

  private var motion: GateMotion {
    switch model.step {
    case .choosing: GateMotion(nearness: 1)
    case .start, .reading, .missing, .refused: GateMotion(light: 0.55)
    case .found: GateMotion()
    case .walking, .arrived: GateMotion(walk: 1)
    }
  }

  private var animation: Animation? {
    guard !reduceMotion else { return .smooth(duration: 0.25) }
    if case .walking = model.step { return .linear(duration: ImportGateWalk.duration) }
    return .smooth(duration: 0.62)
  }

  /// The end comes by the clock, not by the last frame, so a slow Mac never holds anybody up.
  private func walk(_ receipt: SidebarImportReceipt) async {
    AccessibilityNotification.Announcement(text.imported(receipt)).post()
    do { try await Task.sleep(for: .seconds(ImportGateWalk.duration)) } catch { return }
    frames.report()
    model.arrive()
  }

  /// The stones lie in a row for the arrow keys, in the direction of the language.
  private func turn(_ direction: MoveCommandDirection) {
    let isRightToLeft = text.language.isRightToLeft
    switch direction {
    case .left: model.turn(by: isRightToLeft ? 1 : -1)
    case .right: model.turn(by: isRightToLeft ? -1 : 1)
    default: break
    }
  }
}

/// A glazed stone in the color of its Space, set into the arch.
struct ImportGateStone: View {
  let place: ImportGateModel.Place
  let isFront: Bool
  let action: () -> Void
  @FocusState private var hasFocus: Bool
  @Environment(\.gateText) private var text

  var body: some View {
    let space = place.preview
    Button(action: action) {
      SymbolImage(symbol: space.symbol).font(.system(size: 17)).foregroundStyle(Self.glaze)
        .saturation(place.includesItems ? 1 : 0.2).opacity(place.includesItems ? 1 : 0.6)
        .frame(width: 38, height: 38)
        .background(fill, in: Circle())
        .overlay(Circle().strokeBorder(Self.glaze.opacity(place.includesItems ? 0.34 : 0.22)))
        .overlay {
          Circle().inset(by: -1.5).stroke(Self.ring, lineWidth: isFront || hasFocus ? 2.5 : 0)
        }
        .contentShape(Circle())
    }
    .buttonStyle(.plain).focused($hasFocus).focusEffectDisabled()
    .scaleEffect(isFront && place.includesItems ? 1.17 : 1)
    .animation(.smooth(duration: 0.3), value: isFront)
    .help(space.name)
    .accessibilityLabel(space.name)
    .accessibilityValue(text.status(place) ?? "")
    .accessibilityAddTraits(isFront ? .isSelected : [])
  }

  private static let glaze = GateColor(0xFFFAE2).color
  private static let ring = GateColor(0xF2F1E3).color

  private var fill: AnyShapeStyle {
    guard place.includesItems else { return AnyShapeStyle(GateColor(0xD6DCBE).opacity(0.16)) }
    let color = place.stoneColor
    return AnyShapeStyle(
      LinearGradient(
        colors: [
          color.mixed(with: GateColor(0xFFFFFF), 0.12).color, color.mixed(with: .shade, 0.16).color,
        ], startPoint: .topTrailing, endPoint: .bottomLeading))
  }
}

extension ImportGateModel.Place {
  /// The color of the Space, brought into the light of the picture but still its own.
  var stoneColor: GateColor {
    let rgb = SpaceChromeTint(space: preview).rgb
    let color = GateColor(
      channels: SIMD3(Double(rgb.red), Double(rgb.green), Double(rgb.blue)) / 255)
    let light = (color.channels * SIMD3(0.2126, 0.7152, 0.0722)).sum()
    let calm = color.mixed(with: GateColor(channels: SIMD3(repeating: light)), 0.16)
    return calm.mixed(with: light > 0.59 ? GateColor(0x556B2F) : GateColor(0xD6DCBE), 0.12)
  }
}

/// Where a file can be dropped when there is nothing in the gate.
struct ImportGateDropPlace: View {
  let onDrop: (URL) -> Void
  @State private var isTargeted = false
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.gateText) private var text

  var body: some View {
    let palette = GatePalette(isNight: colorScheme == .dark)
    let shape = UnevenRoundedRectangle(
      topLeadingRadius: 92, bottomLeadingRadius: 10, bottomTrailingRadius: 10,
      topTrailingRadius: 92)
    VStack(spacing: 8) {
      Image(systemName: "plus").font(.system(size: 18))
      Text(text.string("Drop the file here")).font(BrandFont.font(size: 13, weight: 500))
        .multilineTextAlignment(.center)
    }
    .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
    .foregroundStyle(palette.pick(0x184742, 0xF2F1E3).color)
    .background(palette.pick(0xFBFAF6, 0x123630).opacity(isTargeted ? 0.92 : 0.66), in: shape)
    .overlay {
      shape.stroke(
        palette.pick(0x184742, 0xF2F1E3).opacity(0.45),
        style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
    }
    .contentShape(shape)
    .dropDestination(for: URL.self) { urls, _ in
      guard let url = urls.first else { return false }
      onDrop(url)
      return true
    } isTargeted: {
      isTargeted = $0
    }
  }
}

/// Puts the import over the window of its store, and takes it away when the person goes on.
struct ImportGateLayer: View {
  let store: BrowserStore
  let placement: BrowserChromePlacement
  let titlebarRowOverflow: CGFloat

  var body: some View {
    if let model = store.importGate {
      GeometryReader { geometry in
        // From the leading edge, because the view is mirrored as a whole in Hebrew.
        let page = BrowserChromeLayout.initialWebContentFrame(
          size: geometry.size, sidebarVisible: store.sidebarIsVisible, isRightToLeft: false,
          findBarVisible: false, placement: placement, titlebarRowOverflow: titlebarRowOverflow)
        ImportGateView(
          model: model, pageFrame: page.offsetBy(dx: 0, dy: geometry.safeAreaInsets.top),
          onClose: store.closeImportGate)
      }
      .transition(.opacity)
      .onChange(of: store.session.selectedPage?.tab.id) { _, page in
        if model.isOver(whenShowing: page) { store.closeImportGate() }
      }
      .onChange(of: store.commandIsOpen) { _, isOpen in
        if isOpen { store.closeImportGate() }
      }
    }
  }
}
