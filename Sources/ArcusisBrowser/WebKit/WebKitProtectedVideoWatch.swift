// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import WebKit

/// Notices protected video that does not play in WebKit either, which leaves a black picture.
///
/// WebKit tells an app nothing about it. So a script beside the page's own ones looks at each clip
/// that reports itself as encrypted: it failed when it has an error, or when it should play and its
/// time stands still. A service that shows a message of its own plays no such clip.
@MainActor
final class WebKitProtectedVideoWatch: NSObject, WKScriptMessageHandler {
  private static let name = "protectedVideo"
  weak var tabs: WebKitTabs?
  /// How long a clip may take to get its key and its first picture.
  private let patience: Duration

  init(patience: Duration = .seconds(20)) { self.patience = patience }

  func attach(to configuration: WKWebViewConfiguration) {
    let content = configuration.userContentController
    content.add(self, contentWorld: .defaultClient, name: Self.name)
    content.addUserScript(
      WKUserScript(
        source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false,
        in: .defaultClient))
  }

  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard let fails = message.body as? Bool,
      let page = tabs?.openPages.first(where: { $0.view === message.webView })
    else { return }
    tabs?.engine?.protectedVideo(in: page, fails: fails)
  }

  private var script: String {
    """
    (() => {
      const patience = \(patience / .milliseconds(1));
      const clips = new WeakSet(), waiting = new WeakMap(), failed = new Set();
      const tell = () => webkit.messageHandlers.\(Self.name).postMessage(failed.size > 0);
      const stop = clip => { clearTimeout(waiting.get(clip)); waiting.delete(clip); };
      const fail = clip => {
        stop(clip);
        if (failed.has(clip)) return;
        failed.add(clip);
        if (failed.size === 1) tell();
      };
      const watch = clip => {
        if (clip.error) return fail(clip);
        if (clip.paused || waiting.has(clip)) return;
        const time = clip.currentTime;
        waiting.set(clip, setTimeout(() => {
          waiting.delete(clip);
          if (!clip.paused && !clip.ended && clip.currentTime === time) fail(clip);
        }, patience));
      };
      const on = (type, action) => document.addEventListener(
        type, event => { if (clips.has(event.target)) action(event.target); }, true);
      document.addEventListener('encrypted', event => {
        clips.add(event.target);
        watch(event.target);
      }, true);
      for (const type of ['play', 'waiting', 'waitingforkey', 'error']) on(type, watch);
      for (const type of ['pause', 'emptied']) on(type, stop);
      on('timeupdate', clip => {
        if (clip.paused || clip.seeking || clip.readyState < 3) return;
        stop(clip);
        if (failed.delete(clip) && !failed.size) tell();
        // A jump reports the time too, and the clip can stand still after it.
        watch(clip);
      });
    })();
    """
  }
}
