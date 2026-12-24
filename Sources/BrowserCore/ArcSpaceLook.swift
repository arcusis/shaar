// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The icon and color of an Arc Space, as near as a Space in Shaar can have them.
enum ArcSpaceLook {
  private typealias Object = [String: Any]

  /// Names of the icons that Arc offers, each with the nearest one from the icon picker of Shaar.
  static let symbols = [
    "airplane": "airplane", "albums": "photo.stack", "apps": "circle.grid.3x3", "bag": "bag.fill",
    "bandage": "bandage", "barbell": "dumbbell", "baseball": "baseball", "bed": "bed.double.fill",
    "bonfire": "flame.fill", "book": "book.fill", "bookmark": "bookmark.fill",
    "bulb": "lightbulb.fill", "calendar": "calendar", "chatBubbleEllipses": "message.fill",
    "checkbox": "checklist", "cloud": "cloud.fill", "cloudOutline": "cloud",
    "code": "curlybraces", "colorPallete": "paintpalette", "construction": "gearshape.2",
    "copy": "square.stack", "document": "doc.fill", "ellipse": "circle.fill",
    "fileTrayFull": "tray.full", "flag": "flag.fill", "flash": "bolt.fill",
    "folder": "folder.fill", "gift": "giftcard", "grid": "square.grid.2x2", "heart": "heart.fill",
    "layers": "square.stack.3d.up", "leaf": "leaf.fill", "mail": "envelope.fill",
    "map": "map.fill", "medical": "asterisk", "moon": "moon", "musicalNote": "music.note",
    "notifications": "bell.fill", "paw": "pawprint", "people": "person.2.fill",
    "pizza": "fork.knife.circle", "planet": "globe.americas", "receipt": "doc.text",
    "restaurant": "fork.knife", "search": "binoculars", "server": "server.rack",
    "shapes": "circle.hexagongrid", "skull": "theatermasks", "square": "square.fill",
    "star": "star.fill", "sunny": "sun.max.fill", "terminal": "terminal",
    "thumbsUp": "hand.thumbsup", "train": "tram", "triangle": "triangle.fill",
    "video": "video.fill",
  ]

  static func symbol(_ value: Any?) -> String? {
    guard let icon = value as? Object else { return nil }
    for key in ["emoji_v2", "emoji"] {
      if let emoji = text(icon[key]).flatMap(emoji) { return emoji }
    }
    return text(icon["icon"]).flatMap { symbols[$0] }
  }

  /// The value itself, one inside `_0`, or the number of a character.
  private static func text(_ value: Any?) -> String? {
    let value = (value as? Object)?["_0"] ?? value
    if let number = value as? NSNumber {
      return UInt32(exactly: number).flatMap(Unicode.Scalar.init).map { String($0) }
    }
    return value as? String
  }

  /// Exactly one picture, because an icon has room for one.
  private static func emoji(_ value: String) -> String? {
    guard value.count == 1, value.unicodeScalars.contains(where: \.properties.isEmoji),
      value.first?.isNumber == false, value.first?.isASCII == false
    else { return nil }
    return value
  }

  /// The middle tone that Arc keeps beside a theme, else the first color of the theme.
  static func color(_ value: Any?) -> SpaceRGBColor? {
    let theme = value as? Object
    let tones = theme?["primaryColorPalette"] as? Object
    return rgb(tones?["midTone"]) ?? theme.flatMap(firstColor)
  }

  /// The JSON reader ends lists inside lists after a few hundred levels.
  private static func firstColor(in value: Any) -> SpaceRGBColor? {
    if let color = rgb(value) { return color }
    if let object = value as? Object {
      return object.keys.sorted().lazy.compactMap { object[$0].flatMap(firstColor) }.first
    }
    return (value as? [Any])?.lazy.compactMap(firstColor).first
  }

  private static func rgb(_ value: Any?) -> SpaceRGBColor? {
    guard let object = value as? Object, let red = channel(object["red"]),
      let green = channel(object["green"]), let blue = channel(object["blue"])
    else { return nil }
    return SpaceRGBColor(red: red, green: green, blue: blue)
  }

  private static func channel(_ value: Any?) -> UInt8? {
    (value as? NSNumber).map { UInt8((min(max($0.doubleValue, 0), 1) * 255).rounded()) }
  }
}
