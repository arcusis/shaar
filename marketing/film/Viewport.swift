// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

    // Chromium surfaces live outside AppKit's bitmap cache. Replace each
    // with a live capture for the duration of this one offscreen draw.
    let ids = context.store.selectedSplit?.tabIDs ?? [tab.id]
    let original = context.window.frame
    let size = runtime.view(forTabID: tab.id.uuidString)!.bounds.size
    let double = (document["dpr"] as? NSNumber)?.doubleValue == 1 && file != "inspect.png"
    if double {
      context.window.setFrame(NSRect(origin: original.origin, size: NSSize(
        width: original.width + size.width * CGFloat(ids.count), height: original.height + size.height)), display: false)
      try await settle()
    }
    var images: [UUID: NSImage] = [:]
    var overlays: [(NSView, NSImageView)] = []
    defer {
      for (page, image) in overlays {
        image.removeFromSuperview()
        page.isHidden = false
      }
    }
    for id in ids {
      if ids.count > 1 {
        context.store.perform(.tab(space: context.store.session.selectedSpaceID, tab: id))
        try await settle()
      }
      guard
        let url = context.store.session.selectedSpace.tabs.first(where: { $0.id == id })?.url
      else { throw Failure("Missing pane") }
      _ = try await loaded(id, expected: url)
      let data: Data? = await withCheckedContinuation { continuation in
        runtime.captureProbeTabID(id.uuidString) { continuation.resume(returning: $0) }
      }
      guard let data, let image = NSImage(data: data) else { throw Failure("Missing pixels") }
      images[id] = image
    }
    if ids.count > 1 { context.store.perform(.tab(space: context.store.session.selectedSpaceID, tab: tab.id)) }
    if double { context.window.setFrame(original, display: false) }
    try await settle()
    for id in ids {
      guard let page = runtime.view(forTabID: id.uuidString), let parent = page.superview,
        let image = images[id] else { throw Failure("Missing pane after restore") }
      let replacement = NSImageView(frame: page.frame)
      replacement.image = image
      replacement.imageScaling = .scaleAxesIndependently
      parent.addSubview(replacement, positioned: .above, relativeTo: page)
      page.isHidden = true
      overlays.append((page, replacement))
    }
    try save(context.window.contentView!.superview!, file: file, description: description, document: document)
  }
