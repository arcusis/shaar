// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// What an agent waits for on a page.
  struct AgentPageWait {
    struct Backoff {
      private var delay = Duration.milliseconds(20)

      mutating func next() -> Duration {
        defer { delay = min(delay * 2, .milliseconds(150)) }
        return delay
      }
    }

    private let condition: String
    let patience: Duration

    init(_ request: AgentRequest) {
      patience = .milliseconds(min(max(request.number("timeout") ?? 30_000, 200), 600_000))
      condition =
        if let text = request.text("text") {
          Self.containsText(text)
        } else if let text = request.text("noText") {
          "!" + Self.containsText(text)
        } else if let url = request.text("url") {
          "location.href.includes(\(AgentPageScript.quoted(url)))"
        } else if let selector = request.text("selector") {
          AgentPageScript.isVisible(selector)
        } else if let selector = request.text("hidden") {
          "!(" + AgentPageScript.isVisible(selector) + ")"
        } else {
          "document.readyState === 'complete'"
        }
    }

    /// Rendered whitespace, casing and hidden nodes can all differ from the source text.
    private static func containsText(_ text: String) -> String {
      """
      (() => {
        const q = \(AgentPageScript.quoted(text));
        const contains = (page) => {
          if (page.body?.innerText?.includes(q)) return true;
          for (const frame of page.querySelectorAll('iframe, frame')) {
            const child = frame.contentDocument;
            if (!child) continue;
            watch(child);
            if (contains(child)) return true;
          }
          return false;
        };
        return contains(document);
      })()
      """
    }

    /// Mutations run the check in the same microtask checkpoint. The slow tick also catches
    /// layout changes without a mutation, such as a CSS animation. A frame load can replace
    /// an entire observed document, so refresh the set of documents on each check.
    func script(timeout: Int) -> String {
      """
      new Promise((resolve, reject) => {
        const observer = new MutationObserver(check);
        const watch = page => observer.observe(page, {
          subtree: true, childList: true, characterData: true, attributes: true
        });
        const events = new AbortController();
        const options = {capture: true, signal: events.signal};
        const tick = setInterval(check, 150);
        const timer = setTimeout(() => finish(false), \(timeout));
        function finish(value, error) {
          observer.disconnect();
          events.abort();
          clearInterval(tick);
          clearTimeout(timer);
          if (error) reject(error);
          else resolve(value);
        }
        function check() {
          try {
            observer.disconnect();
            watch(document);
            if (\(condition)) finish(true);
          } catch (error) {
            finish(false, error);
          }
        }
        for (const name of ['load', 'hashchange', 'popstate', 'transitionend', 'animationend']) {
          window.addEventListener(name, check, options);
        }
        window.addEventListener('pagehide', () => finish(false), {...options, capture: false});
        window.navigation?.addEventListener('currententrychange', check, options);
        document.addEventListener('readystatechange', check, options);
        check();
      })
      """
    }
  }

  extension AgentPageInput {
    /// Keeps to its time also if the page does not answer at all.
    func wait(for wait: AgentPageWait) async throws {
      let deadline = ContinuousClock.now + wait.patience
      let work = Task { try await waitForScript(until: deadline, wait.script) }
      let end = Task {
        try await Task.sleep(until: deadline)
        work.cancel()
      }
      defer { end.cancel() }
      do {
        try await withTaskCancellationHandler {
          try await work.value
        } onCancel: {
          work.cancel()
        }
      } catch is CancellationError where !Task.isCancelled {
        throw AgentError(.timeout, "The page did not get there in time.")
      }
    }

    /// One awaited evaluation per document or chunk. Cancelling the CDP call does not stop
    /// its script, so bound the renderer's listeners even for a ten-minute wait.
    func waitForScript(
      until deadline: ContinuousClock.Instant, _ script: (Int) -> String
    ) async throws {
      var backoff = AgentPageWait.Backoff()
      while true {
        try Task.checkCancellation()
        let start = ContinuousClock.now
        guard start < deadline else { throw CancellationError() }
        let remaining = max(1, Int((deadline - start) / .milliseconds(1)))
        do {
          if try await run(script(min(remaining, 1_000))) == true {
            try Task.checkCancellation()
            return
          }
        } catch {
          // Context loss can arrive as a CDP error or in Runtime.evaluate's exceptionDetails.
          let problem = AgentError(error)
          let contextLost =
            problem.code == .invalidArgument
            && (problem.message.hasPrefix("Execution context was destroyed")
              || problem.message.hasPrefix("Cannot find context with specified id"))
          guard contextLost || [.pageError, .timeout].contains(problem.code) else { throw error }
        }
        // Only back off on a quick failure. An expired chunk can re-arm immediately.
        try await Task.sleep(until: min(start + backoff.next(), deadline))
      }
    }
  }
#endif
