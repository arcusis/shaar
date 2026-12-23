// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreServices
import Foundation

/// Names, places and marks a downloaded file by the same rules as Chromium's downloads.
enum WebKitDownloadFile {
  /// The library leaves files with this extension out until they are complete.
  static let partialExtension = "part"
  private static let longestName = 240
  /// Joiners are part of ordinary spelling in some scripts, unlike other invisible characters.
  private static let joiners = CharacterSet(charactersIn: "\u{200C}\u{200D}")
  private static let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
    .union(.controlCharacters.subtracting(joiners)).union(.newlines).union(.illegalCharacters)

  /// A name that is one visible file in one folder, whatever the site suggested.
  static func safeName(_ suggested: String) -> String {
    let kept = suggested.unicodeScalars.map { scalar in
      forbidden.contains(scalar) ? "_" : String(scalar)
    }.joined()
    var name = kept.trimmingCharacters(in: .whitespaces)
    while name.hasSuffix(".") || name.hasSuffix(" ") { name.removeLast() }
    if name.hasPrefix(".") { name = "_" + name.dropFirst() }
    return name.isEmpty ? "download" : shortened(name)
  }

  private static func shortened(_ name: String) -> String {
    guard name.utf8.count > longestName else { return name }
    let file = name as NSString
    let ending = file.pathExtension.utf8.count <= 20 ? file.pathExtension : ""
    var stem = ending.isEmpty ? name : file.deletingPathExtension
    while stem.utf8.count + ending.utf8.count + 1 > longestName { stem.removeLast() }
    return ending.isEmpty ? stem : stem + "." + ending
  }

  /// The first free place for the name: `file.pdf`, `file (1).pdf`, `file (2).pdf`.
  static func freeURL(
    named name: String, in directory: URL, suffix: String = "", except given: Set<URL> = []
  ) -> URL? {
    let file = name as NSString
    let ending = file.pathExtension.isEmpty ? "" : "." + file.pathExtension
    return (0...999).lazy.map { number in
      number == 0 ? name : "\(file.deletingPathExtension) (\(number))\(ending)"
    }.map { directory.appending(path: $0 + suffix, directoryHint: .notDirectory) }
      .first { !given.contains($0) && !isTaken($0) }
  }

  /// A dangling link also takes the name: writing through it would leave the folder.
  private static func isTaken(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
  }

  /// Marks the finished file as coming from the web, then gives it its final name.
  static func finish(partial: URL, name: String, source: URL?) throws -> URL {
    var marked = partial
    var values = URLResourceValues()
    values.quarantineProperties = quarantine(source: source)
    try marked.setResourceValues(values)
    let directory = partial.deletingLastPathComponent()
    guard let destination = freeURL(named: name, in: directory) else {
      throw CocoaError(.fileWriteFileExists)
    }
    try FileManager.default.moveItem(at: partial, to: destination)
    return destination
  }

  private static func quarantine(source: URL?) -> [String: Any] {
    var properties: [String: Any] = [
      kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String
    ]
    if let source { properties[kLSQuarantineDataURLKey as String] = source }
    return properties
  }
}
