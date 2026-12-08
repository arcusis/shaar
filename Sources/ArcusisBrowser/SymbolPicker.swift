// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// The editor's icon well; opens the symbol picker.
struct SymbolPickerButton: View {
  @Binding var symbol: String
  @Binding var isPresented: Bool
  let accessibilityLabel: String

  var body: some View {
    Button {
      isPresented = true
    } label: {
      SymbolImage(symbol: symbol).font(.system(size: 22, weight: .medium))
        .frame(width: 48, height: 48)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(accessibilityLabel)
    .popover(isPresented: $isPresented) { SymbolPicker(symbol: $symbol) }
  }
}

/// Searchable grid of SF Symbols shared by the Space and profile editors.
struct SymbolPicker: View {
  static let sectionHeaderTraits: AccessibilityTraits = .isHeader
  static let popoverSize = CGSize(width: 300, height: 340)
  @Binding var symbol: String
  var inline = false
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
        TextField(SettingsL10n.string("Search icons"), text: $query)
          .textFieldStyle(.plain)
          .accessibilityLabel(SettingsL10n.string("Search icons"))
      }
      .padding(.horizontal, 10)
      .frame(height: 32)
      .background(
        Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          ForEach(SymbolCatalog.sections(matching: query), id: \.name) { section in
            Text(SettingsL10n.string(section.name)).font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
              .accessibilityAddTraits(Self.sectionHeaderTraits)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 36), spacing: 6)], spacing: 6) {
              ForEach(section.symbols, id: \.self) { value in iconButton(value) }
            }
          }
        }
        .padding(.vertical, 2)
        // Keeps the last column clear of the overlay scroll bar.
        .padding(.trailing, 12)
      }
    }
    .padding(inline ? 12 : 14)
    .frame(
      minWidth: inline ? nil : Self.popoverSize.width,
      idealWidth: inline ? nil : Self.popoverSize.width,
      maxWidth: inline ? .infinity : Self.popoverSize.width,
      minHeight: inline ? 220 : Self.popoverSize.height,
      idealHeight: inline ? nil : Self.popoverSize.height,
      maxHeight: inline ? .infinity : Self.popoverSize.height
    )
    .background(
      inline
        ? AnyShapeStyle(Color.primary.opacity(0.03))
        : AnyShapeStyle(Color(nsColor: .windowBackgroundColor)),
      in: RoundedRectangle(cornerRadius: inline ? 12 : 0, style: .continuous)
    )
    .overlay {
      if inline {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
      }
    }
  }

  private func iconButton(_ value: String) -> some View {
    let selected = symbol == value
    return Button {
      symbol = value
      if !inline { dismiss() }
    } label: {
      SymbolImage(symbol: value)
        .font(.system(size: 16, weight: selected ? .semibold : .regular))
        .foregroundStyle(selected ? Color.accentColor : Color.primary)
        .frame(width: 36, height: 36)
        .background(
          selected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.04),
          in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(selected ? Color.accentColor.opacity(0.5) : .clear, lineWidth: 1.25)
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
    .buttonStyle(.plain)
    .help(SymbolCatalog.accessibilityLabel(for: value))
    .accessibilityLabel(SymbolCatalog.accessibilityLabel(for: value))
  }
}

/// SF Symbols offered for Spaces and profiles, grouped like a small emoji picker.
enum SymbolCatalog {
  struct Section {
    let name: String
    let symbols: [String]
  }

  static let all: [Section] = {
    let sections: [Section] = [
      Section(
        name: "General",
        symbols: [
          "house", "house.fill", "star", "star.fill", "heart", "heart.fill", "bolt", "bolt.fill",
          "flame", "flame.fill", "sparkles", "crown", "crown.fill", "flag", "flag.fill", "bookmark",
          "bookmark.fill", "tag", "tag.fill", "bell", "bell.fill", "pin", "pin.fill", "lightbulb",
          "lightbulb.fill", "target", "scope", "infinity", "seal", "checkmark.seal.fill",
        ]),
      Section(
        name: "Work",
        symbols: [
          "briefcase", "briefcase.fill", "building.2", "building.2.fill", "building.columns",
          "chart.bar", "chart.bar.fill", "chart.pie", "chart.line.uptrend.xyaxis", "doc",
          "doc.fill", "doc.text", "folder", "folder.fill", "tray", "tray.full", "archivebox",
          "calendar", "clock", "list.bullet", "checklist", "square.and.pencil", "pencil",
          "paperclip", "signature", "person.crop.rectangle", "clipboard", "printer", "paperclip",
          "chart.xyaxis.line",
        ]),
      Section(
        name: "Communication",
        symbols: [
          "envelope", "envelope.fill", "paperplane", "paperplane.fill", "bubble.left",
          "bubble.left.and.bubble.right", "phone", "video", "megaphone", "mic", "quote.bubble",
          "person", "person.fill", "person.2", "person.2.fill", "person.3", "person.crop.circle",
          "hand.wave", "hand.thumbsup", "at", "link", "globe", "message", "message.fill",
          "phone.fill", "video.fill", "captions.bubble", "bubble.right", "bubble.middle.bottom",
          "person.crop.circle.badge.checkmark",
        ]),
      Section(
        name: "Travel",
        symbols: [
          "airplane", "airplane.departure", "airplane.arrival", "car", "car.fill", "bus", "tram",
          "ferry", "sailboat", "map", "mappin.and.ellipse", "location", "signpost.right", "tent",
          "beach.umbrella", "binoculars", "suitcase", "fuelpump", "house.lodge", "bicycle",
          "train.side.front.car", "steeringwheel", "globe.americas", "globe.europe.africa",
          "location.north", "map.fill", "ticket", "figure.hiking",
        ]),
      Section(
        name: "Food",
        symbols: [
          "cup.and.saucer", "fork.knife", "takeoutbag.and.cup.and.straw", "birthday.cake", "carrot",
          "fish", "leaf", "wineglass", "mug", "waterbottle", "refrigerator", "oven",
          "birthday.cake.fill", "basket", "takeoutbag.and.cup.and.straw.fill", "fork.knife.circle",
          "carrot.fill", "fish.fill", "cup.and.saucer.fill", "popcorn", "birthday.cake",
          "frying.pan", "sink", "table.furniture", "stove", "waterbottle.fill", "wineglass.fill",
          "birthday.cake",
        ]),
      Section(
        name: "Nature",
        symbols: [
          "leaf", "leaf.fill", "tree", "camera.macro", "sun.max", "moon", "moon.stars", "cloud.sun",
          "snowflake", "drop", "flame.circle", "mountain.2", "pawprint", "dog", "cat", "bird",
          "fish", "tortoise", "hare", "ant", "ladybug", "tree.fill", "sun.max.fill", "cloud.rain",
          "cloud.snow", "wind", "thermometer.sun", "rainbow", "water.waves", "globe",
        ]),
      Section(
        name: "Money",
        symbols: [
          "dollarsign.circle", "dollarsign.square", "banknote", "creditcard", "creditcard.fill",
          "cart", "bag", "bag.fill", "wallet.pass", "sterlingsign.circle", "eurosign.circle",
          "yensign.circle", "bitcoinsign.circle", "chart.bar.xaxis", "chart.pie.fill",
          "chart.line.uptrend.xyaxis", "percent", "creditcard.and.123", "giftcard",
          "cart.fill", "basket.fill", "dollarsign", "indianrupeesign.circle", "wonsign.circle",
          "centsign.circle", "coloncurrencysign.circle", "turkishlirasign.circle",
          "australsign.circle", "francsign.circle",
        ]),
      Section(
        name: "Health",
        symbols: [
          "heart.text.square", "cross.case", "pills", "stethoscope", "bandage",
          "medical.thermometer", "syringe", "cross", "cross.fill", "lungs", "brain.head.profile",
          "allergens", "facemask", "ivfluid.bag", "heart", "figure.walk",
          "figure.mind.and.body", "bed.double", "bed.double.fill", "pill", "cross.vial",
          "cross.circle", "cross.case.fill", "medical.thermometer.fill", "waveform.path.ecg",
          "eye", "ear", "lungs.fill",
        ]),
      Section(
        name: "Sports",
        symbols: [
          "figure.run", "dumbbell", "sportscourt", "soccerball", "basketball", "volleyball",
          "tennisball", "football", "baseball", "hockey.puck", "figure.basketball", "figure.soccer",
          "figure.pool.swim", "figure.tennis", "figure.gymnastics", "figure.boxing",
          "figure.skiing.downhill", "figure.snowboarding", "figure.rugby", "figure.cricket",
          "figure.yoga", "figure.cooldown", "figure.strengthtraining.traditional", "figure.walk",
          "figure.bowling", "figure.fencing", "figure.handball", "figure.waterpolo",
          "figure.track.and.field", "medal",
        ]),
      Section(
        name: "Devices",
        symbols: [
          "laptopcomputer", "desktopcomputer", "iphone", "ipad", "applewatch", "server.rack", "cpu",
          "memorychip", "terminal", "curlybraces", "gearshape", "gearshape.2", "cube", "network",
          "wifi", "lock", "lock.shield", "key", "shield", "externaldrive", "icloud", "cloud",
          "cloud.fill", "keyboard", "computermouse", "printer", "display", "macbook", "airpods",
          "headphones",
        ]),
      Section(
        name: "Media",
        symbols: [
          "music.note", "headphones", "guitars", "film", "tv", "gamecontroller", "camera", "photo",
          "paintpalette", "paintbrush", "theatermasks", "play", "play.fill", "pause",
          "record.circle", "music.mic", "radio", "speaker.wave.2", "movieclapper",
          "photo.stack", "camera.fill", "video", "waveform", "metronome", "pianokeys",
          "music.note.list", "airplayvideo", "music.quarternote.3", "mic.fill",
        ]),
      Section(
        name: "Education",
        symbols: [
          "book", "book.fill", "books.vertical", "graduationcap", "studentdesk", "text.book.closed",
          "character.book.closed", "pencil", "ruler", "backpack", "globe", "textformat", "abc",
          "function", "sum", "atom", "testtube.2", "book.closed", "book.closed.fill", "bookmark",
          "doc.text", "highlighter", "scribble.variable", "paperclip", "magazine",
          "books.vertical.fill", "ruler.fill", "compass.drawing", "pencil.tip",
        ]),
      Section(
        name: "Home",
        symbols: [
          "house", "house.fill", "door.left.hand.closed", "sofa", "chair.lounge", "bed.double",
          "lamp.desk", "lightbulb", "washer", "dryer", "dishwasher", "refrigerator", "oven",
          "shower", "toilet", "sink", "fireplace", "house.and.flag", "house.lodge",
          "table.furniture", "cabinet", "fan", "door.garage.closed", "key.horizontal",
          "door.left.hand.open", "lamp.floor", "stairs",
        ]),
      Section(
        name: "Faith",
        symbols: [
          "✡️", "🕍", "🕎", "⛪", "✝️", "☦️", "🕌", "☪️", "🛕", "🕉️", "☸️", "⛩️", "🙏", "🕊️", "☮️",
        ]),
      Section(
        name: "Flags",
        symbols: [
          "🇮🇱", "🇺🇸", "🇬🇧", "🇨🇦", "🇦🇺", "🇫🇷", "🇩🇪", "🇮🇹", "🇪🇸", "🇳🇱", "🇨🇭", "🇬🇷", "🇯🇵", "🇮🇳",
          "🇧🇷", "🇺🇦", "🇪🇺",
        ]),
      Section(
        name: "Symbols",
        symbols: [
          "circle", "circle.fill", "square", "square.fill", "triangle", "triangle.fill", "diamond",
          "diamond.fill", "hexagon", "hexagon.fill", "octagon", "seal.fill", "capsule", "rhombus",
          "square.stack", "square.stack.3d.up", "square.grid.2x2", "circle.grid.3x3",
          "rectangle.3.group", "app", "app.fill", "staroflife", "asterisk", "number", "plus.circle",
          "smallcircle.filled.circle", "circle.hexagongrid", "sparkle", "rays", "wand.and.stars",
        ]),
    ]
    var seen = Set<String>()
    return sections.map { section in
      Section(name: section.name, symbols: section.symbols.filter { seen.insert($0).inserted })
    }
  }()

  static func accessibilityLabel(for symbol: String) -> String {
    if let label = emojiLabels[symbol] { return label }
    return symbol.replacingOccurrences(of: ".", with: " ").capitalized
  }

  private static let emojiLabels: [String: String] = [
    "✡️": "Star of David", "🕍": "Synagogue", "🕎": "Menorah", "⛪": "Church",
    "✝️": "Cross", "☦️": "Orthodox Cross", "🕌": "Mosque", "☪️": "Star and Crescent",
    "🛕": "Hindu Temple", "🕉️": "Om", "☸️": "Wheel of Dharma", "⛩️": "Shinto Shrine",
    "🙏": "Prayer", "🕊️": "Dove", "☮️": "Peace",
    "🇮🇱": "Flag of Israel", "🇺🇸": "Flag of United States", "🇬🇧": "Flag of United Kingdom",
    "🇨🇦": "Flag of Canada", "🇦🇺": "Flag of Australia", "🇫🇷": "Flag of France",
    "🇩🇪": "Flag of Germany", "🇮🇹": "Flag of Italy", "🇪🇸": "Flag of Spain",
    "🇳🇱": "Flag of Netherlands", "🇨🇭": "Flag of Switzerland", "🇬🇷": "Flag of Greece",
    "🇯🇵": "Flag of Japan", "🇮🇳": "Flag of India", "🇧🇷": "Flag of Brazil",
    "🇺🇦": "Flag of Ukraine", "🇪🇺": "Flag of European Union",
  ]

  private static let keywords: [String: String] = [
    "airplane": "plane flight travel", "airplane.departure": "plane flight takeoff",
    "airplane.arrival": "plane flight landing", "dollarsign.circle": "money cash finance",
    "dollarsign.square": "money cash finance", "banknote": "money cash bill",
    "creditcard": "money payment finance", "creditcard.fill": "money payment finance",
    "terminal": "code programming developer", "curlybraces": "code programming developer",
    "chevron.left.forwardslash.chevron.right": "code programming developer",
    "laptopcomputer": "computer code work", "graduationcap": "education school learning",
    "fork.knife": "food meal restaurant", "cup.and.saucer": "food coffee tea",
    "figure.run": "sports exercise fitness", "heart.text.square": "health medical",
    "paperplane": "send message flight", "car": "travel vehicle drive",
    "✡️": "star of david magen david judaism jewish israel religion",
    "🕍": "synagogue shul temple judaism jewish religion",
    "🕎": "menorah hanukkah chanukah judaism jewish religion",
    "⛪": "church christian christianity chapel cathedral religion",
    "✝️": "cross christian christianity religion",
    "☦️": "orthodox cross christian christianity religion",
    "🕌": "mosque islam muslim religion",
    "☪️": "crescent islam muslim religion",
    "🛕": "temple hindu hinduism religion",
    "🕉️": "om hindu hinduism religion",
    "☸️": "dharma buddhism buddhist religion",
    "⛩️": "shrine shinto religion",
    "🙏": "pray prayer religion",
    "🕊️": "dove peace religion",
    "☮️": "peace symbol religion",
    "🇮🇱": "israel israeli flag jerusalem tel aviv hasbara",
    "🇺🇸": "usa us america united states flag",
    "🇬🇧": "uk britain england united kingdom flag",
    "🇨🇦": "canada canadian flag",
    "🇦🇺": "australia australian flag",
    "🇫🇷": "france french flag",
    "🇩🇪": "germany german flag",
    "🇮🇹": "italy italian flag",
    "🇪🇸": "spain spanish flag",
    "🇳🇱": "netherlands dutch holland flag",
    "🇨🇭": "switzerland swiss flag",
    "🇬🇷": "greece greek flag",
    "🇯🇵": "japan japanese flag",
    "🇮🇳": "india indian flag",
    "🇧🇷": "brazil brazilian flag",
    "🇺🇦": "ukraine ukrainian flag",
    "🇪🇺": "eu europe european union flag",
  ]

  static func sections(matching query: String) -> [Section] {
    let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
    return all.compactMap { section in
      let sectionMatches =
        needle.isEmpty
        || section.name.localizedCaseInsensitiveContains(needle)
        || SettingsL10n.string(section.name).localizedCaseInsensitiveContains(needle)
      let symbols = section.symbols.filter { symbol in
        isAvailable(symbol) && (sectionMatches || searchText(for: symbol).contains(needle))
      }
      return symbols.isEmpty ? nil : Section(name: section.name, symbols: symbols)
    }
  }

  private static func searchText(for symbol: String) -> String {
    "\(symbol) \(keywords[symbol, default: ""])".lowercased()
  }

  static func isAvailable(_ symbol: String) -> Bool {
    if !symbol.allSatisfy(\.isASCII) { return !symbol.isEmpty }
    return NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil
  }
}

struct SymbolImage: View {
  let symbol: String
  var body: some View {
    if NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil {
      Image(systemName: symbol)
    } else {
      Text(symbol)
    }
  }
}
