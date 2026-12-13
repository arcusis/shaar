// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
import UniformTypeIdentifiers

@testable import ArcusisBrowser

@Suite @MainActor
struct LibraryDownloadsViewTests {
  @Test func openSendsOnlyTheSelectedDownloadToWorkspace() {
    let file = URL(filePath: "/tmp/library-download.pdf")
    var opened: [URL] = []
    var revealed: [URL] = []

    LibraryDownloadsView.performDownloadFileAction(
      file, inFinder: false,
      openFile: { opened.append($0) }, revealFile: { revealed.append($0) })

    #expect(opened == [file])
    #expect(revealed.isEmpty)
  }

  @Test func showInFinderRevealsOnlyTheSelectedDownload() {
    let file = URL(filePath: "/tmp/library-download.pdf")
    var opened: [URL] = []
    var revealed: [URL] = []

    LibraryDownloadsView.performDownloadFileAction(
      file, inFinder: true,
      openFile: { opened.append($0) }, revealFile: { revealed.append($0) })

    #expect(opened.isEmpty)
    #expect(revealed == [file])
  }

  @Test func dragItemProviderExportsDirectFileURLWithRealFilename() async throws {
    let file = FileManager.default.temporaryDirectory.appending(
      path: "shaar-drag-test-\(UUID().uuidString).pdf")
    try Data("%PDF-1.4\n".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }

    let provider = DownloadDragItemProvider.make(for: file)
    #expect(provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
    #expect(provider.suggestedName == file.lastPathComponent)

    let loadedURL: URL? = await withCheckedContinuation { continuation in
      _ = provider.loadObject(ofClass: URL.self) { url, _ in
        continuation.resume(returning: url)
      }
    }
    #expect(loadedURL?.standardizedFileURL == file.standardizedFileURL)
    #expect(loadedURL?.lastPathComponent == file.lastPathComponent)
  }
}
