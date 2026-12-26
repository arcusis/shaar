// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

@MainActor
final class AboutWindow: NSWindow {
  private var reader: AcknowledgementsWindow?

  init(bundle: Bundle = .main) {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 340, height: 280),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    title = ShellL10n.format("About %@", arguments: [.string(ProductIdentity.name)])
    let icon = NSImageView(image: NSApplication.shared.applicationIconImage)
    icon.setAccessibilityElement(false)
    let name = NSTextField(labelWithString: ProductIdentity.name)
    name.font = .preferredFont(forTextStyle: .title1)
    let stack = NSStackView(views: [icon, name])
    stack.orientation = .vertical
    stack.alignment = .centerX
    if let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String {
      let build = bundle.infoDictionary?["CFBundleVersion"] as? String
      let number = version + (build.map { " (\($0))" } ?? "")
      let label = NSTextField(labelWithString: PanelsL10n.format("Version %@", .string(number)))
      label.isSelectable = true
      stack.addArrangedSubview(label)
    }
    if let copyright = bundle.infoDictionary?["NSHumanReadableCopyright"] as? String {
      let label = NSTextField(labelWithString: copyright)
      label.textColor = .secondaryLabelColor
      label.font = .preferredFont(forTextStyle: .caption1)
      stack.addArrangedSubview(label)
    }
    let button = NSButton(
      title: ShellL10n.string("Acknowledgements"), target: self, action: #selector(showNotices))
    button.keyEquivalent = "\r"
    stack.addArrangedSubview(button)
    stack.translatesAutoresizingMaskIntoConstraints = false
    guard let contentView else { return }
    contentView.addSubview(stack)
    NSLayoutConstraint.activate([
      icon.widthAnchor.constraint(equalToConstant: 96),
      icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
      stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
    ])
    initialFirstResponder = button
    center()
  }

  @objc private func showNotices() {
    if reader == nil {
      let index = Bundle.main.url(forResource: "Acknowledgements", withExtension: "json")
      reader = AcknowledgementsWindow(index: index.flatMap { try? Acknowledgements.load($0) })
    }
    reader?.makeKeyAndOrderFront(nil)
  }

  override func cancelOperation(_ sender: Any?) { close() }
}
