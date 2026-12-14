// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

    // Hidden Chromium may ignore the scale flag. Request twice the layout
    // area from the live renderer, then restore the shell before compositing.
    let original = context.window.frame
    let viewport = runtime.view(forTabID: tab.id.uuidString)!.bounds.size
    let doubleViewport = (document["dpr"] as? NSNumber)?.doubleValue == 1
    if doubleViewport {
      let larger = NSSize(width: original.width + viewport.width,
                          height: original.height + viewport.height)
      context.window.setFrame(NSRect(origin: original.origin, size: larger), display: false)
      try await settle()
      _ = try await loaded(tab.id, expected: tab.url)
    }
    let data: Data? = await withCheckedContinuation { continuation in
      runtime.captureProbeTabID(tab.id.uuidString) { continuation.resume(returning: $0) }
    }
    if doubleViewport {
      context.window.setFrame(original, display: false)
      try await settle()
    }
