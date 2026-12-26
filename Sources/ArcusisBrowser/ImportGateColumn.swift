// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The words beside the gate. Every step has the same places for title, sentence and buttons, so
/// nothing jumps.
struct ImportGateColumn: View {
  /// Two sizes: one for a window with room beside the gate, one for a small window.
  struct Measures: Equatable {
    let isCompact: Bool
    let leading: CGFloat
    let top: CGFloat
    let width: CGFloat

    init(_ layout: GateLayout) {
      let gate = layout.axis - (GateShape.rimRadius + 30) * layout.unit
      isCompact = gate < 456 || layout.size.height < 700
      width = isCompact ? 270 : 384
      leading = isCompact ? 32 : max(72, (gate - width) / 2)
      top =
        isCompact
        ? 92 + max(0, layout.size.height - 520) * 0.3 : 216 + (layout.size.height - 760) * 0.4
    }

    var titleSize: CGFloat { isCompact ? 30 : 44 }
    var titleHeight: CGFloat { isCompact ? 72 : 96 }
    var textSize: CGFloat { isCompact ? 15 : 17 }
    var textHeight: CGFloat { isCompact ? 96 : 72 }
    var gap: CGFloat { isCompact ? 12 : 24 }
    var buttonHeight: CGFloat { isCompact ? 40 : 48 }
    var rowHeight: CGFloat { isCompact ? 36 : 48 }
  }

  let model: ImportGateModel
  let measures: Measures
  let onClose: () -> Void
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.gateText) private var text

  private var ink: GateInk { GateInk(isNight: colorScheme == .dark) }
  private var newSpaces: [ImportGateModel.Place] { model.places.filter { !$0.isKnown } }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      title
      Text(sentence).font(BrandFont.font(size: measures.textSize, weight: 400)).lineSpacing(4)
        .foregroundStyle(ink.soft)
        .frame(maxWidth: .infinity, minHeight: measures.textHeight, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true).padding(.top, measures.gap)
      actions
      below.padding(.top, measures.isCompact ? 14 : 24)
    }
    .overlay(alignment: .topLeading) { back.offset(y: -36) }
  }

  // MARK: - Words

  private var title: some View {
    GateTitle(
      words: text.title(
        model.step, source: model.source, newSpaces: model.isSecondImport ? newSpaces.count : nil,
        front: model.front?.preview.name ?? "", failure: model.failure,
        areProfiles: model.source != .arc),
      measures: measures, ink: ink)
  }

  private var sentence: String {
    switch model.step {
    case .start:
      text.string(
        "Choose one, and Shaar shows you what it can copy. Nothing changes in your old browser.")
    case .reading, .walking, .arrived: ""
    case .found where model.failure == .importing:
      text.string("Nothing was changed in Shaar. Try again, or go back and choose once more.")
    case .found where model.failure == .undoing:
      text.string("Some of the import is still in your sidebar. You can delete it there.")
    case .found where model.places.contains(where: \.libraryOnly):
      text.found(model.counts, from: model.source)
    case .found where model.isSecondImport:
      text.added(newSpaces.map(\.preview.name), in: model.source)
    case .found: text.found(model.counts, from: model.source)
    case .choosing where model.front?.libraryOnly == true:
      text.string(
        "Choose bookmarks or history to add to this profile. Its Space and tabs stay as they are.")
    case .choosing where model.front?.hasEntries == false:
      text.string("Switch off what you do not want in Shaar.")
    case .choosing:
      text.string(
        "Click a tab or folder in the sidebar to leave it out. Click it again to put it back.")
    case .missing: text.missing(model.source)
    case .refused: text.refused(model.source)
    }
  }

  private var back: some View {
    Button {
      model.step == .start ? onClose() : model.goBack()
    } label: {
      Label(text.string("Back"), systemImage: "chevron.backward").labelStyle(.titleAndIcon)
        .font(BrandFont.font(size: 13, weight: 400)).padding(.vertical, 4)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).foregroundStyle(ink.soft).keyboardShortcut(.cancelAction)
  }

  // MARK: - Buttons

  @ViewBuilder private var actions: some View {
    HStack(spacing: measures.isCompact ? 4 : 8) {
      switch model.step {
      case .found:
        main(
          model.failure == .importing ? text.string("Try Again") : text.importButton(model.counts)
        ) { model.bringOver(withWalk: !reduceMotion) }
        .disabled(model.counts.isEmpty)
        quiet("Choose Items", action: model.startChoosing)
      case .choosing: main(text.string("Done"), action: model.endChoosing)
      case .missing: main(text.string("Choose a File…")) { model.isChoosingFile = true }
      case .refused:
        main(text.string("Open Settings")) { model.openSystemSettings() }
        quiet("Try Again") { Task { await model.tryAgain() } }
      case .start, .reading, .walking, .arrived: EmptyView()
      }
    }
    .padding(.top, model.step == .start || model.step == .reading ? 0 : measures.gap)
  }

  private func main(_ title: String, action: @escaping () -> Void) -> some View {
    Button(title, action: action).keyboardShortcut(.defaultAction)
      .buttonStyle(GateButtonStyle(kind: .main, ink: ink, measures: measures))
  }

  private func quiet(_ key: String, action: @escaping () -> Void) -> some View {
    Button(text.string(key), action: action)
      .buttonStyle(GateButtonStyle(kind: .quiet, ink: ink, measures: measures))
  }

  // MARK: - Below the buttons

  @ViewBuilder private var below: some View {
    switch model.step {
    case .start: GateList(ink: ink) { ForEach(model.sources) { browser($0) } }
    case .reading: ProgressView().controlSize(.small)
    case .found where model.places.contains(where: \.libraryOnly):
      note(
        text.string(
          "Use Choose Items to add bookmarks or history to an existing profile without copying its Space."
        ))
    case .found where model.isSecondImport:
      note(
        text.string(
          model.source == .arc
            ? "To import another Space once more, click its round sign on the gate."
            : "To import another profile once more, click its round sign on the gate."))
    case .found:
      VStack(alignment: .leading, spacing: measures.isCompact ? 6 : 12) {
        note(
          model.front?.isWithoutTabs == true
            ? text.locksTabs(model.source) : text.nothingChanges(in: model.source))
        note(
          text.string("Passwords are not copied. You will sign in to your websites again."))
      }
    case .choosing: choices
    case .missing:
      VStack(alignment: .leading, spacing: measures.isCompact ? 6 : 12) {
        note(text.string("You can also drop the file into the gate."))
        if model.source != .arc { note(text.profileFolderWorks(model.source)) }
      }
    case .refused(let isLastWay): if !isLastWay { otherWays }
    case .walking, .arrived: EmptyView()
    }
  }

  private func note(_ words: String) -> some View {
    Text(words).font(BrandFont.font(size: 13, weight: 400)).lineSpacing(3)
      .foregroundStyle(ink.soft).fixedSize(horizontal: false, vertical: true)
  }

  private func browser(_ source: BrowserImportSource) -> some View {
    Button {
      Task { await model.choose(source) }
    } label: {
      GateRow(
        title: source.title, height: measures.rowHeight, ink: ink,
        isQuiet: model.absentSources.contains(source)
      ) {
        Text(text.brings(source, isAbsent: model.absentSources.contains(source)))
        Image(systemName: "chevron.forward").foregroundStyle(ink.action)
      }
    }
    .buttonStyle(GateRowStyle(ink: ink))
  }

  @ViewBuilder private var choices: some View {
    if let front = model.front {
      GateList(ink: ink) {
        if !front.libraryOnly {
          toggle(
            text.string(model.source == .arc ? "Import this Space" : "Import this profile"),
            isOn: Binding(
              get: { front.isChosen }, set: { isOn in model.updateFront { $0.isChosen = isOn } }))
        }
        if let library = front.library { parts(of: library) }
        if !front.libraryOnly, !front.space.openTabs.isEmpty {
          toggle(
            text.openTabs(front.space.openTabs.count),
            isOn: Binding(
              get: { front.takesOpenTabs },
              set: { isOn in model.updateFront { $0.takesOpenTabs = isOn } }))
        }
        if model.source == .arc { target }
        if let leftOut = text.leftOut(model.notes) {
          note(leftOut).padding(.horizontal, 16).padding(.vertical, measures.isCompact ? 6 : 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
  }

  @ViewBuilder private func parts(of library: ImportGateModel.Place.Library) -> some View {
    if library.bookmarks > 0 {
      toggle(
        text.bookmarks(library.bookmarks),
        isOn: Binding(
          get: { library.takesBookmarks },
          set: { isOn in model.updateFront { $0.library?.takesBookmarks = isOn } }))
    }
    if library.historyPages > 0 {
      toggle(
        text.historyPages(library.historyPages),
        isOn: Binding(
          get: { library.takesHistory },
          set: { isOn in model.updateFront { $0.library?.takesHistory = isOn } }))
    }
  }

  /// The other ways in, when macOS keeps the folder closed.
  private var otherWays: some View {
    GateList(ink: ink) {
      way("Choose the folder…", brings: "Everything")
      way(
        model.source == .arc ? "Export Data list…" : "Bookmarks file…",
        brings: model.source == .arc ? "Tabs only" : "Bookmarks only")
    }
  }

  private func way(_ title: String, brings: String) -> some View {
    Button {
      model.isChoosingFile = true
    } label: {
      GateRow(title: text.string(title), height: measures.rowHeight, ink: ink) {
        Text(text.string(brings))
        Image(systemName: "chevron.forward").foregroundStyle(ink.action)
      }
    }
    .buttonStyle(GateRowStyle(ink: ink))
  }

  private func toggle(_ title: String, isOn: Binding<Bool>) -> some View {
    Toggle(isOn: isOn) {
      Text(title).font(BrandFont.font(size: measures.textSize, weight: 570))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .toggleStyle(GateSwitchStyle(ink: ink, height: measures.rowHeight))
  }

  private var target: some View {
    Menu {
      Picker(
        text.string("Profile in Shaar"),
        selection: Binding(get: { model.frontTarget }, set: { model.frontTarget = $0 })
      ) {
        ForEach(model.targetChoices, id: \.self) { target in
          Text(verbatim: text.target(target, among: model.profiles)).tag(Optional(target))
        }
      }
      .pickerStyle(.inline).labelsHidden()
    } label: {
      GateRow(title: text.string("Profile in Shaar"), height: measures.rowHeight, ink: ink) {
        Text(
          verbatim: model.frontTarget.map { text.target($0, among: model.profiles) } ?? ""
        ).lineLimit(1)
        Image(systemName: "chevron.up.chevron.down").foregroundStyle(ink.action)
      }
    }
    .menuStyle(.button).buttonStyle(GateRowStyle(ink: ink)).menuIndicator(.hidden)
  }
}

/// The colors of the words, on the sky by day and by night.
struct GateInk: Equatable {
  let isNight: Bool

  private func pick(_ day: UInt32, _ night: UInt32) -> Color {
    GateColor(isNight ? night : day).color
  }

  var deep: Color { pick(0x1A1C12, 0xFBFAF6) }
  var soft: Color { pick(0x34402F, 0xE9ECD9) }
  var action: Color { pick(0x184742, 0xF2F1E3) }
  var onAction: Color { pick(0xFBFAF6, 0x143B36) }
  var card: Color { pick(0xFBFAF6, 0x17403A) }
  var pointedAt: Color { pick(0xEEF0DC, 0x205048) }
  var pressed: Color { pick(0xD6DCBE, 0x2C6156) }
  var line: Color { isNight ? GateColor(0xF2F1E3).opacity(0.14) : GateColor(0xDFE3CD).color }
}

/// The round main button, and the quiet one beside it.
struct GateButtonStyle: ButtonStyle {
  enum Kind { case main, quiet }

  let kind: Kind
  let ink: GateInk
  let measures: ImportGateColumn.Measures
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    let isMain = kind == .main
    let side: CGFloat = isMain ? (measures.isCompact ? 18 : 26) : (measures.isCompact ? 10 : 18)
    configuration.label
      .font(BrandFont.font(size: measures.textSize, weight: isMain ? 570 : 400)).lineLimit(1)
      .foregroundStyle(isMain ? ink.onAction : ink.deep)
      .padding(.horizontal, side)
      .frame(minWidth: isMain ? 112 : nil).frame(height: measures.buttonHeight)
      .background(isMain ? ink.action : .clear, in: Capsule())
      .contentShape(Capsule())
      .fixedSize(horizontal: true, vertical: false)
      .opacity(isEnabled ? 1 : 0.4).scaleEffect(configuration.isPressed ? 0.97 : 1)
  }
}

/// A title of one or two lines. Two lines are about equally long, so no word stands alone.
struct GateTitle: View {
  let words: String
  let measures: ImportGateColumn.Measures
  let ink: GateInk
  @Environment(\.gateText) private var text

  private var tracking: Double { text.language.isRightToLeft ? -0.012 : -0.034 }

  var body: some View {
    let size = measures.titleSize
    let room = measures.width + (measures.isCompact ? 8 : 0)
    Text(words).font(BrandFont.font(size: size, weight: 570)).tracking(size * tracking)
      .foregroundStyle(ink.deep).lineLimit(2).minimumScaleFactor(0.7)
      .frame(maxWidth: balancedWidth(size: size, room: room), alignment: .bottomLeading)
      .frame(width: room, alignment: .leading)
      .frame(minHeight: measures.titleHeight, alignment: .bottomLeading)
      .accessibilityAddTraits(.isHeader)
  }

  /// The smallest width in which the title has as many lines as in the whole room.
  private func balancedWidth(size: CGFloat, room: CGFloat) -> CGFloat {
    let title = NSAttributedString(
      string: words,
      attributes: [
        .font: BrandFont.nsFont(size: size, weight: 570), .kern: size * tracking,
      ])
    let height = { (width: CGFloat) in
      title.boundingRect(
        with: CGSize(width: width, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading]
      ).height
    }
    let lines = height(room)
    var width = room
    while width > room / 2, height(width - 1) <= lines { width -= 1 }
    return min(room, width + 1)
  }
}

/// The switch of the design, green when it is on. It stays a switch for VoiceOver.
private struct GateSwitchStyle: ToggleStyle {
  let ink: GateInk
  let height: CGFloat

  func makeBody(configuration: Configuration) -> some View {
    let isOn = configuration.isOn
    Button {
      configuration.isOn.toggle()
    } label: {
      HStack {
        configuration.label
        Capsule().fill(isOn ? GateColor(0x419630).color : ink.deep.opacity(0.26))
          .frame(width: 38, height: 22)
          .overlay(alignment: isOn ? .trailing : .leading) {
            Circle().fill(.white).shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
              .frame(width: 18, height: 18).padding(2)
          }
          .animation(.smooth(duration: 0.2), value: isOn)
      }
      .padding(.horizontal, 16).frame(height: height)
    }
    .buttonStyle(GateRowStyle(ink: ink))
    .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
  }
}

/// One quiet surface for everything in a list. Its words keep the edge of the column.
struct GateList<Rows: View>: View {
  let ink: GateInk
  @ViewBuilder let rows: Rows

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    VStack(spacing: 0) {
      Group(subviews: rows) { parts in
        ForEach(parts) { part in
          if part.id != parts.first?.id { ink.line.frame(height: 1) }
          part
        }
      }
    }
    .foregroundStyle(ink.deep).background(ink.card).clipShape(shape)
    .shadow(color: GateColor(0x184742).opacity(ink.isNight ? 0.3 : 0.14), radius: 14, y: 10)
    .padding(.horizontal, -16)
  }
}

struct GateRow<Trailing: View>: View {
  let title: String
  let height: CGFloat
  let ink: GateInk
  var isQuiet = false
  @ViewBuilder let trailing: Trailing

  var body: some View {
    HStack(spacing: 10) {
      Text(verbatim: title)
        .font(BrandFont.font(size: height > 40 ? 17 : 15, weight: isQuiet ? 400 : 570))
        .foregroundStyle(isQuiet ? ink.soft : ink.deep)
      Spacer(minLength: 4)
      Group { trailing }.font(BrandFont.font(size: 13, weight: 400)).foregroundStyle(ink.soft)
        .minimumScaleFactor(0.85)
    }
    .lineLimit(1).padding(.horizontal, 16).frame(height: height).contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}

struct GateRowStyle: ButtonStyle {
  let ink: GateInk

  func makeBody(configuration: Configuration) -> some View {
    Row(configuration: configuration, ink: ink)
  }

  private struct Row: View {
    let configuration: Configuration
    let ink: GateInk
    @State private var isPointedAt = false

    var body: some View {
      configuration.label
        .background(
          configuration.isPressed ? ink.pressed : isPointedAt ? ink.pointedAt : ink.card
        )
        .onHover { isPointedAt = $0 }
    }
  }
}
