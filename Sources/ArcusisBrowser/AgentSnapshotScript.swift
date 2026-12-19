// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import CryptoKit
  import Foundation

  /// Pure Swift generator for hardened page-snapshot, screenshot-masking, live-probe,
  /// and Phase 1 `dom_fallback` scripts executed via `Runtime.evaluate`.
  ///
  /// Security note (C1): Every script captures needed built-in functions and prototypes in a
  /// local closure and keys the per-session ref store via an unguessable per-session `Symbol.for`
  /// token rather than a fixed global property name. On engines with ABI >= 28 where
  /// `Page.createIsolatedWorld` is available, callers must execute these scripts in a dedicated
  /// isolated world (`executionContextId`) so untrusted page scripts cannot tamper with built-ins.
  enum AgentSnapshotScript {
    static let maxAriaLabelLength = 160
    static let redactedSensitiveMarker = "[REDACTED:sensitive]"

    private static let sensitiveAutocompleteTokens: Set<String> = [
      "current-password",
      "new-password",
      "one-time-code",
      "cc-name",
      "cc-given-name",
      "cc-additional-name",
      "cc-family-name",
      "cc-number",
      "cc-exp",
      "cc-exp-month",
      "cc-exp-year",
      "cc-csc",
      "cc-type",
    ]

    private static let sensitiveKeywords: [String] = [
      "password",
      "passwd",
      "passcode",
      "passphrase",
      "secret",
      "cvv",
      "cvc",
      "csc",
      "security code",
      "card number",
      "credit card",
      "debit card",
      "one-time",
      "one time",
      "otp",
      "2fa",
      "mfa",
      "totp",
      "verification code",
      "auth code",
      "recovery code",
      "seed phrase",
      "private key",
      "api key",
      "apikey",
      "access token",
      "ssn",
      "social security",
      // Hebrew sensitive field labels
      "סיסמה",
      "סיסמא",
      "קוד אימות",
      "קוד חד פעמי",
      "קוד חד-פעמי",
      "קוד אבטחה",
      "מספר כרטיס",
      "כרטיס אשראי",
      "תוקף כרטיס",
      "ספרות בגב הכרטיס",
      "תעודת זהות",
      "ת.ז.",
    ]

    /// Collapses whitespace, strips control and bidi override characters, and caps at 160 chars.
    static func sanitizeAccessibleLabel(_ raw: String, maxLength: Int = maxAriaLabelLength)
      -> String
    {
      let filteredScalars = raw.unicodeScalars.filter { scalar in
        let v = scalar.value
        if v < 0x20 || v == 0x7F { return v == 0x09 || v == 0x0A || v == 0x0D }
        if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v)
          || v == 0x061C || v == 0x200E || v == 0x200F
        {
          return false
        }
        return true
      }
      let collapsed = String(String.UnicodeScalarView(filteredScalars))
        .components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
      guard collapsed.count > maxLength else { return collapsed }
      return String(collapsed.prefix(maxLength))
    }

    /// Mirrors the JavaScript sensitive-field classifier for deterministic Swift unit testing.
    static func isSensitiveFieldMetadata(
      type: String? = nil, autocomplete: String? = nil, name: String? = nil, id: String? = nil,
      label: String? = nil, placeholder: String? = nil, webkitTextSecurity: String? = nil,
      isSplitOTP: Bool = false, wasPassword: Bool = false
    ) -> Bool {
      if wasPassword || isSplitOTP { return true }
      let normalizedType = type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
      if normalizedType == "password" { return true }

      let textSecurity =
        webkitTextSecurity?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
      if !textSecurity.isEmpty && textSecurity != "none" { return true }

      if let autocomplete {
        let tokens = autocomplete.lowercased()
          .split(whereSeparator: { $0.isWhitespace })
          .map(String.init)
        for token in tokens {
          if token.hasPrefix("cc-") || sensitiveAutocompleteTokens.contains(token) {
            return true
          }
        }
      }

      let combined = [name, id, label, placeholder]
        .compactMap { $0 }
        .joined(separator: " ")
        .lowercased()
      guard !combined.isEmpty else { return false }
      return sensitiveKeywords.contains { combined.contains($0) }
    }

    /// Computes a deterministic SHA-256 semantic fingerprint for ref validation.
    static func computeSemanticHash(
      role: String, tag: String, name: String, inputType: String?, href: String? = nil,
      formAction: String? = nil, buttonType: String? = nil, origin: String,
      frameOrigin: String, isSensitive: Bool
    ) -> String {
      let payload = [
        role,
        tag,
        name,
        inputType ?? "",
        href ?? "",
        formAction ?? "",
        buttonType ?? "",
        origin,
        frameOrigin,
        isSensitive ? "1" : "0",
      ].joined(separator: "\u{1F}")
      let digest = SHA256.hash(data: Data(payload.utf8))
      return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Safely encodes a Swift value as a JavaScript literal using JSON serialization.
    static func jsLiteral(_ value: String) -> String {
      guard let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
        let array = String(data: data, encoding: .utf8),
        array.count >= 2
      else {
        return "\"\""
      }
      return String(array.dropFirst().dropLast())
    }

    /// Shared hardened JavaScript helper body capturing built-ins in a local closure.
    private static func sharedHelpersJS(sessionToken: String) -> String {
      """
      const _Object = Object;
      const _Reflect = Reflect;
      const _apply = _Reflect.apply;
      const _freeze = _Object.freeze;
      const _defineProperty = _Object.defineProperty;
      const _getOwnPropertyDescriptor = _Object.getOwnPropertyDescriptor;
      const _Map = Map;
      const _Set = Set;
      const _WeakSet = WeakSet;
      const _WeakRef = typeof WeakRef === 'function' ? WeakRef : null;
      const _SymbolFor = Symbol.for;
      const _isFinite = Number.isFinite;
      const _parseFloat = Number.parseFloat;
      const _MathMin = Math.min;
      const _MathMax = Math.max;
      const _MathAbs = Math.abs;
      const _getComputedStyle = window.getComputedStyle.bind(window);
      const _getBoundingClientRect = Element.prototype.getBoundingClientRect;
      const _getAttribute = Element.prototype.getAttribute;
      const _hasAttribute = Element.prototype.hasAttribute;
      const _matches = Element.prototype.matches;
      const _contains = Node.prototype.contains;
      const _docQSA = Document.prototype.querySelectorAll;
      const _elQSA = Element.prototype.querySelectorAll;
      const _elemFromPoint = Document.prototype.elementFromPoint;
      const _elemsFromPoint = Document.prototype.elementsFromPoint;
      const _createTreeWalker = Document.prototype.createTreeWalker;
      const _arrayFrom = Array.from;

      const MAX_LABEL = \(maxAriaLabelLength);
      const REDACTED = \(jsLiteral(redactedSensitiveMarker));
      const REF_SYMBOL = _SymbolFor('shaar.agent.refs.' + \(jsLiteral(sessionToken)));
      const PW_SYMBOL = _SymbolFor('shaar.agent.pw.' + \(jsLiteral(sessionToken)));

      const SENSITIVE_AUTOCOMPLETE = new _Set([
        'current-password', 'new-password', 'one-time-code',
        'cc-name', 'cc-given-name', 'cc-additional-name', 'cc-family-name',
        'cc-number', 'cc-exp', 'cc-exp-month', 'cc-exp-year', 'cc-csc', 'cc-type'
      ]);
      const SENSITIVE_KEYWORDS = _freeze([
        'password', 'passwd', 'passcode', 'passphrase', 'secret',
        'cvv', 'cvc', 'csc', 'security code', 'card number', 'credit card', 'debit card',
        'one-time', 'one time', 'otp', '2fa', 'mfa', 'totp',
        'verification code', 'auth code', 'recovery code', 'seed phrase',
        'private key', 'api key', 'apikey', 'access token', 'ssn', 'social security',
        '\\u05e1\\u05d9\\u05e1\\u05de\\u05d4', '\\u05e1\\u05d9\\u05e1\\u05de\\u05d0',
        '\\u05e7\\u05d5\\u05d3 \\u05d0\\u05d9\\u05de\\u05d5\\u05ea',
        '\\u05e7\\u05d5\\u05d3 \\u05d7\\u05d3 \\u05e4\\u05e2\\u05de\\u05d9',
        '\\u05e7\\u05d5\\u05d3 \\u05d7\\u05d3-\\u05e4\\u05e2\\u05de\\u05d9',
        '\\u05e7\\u05d5\\u05d3 \\u05d0\\u05d1\\u05d8\\u05d7\\u05d4',
        '\\u05de\\u05e1\\u05e4\\u05e8 \\u05db\\u05e8\\u05d8\\u05d9\\u05e1',
        '\\u05db\\u05e8\\u05d8\\u05d9\\u05e1 \\u05d0\\u05e9\\u05e8\\u05d0\\u05d9',
        '\\u05ea\\u05d5\\u05e7\\u05e3 \\u05db\\u05e8\\u05d8\\u05d9\\u05e1',
        '\\u05e1\\u05e4\\u05e8\\u05d5\\u05ea \\u05d1\\u05d2\\u05d1 \\u05d4\\u05db\\u05e8\\u05d8\\u05d9\\u05e1',
        '\\u05ea\\u05e2\\u05d5\\u05d3\\u05ea \\u05d6\\u05d4\\u05d5\\u05ea',
        '\\u05ea.\\u05d6.'
      ]);
      if (!globalThis[PW_SYMBOL]) {
        _defineProperty(globalThis, PW_SYMBOL, {
          value: new _WeakSet(), enumerable: false, configurable: false, writable: false
        });
      }
      const passwordSeen = globalThis[PW_SYMBOL];

      function safeAttr(el, name) {
        try { return _apply(_getAttribute, el, [name]); } catch (_) { return null; }
      }
      function safeHasAttr(el, name) {
        try { return _apply(_hasAttribute, el, [name]); } catch (_) { return false; }
      }
      function safeContains(parent, child) {
        try { return _apply(_contains, parent, [child]); } catch (_) { return false; }
      }
      function safeRect(el) {
        return _apply(_getBoundingClientRect, el, []);
      }
      function styleFor(el) {
        const win = (el.ownerDocument && el.ownerDocument.defaultView) || window;
        return win === window ? _getComputedStyle(el) : win.getComputedStyle(el);
      }
      function cleanText(raw, limit = MAX_LABEL) {
        if (!raw) return '';
        const stripped = String(raw)
          .replace(/[\\u0000-\\u0008\\u000B\\u000C\\u000E-\\u001F\\u007F\\u061C\\u200E\\u200F\\u202A-\\u202E\\u2066-\\u2069]/g, '')
          .replace(/\\s+/g, ' ')
          .trim();
        return stripped.length > limit ? stripped.slice(0, limit) : stripped;
      }
      function parseColorAlpha(colorStr) {
        if (!colorStr) return 1;
        const s = String(colorStr).trim().toLowerCase();
        if (s === 'transparent' || s === 'none') return 0;
        const rgba = s.match(/^rgba?\\(([^)]+)\\)$/);
        if (rgba) {
          const parts = rgba[1].split(/[,/\\s]+/).filter(Boolean);
          if (parts.length >= 4) {
            const rawA = parts[3];
            const val = rawA.endsWith('%') ? _parseFloat(rawA) / 100 : _parseFloat(rawA);
            return _isFinite(val) ? val : 1;
          }
        }
        const hsla = s.match(/^hsla?\\(([^)]+)\\)$/);
        if (hsla) {
          const parts = hsla[1].split(/[,/\\s]+/).filter(Boolean);
          if (parts.length >= 4) {
            const rawA = parts[3];
            const val = rawA.endsWith('%') ? _parseFloat(rawA) / 100 : _parseFloat(rawA);
            return _isFinite(val) ? val : 1;
          }
        }
        return 1;
      }
      function hasZeroOpacityFilter(filterStr) {
        if (!filterStr || filterStr === 'none') return false;
        const m = String(filterStr).toLowerCase().match(/opacity\\(([^)]+)\\)/);
        if (!m) return false;
        const raw = m[1].trim();
        const val = raw.endsWith('%') ? _parseFloat(raw) / 100 : _parseFloat(raw);
        return _isFinite(val) && val < 0.05;
      }
      function hasHidingClipPath(clipPath) {
        if (!clipPath || clipPath === 'none') return false;
        const s = String(clipPath).toLowerCase().replace(/\\s+/g, '');
        if (s.includes('inset(50%') || s.includes('inset(100%') || s.includes('inset(99%')) return true;
        if (s.startsWith('circle(0') || s.startsWith('ellipse(0') || s.startsWith('polygon(0px0px,0px0px')) return true;
        if (s === 'path("")' || s === "path('')") return true;
        return false;
      }
      function cumulativeFrameOffset(doc) {
        let ox = 0;
        let oy = 0;
        let curWin = doc && doc.defaultView;
        let guard = 0;
        while (curWin && curWin !== window && guard < 8) {
          guard++;
          try {
            const frameEl = curWin.frameElement;
            if (!frameEl) break;
            const fr = safeRect(frameEl);
            const fs = styleFor(frameEl);
            ox += fr.left + (_parseFloat(fs.borderLeftWidth) || 0) + (_parseFloat(fs.paddingLeft) || 0);
            oy += fr.top + (_parseFloat(fs.borderTopWidth) || 0) + (_parseFloat(fs.paddingTop) || 0);
            curWin = curWin.parent;
          } catch (_) {
            break;
          }
        }
        return { x: ox, y: oy };
      }
      function topViewportRect(el) {
        const r = safeRect(el);
        const off = cumulativeFrameOffset(el.ownerDocument);
        return {
          left: r.left + off.x,
          top: r.top + off.y,
          right: r.right + off.x,
          bottom: r.bottom + off.y,
          width: r.width,
          height: r.height,
          localLeft: r.left,
          localTop: r.top,
          localRight: r.right,
          localBottom: r.bottom
        };
      }
      function isElementVisible(el, checkTextColor = false) {
        if (!el || !el.isConnected) return false;
        let cur = el;
        while (cur && cur.nodeType === 1) {
          if (safeHasAttr(cur, 'hidden') || safeHasAttr(cur, 'inert')) return false;
          if (safeAttr(cur, 'aria-hidden') === 'true') return false;
          const style = styleFor(cur);
          if (style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse') return false;
          const opacity = _parseFloat(style.opacity);
          if (!_isFinite(opacity) || opacity < 0.05) return false;
          if (hasZeroOpacityFilter(style.filter)) return false;
          const clip = style.clip || '';
          if (clip === 'rect(0px, 0px, 0px, 0px)' || clip === 'rect(0, 0, 0, 0)') return false;
          if (hasHidingClipPath(style.clipPath)) return false;
          if (style.overflow === 'hidden' || style.overflow === 'clip' || style.overflowX === 'hidden' || style.overflowY === 'hidden') {
            const cr = safeRect(cur);
            if (cr.width <= 2 || cr.height <= 2) return false;
          }
          if (cur === el) {
            const tag = (el.tagName || '').toLowerCase();
            const fontSize = _parseFloat(style.fontSize);
            if (_isFinite(fontSize) && fontSize < 4 && !['img', 'svg', 'input', 'canvas', 'video'].includes(tag)) {
              return false;
            }
            if (checkTextColor) {
              const colorAlpha = parseColorAlpha(style.color);
              const fillColor = style.getPropertyValue('-webkit-text-fill-color');
              const fillAlpha = fillColor ? parseColorAlpha(fillColor) : colorAlpha;
              if (colorAlpha < 0.05 || fillAlpha < 0.05) return false;
              if (tag === 'svg' || tag === 'text' || tag === 'tspan') {
                const svgFillAlpha = parseColorAlpha(style.fill);
                const svgFillOp = _parseFloat(style.fillOpacity);
                if (svgFillAlpha < 0.05 || (_isFinite(svgFillOp) && svgFillOp < 0.05)) return false;
              }
            }
          }
          const parent = cur.parentElement || (cur.getRootNode && cur.getRootNode().host) || null;
          cur = parent;
        }
        const rect = topViewportRect(el);
        if (!_isFinite(rect.width) || !_isFinite(rect.height)) return false;
        if (rect.width <= 2 || rect.height <= 2) return false;
        const vw = window.innerWidth || document.documentElement.clientWidth || 0;
        const vh = window.innerHeight || document.documentElement.clientHeight || 0;
        if (rect.right <= 0 || rect.bottom <= 0 || rect.left >= vw || rect.top >= vh) return false;
        return true;
      }
      function isHitOwnedByElement(el, hit) {
        if (!hit) return false;
        if (hit === el || safeContains(el, hit)) return true;
        if (el.labels && _arrayFrom(el.labels).some(l => l === hit || safeContains(l, hit))) {
          return true;
        }
        return false;
      }
      function deepElementFromPoint(doc, x, y) {
        let hit = _apply(_elemFromPoint, doc, [x, y]);
        let guard = 0;
        while (hit && hit.shadowRoot && typeof hit.shadowRoot.elementFromPoint === 'function' && guard < 12) {
          guard++;
          const next = hit.shadowRoot.elementFromPoint(x, y);
          if (!next || next === hit) break;
          hit = next;
        }
        return hit;
      }
      function deepElementsFromPoint(doc, x, y) {
        if (typeof _elemsFromPoint !== 'function') return [];
        let rootStack;
        try { rootStack = _apply(_elemsFromPoint, doc, [x, y]) || []; } catch (_) { return []; }
        const out = [];
        const seen = new _Set();
        function expand(node, depth) {
          if (!node || seen.has(node) || depth > 10) return;
          seen.add(node);
          if (node.shadowRoot && typeof node.shadowRoot.elementsFromPoint === 'function') {
            try {
              const inner = node.shadowRoot.elementsFromPoint(x, y) || [];
              for (const child of inner) {
                if (child !== node) expand(child, depth + 1);
              }
            } catch (_) {}
          }
          out.push(node);
        }
        for (const node of rootStack) expand(node, 0);
        return out;
      }
      function hasOpaquePointerNoneCover(doc, x, y, el) {
        const stack = deepElementsFromPoint(doc, x, y);
        if (!stack.length) return null;
        for (const node of stack) {
          if (isHitOwnedByElement(el, node)) return null;
          const st = styleFor(node);
          if (st.pointerEvents === 'none') {
            const op = _parseFloat(st.opacity);
            const bgAlpha = parseColorAlpha(st.backgroundColor);
            const hasBgImg = st.backgroundImage && st.backgroundImage !== 'none';
            if ((_isFinite(op) ? op : 1) >= 0.05 && (bgAlpha >= 0.2 || hasBgImg)) {
              return (node.tagName || '').toLowerCase();
            }
          }
        }
        return null;
      }
      function checkParentFrameOcclusion(doc, topX, topY) {
        let curWin = doc && doc.defaultView;
        let guard = 0;
        while (curWin && curWin !== window && guard < 8) {
          guard++;
          try {
            const frameEl = curWin.frameElement;
            const parentDoc = frameEl && frameEl.ownerDocument;
            if (!frameEl || !parentDoc) break;
            const parentOff = cumulativeFrameOffset(parentDoc);
            const px = topX - parentOff.x;
            const py = topY - parentOff.y;
            const pWin = parentDoc.defaultView || window;
            const pvw = pWin.innerWidth || parentDoc.documentElement.clientWidth || 0;
            const pvh = pWin.innerHeight || parentDoc.documentElement.clientHeight || 0;
            if (px < 0 || py < 0 || px >= pvw || py >= pvh) {
              return { occluded: true, occludingTag: 'viewport' };
            }
            const hit = deepElementFromPoint(parentDoc, px, py);
            if (hit !== frameEl && !safeContains(frameEl, hit)) {
              return { occluded: true, occludingTag: hit ? (hit.tagName || '').toLowerCase() : null };
            }
            const parentCover = hasOpaquePointerNoneCover(parentDoc, px, py, frameEl);
            if (parentCover) {
              return { occluded: true, occludingTag: parentCover };
            }
            curWin = curWin.parent;
          } catch (_) {
            return { occluded: true, occludingTag: 'iframe' };
          }
        }
        return { occluded: false, occludingTag: null };
      }
      function checkOcclusion(el) {
        const rect = topViewportRect(el);
        const vw = window.innerWidth || document.documentElement.clientWidth || 0;
        const vh = window.innerHeight || document.documentElement.clientHeight || 0;
        if (rect.width <= 1 || rect.height <= 1) {
          return { occluded: true, occludingTag: null };
        }
        const doc = el.ownerDocument || document;
        const win = doc.defaultView || window;
        const lvw = win.innerWidth || doc.documentElement.clientWidth || 0;
        const lvh = win.innerHeight || doc.documentElement.clientHeight || 0;
        const dx = _MathMax(1, rect.width * 0.15);
        const dy = _MathMax(1, rect.height * 0.15);
        const samples = [
          [rect.localLeft + rect.width / 2, rect.localTop + rect.height / 2, rect.left + rect.width / 2, rect.top + rect.height / 2],
          [rect.localLeft + dx, rect.localTop + dy, rect.left + dx, rect.top + dy],
          [rect.localRight - dx, rect.localTop + dy, rect.right - dx, rect.top + dy],
          [rect.localLeft + dx, rect.localBottom - dy, rect.left + dx, rect.bottom - dy],
          [rect.localRight - dx, rect.localBottom - dy, rect.right - dx, rect.bottom - dy]
        ];
        // Center sample must be strictly inside viewport without clamping.
        const center = samples[0];
        if (center[0] < 0 || center[1] < 0 || center[0] >= lvw || center[1] >= lvh
            || center[2] < 0 || center[3] < 0 || center[2] >= vw || center[3] >= vh) {
          return { occluded: true, occludingTag: 'viewport' };
        }
        let occludedCount = 0;
        let firstBlocker = null;
        for (let i = 0; i < samples.length; i++) {
          const [lx, ly, tx, ty] = samples[i];
          if (lx < 0 || ly < 0 || lx >= lvw || ly >= lvh || tx < 0 || ty < 0 || tx >= vw || ty >= vh) {
            occludedCount++;
            if (!firstBlocker) firstBlocker = 'viewport';
            continue;
          }
          const parentCheck = checkParentFrameOcclusion(doc, tx, ty);
          if (parentCheck.occluded) {
            occludedCount++;
            if (!firstBlocker) firstBlocker = parentCheck.occludingTag;
            continue;
          }
          const hit = deepElementFromPoint(doc, lx, ly);
          if (!isHitOwnedByElement(el, hit)) {
            occludedCount++;
            if (!firstBlocker) firstBlocker = hit ? (hit.tagName || '').toLowerCase() : null;
            if (i === 0) return { occluded: true, occludingTag: firstBlocker };
            continue;
          }
          const cover = hasOpaquePointerNoneCover(doc, lx, ly, el);
          if (cover) {
            occludedCount++;
            if (!firstBlocker) firstBlocker = cover;
            if (i === 0) return { occluded: true, occludingTag: cover };
          }
        }
        // Reject if center is blocked (handled above) or majority of corners are covered.
        if (occludedCount >= 3) {
          return { occluded: true, occludingTag: firstBlocker };
        }
        return { occluded: false, occludingTag: null };
      }
      function visibleTextOfElement(el) {
        if (!el || !isElementVisible(el, true)) return '';
        const doc = el.ownerDocument || document;
        const walker = _apply(_createTreeWalker, doc, [el, NodeFilter.SHOW_TEXT]);
        const parts = [];
        let node;
        while ((node = walker.nextNode())) {
          const parent = node.parentElement;
          if (!parent || !isElementVisible(parent, true)) continue;
          if (isSensitiveElement(parent)) continue;
          const chunk = cleanText(node.nodeValue || '', MAX_LABEL);
          if (chunk) parts.push(chunk);
        }
        return cleanText(parts.join(' '), MAX_LABEL);
      }
      function associatedLabelText(el) {
        const parts = [];
        const ariaLabel = safeAttr(el, 'aria-label');
        if (ariaLabel) parts.push(ariaLabel);
        const labelledBy = safeAttr(el, 'aria-labelledby');
        if (labelledBy) {
          const root = el.getRootNode && el.getRootNode();
          const doc = el.ownerDocument || document;
          for (const id of labelledBy.split(/\\s+/)) {
            const node = (root && root.getElementById ? root.getElementById(id) : null) || doc.getElementById(id);
            if (node && isElementVisible(node, true)) {
              const txt = visibleTextOfElement(node);
              if (txt) parts.push(txt);
            }
          }
        }
        if (el.labels && el.labels.length) {
          for (const lbl of _arrayFrom(el.labels)) {
            if (lbl && isElementVisible(lbl, true)) {
              const txt = visibleTextOfElement(lbl);
              if (txt) parts.push(txt);
            }
          }
        }
        return cleanText(parts.join(' '));
      }
      function isSplitOTPInput(el) {
        if (!el || (el.tagName || '').toUpperCase() !== 'INPUT') return false;
        const maxLen = el.maxLength;
        if (maxLen < 1 || maxLen > 2) return false;
        let ancestor = el.parentElement;
        for (let depth = 0; depth < 3 && ancestor; depth++) {
          let shortCount = 0;
          const inputs = _apply(_elQSA, ancestor, ['input']);
          for (const s of inputs) {
            if (s.maxLength >= 1 && s.maxLength <= 2) shortCount++;
          }
          if (shortCount >= 4 && shortCount <= 8) return true;
          ancestor = ancestor.parentElement;
        }
        return false;
      }
      function isSensitiveElement(el) {
        if (!el || el.nodeType !== 1) return false;
        const tag = (el.tagName || '').toLowerCase();
        const typeAttr = (safeAttr(el, 'type') || '').toLowerCase();
        const propType = (typeof el.type === 'string' ? el.type : '').toLowerCase();
        if (typeAttr === 'password' || propType === 'password') {
          passwordSeen.add(el);
          return true;
        }
        if (passwordSeen.has(el) || el.dataset?.shaarWasPassword === '1') return true;
        try {
          const style = styleFor(el);
          const textSec = (style.getPropertyValue('-webkit-text-security') || '').trim().toLowerCase();
          if (textSec && textSec !== 'none') {
            passwordSeen.add(el);
            return true;
          }
        } catch (_) {}
        const ac = (safeAttr(el, 'autocomplete') || '').toLowerCase().split(/\\s+/).filter(Boolean);
        for (const tok of ac) {
          if (tok.startsWith('cc-') || SENSITIVE_AUTOCOMPLETE.has(tok)) return true;
        }
        if (isSplitOTPInput(el)) return true;
        if (tag === 'input' || tag === 'textarea' || tag === 'select' || el.isContentEditable) {
          const bag = [
            safeAttr(el, 'name') || '',
            el.id || '',
            safeAttr(el, 'placeholder') || '',
            associatedLabelText(el)
          ].join(' ').toLowerCase();
          for (const kw of SENSITIVE_KEYWORDS) {
            if (bag.includes(kw)) return true;
          }
        }
        return false;
      }
      function computeRole(el) {
        const explicit = (safeAttr(el, 'role') || '').trim().toLowerCase();
        if (explicit) return explicit;
        const tag = (el.tagName || '').toLowerCase();
        if (tag === 'a' && safeHasAttr(el, 'href')) return 'link';
        if (tag === 'button') return 'button';
        if (tag === 'select') return 'combobox';
        if (tag === 'textarea') return 'textbox';
        if (tag === 'input') {
          const t = (el.type || 'text').toLowerCase();
          if (t === 'checkbox') return 'checkbox';
          if (t === 'radio') return 'radio';
          if (t === 'submit' || t === 'button' || t === 'reset') return 'button';
          if (t === 'file') return 'file_input';
          return 'textbox';
        }
        return tag;
      }
      function computeAccessibleName(el, sensitive) {
        const label = associatedLabelText(el);
        if (label) return label;
        const tag = (el.tagName || '').toLowerCase();
        if (tag === 'input' || tag === 'textarea' || tag === 'select') {
          const ph = cleanText(safeAttr(el, 'placeholder') || '');
          if (ph) return ph;
          const nm = cleanText(safeAttr(el, 'name') || '');
          if (nm) return nm;
          if (!sensitive && (el.type === 'submit' || el.type === 'button')) {
            return cleanText(el.value || '');
          }
          return '';
        }
        const vis = visibleTextOfElement(el);
        if (vis) return vis;
        return cleanText(safeAttr(el, 'title') || safeAttr(el, 'alt') || '');
      }
      function computeActionMetadata(el) {
        const tag = (el.tagName || '').toLowerCase();
        let href = null;
        if (tag === 'a' && safeHasAttr(el, 'href')) {
          href = cleanText(el.href || safeAttr(el, 'href') || '', 512) || null;
        }
        let formAction = null;
        const fa = safeAttr(el, 'formaction');
        if (fa) {
          formAction = cleanText(el.formAction || fa, 512) || null;
        } else if (el.form) {
          formAction = cleanText(el.form.action || safeAttr(el.form, 'action') || '', 512) || null;
        }
        let buttonType = null;
        if (tag === 'button') {
          buttonType = (safeAttr(el, 'type') || el.type || 'submit').toLowerCase();
        } else if (tag === 'input') {
          const t = (el.type || 'text').toLowerCase();
          if (t === 'submit' || t === 'button' || t === 'reset') buttonType = t;
        }
        return { href, formAction, buttonType };
      }
      function computeSiblingIndex(el) {
        if (!el.parentElement) return 0;
        let idx = 0;
        for (const child of el.parentElement.children) {
          if (child === el) return idx;
          if (child.tagName === el.tagName) idx++;
        }
        return idx;
      }
      function computeDomPath(el) {
        const parts = [];
        let cur = el;
        let depth = 0;
        while (cur && cur.nodeType === 1 && depth < 12) {
          const tag = cur.tagName.toLowerCase();
          const idx = computeSiblingIndex(cur);
          parts.push(tag + '[' + idx + ']');
          cur = cur.parentElement;
          depth++;
        }
        return parts.reverse().join('/');
      }
      function readElementSnapshotFields(el, pageOrigin) {
        const rect = topViewportRect(el);
        const occ = checkOcclusion(el);
        const sensitive = isSensitiveElement(el);
        const tag = (el.tagName || '').toLowerCase();
        const role = computeRole(el);
        const name = computeAccessibleName(el, sensitive);
        const inputType = tag === 'input' ? (el.type || 'text').toLowerCase() : null;
        const meta = computeActionMetadata(el);
        let frameOrigin = pageOrigin;
        try {
          frameOrigin = (el.ownerDocument && el.ownerDocument.defaultView && el.ownerDocument.defaultView.location.origin) || pageOrigin;
        } catch (_) {}
        return {
          origin: pageOrigin,
          frameOrigin: frameOrigin,
          role: role,
          tag: tag,
          name: name,
          inputType: inputType,
          href: meta.href,
          formAction: meta.formAction,
          buttonType: meta.buttonType,
          isSensitive: sensitive,
          rect: { x: rect.left, y: rect.top, width: rect.width, height: rect.height },
          siblingIndex: computeSiblingIndex(el),
          domPath: computeDomPath(el),
          occluded: occ.occluded,
          occludingTag: occ.occludingTag
        };
      }
      """
    }

    /// Generates the hardened snapshot script executed via `Runtime.evaluate`.
    static func snapshotScript(
      sessionToken: String,
      documentSequence: UInt64, snapshotGeneration: UInt64, maxNodes: Int = 400,
      includeCrossOriginFrames: Bool = false
    ) -> String {
      let clampedMax = max(1, min(maxNodes, 1_000))
      return """
        (() => {
          \(sharedHelpersJS(sessionToken: sessionToken))
          const pageOrigin = location.origin || 'null';
          const pageURL = location.href || '';
          const pageTitle = cleanText(document.title || '', 256);
          const interactiveSelector = [
            'a[href]', 'button', 'input', 'textarea', 'select', 'summary',
            '[role="button"]', '[role="link"]', '[role="textbox"]', '[role="checkbox"]',
            '[role="radio"]', '[role="menuitem"]', '[role="tab"]', '[role="combobox"]',
            '[contenteditable="true"]', '[tabindex]:not([tabindex="-1"])'
          ].join(',');
          const refMap = new _Map();
          const elements = [];
          let skippedCrossOriginFrames = 0;
          let skippedExtensionFrames = 0;

          function collectRoot(root, frameOrigin) {
            if (!root) return;
            const candidates = root.querySelectorAll ? root.querySelectorAll(interactiveSelector) : [];
            for (const el of candidates) {
              if (elements.length >= \(clampedMax)) break;
              if (!isElementVisible(el, false)) continue;
              const fields = readElementSnapshotFields(el, pageOrigin);
              if (fields.occluded) continue;
              let valuePreview = null;
              if (fields.tag === 'input' || fields.tag === 'textarea' || fields.tag === 'select') {
                if (fields.isSensitive) {
                  valuePreview = REDACTED;
                } else if (typeof el.value === 'string' && el.value.length > 0) {
                  valuePreview = cleanText(el.value, MAX_LABEL);
                }
              }
              const refId = '@e' + (elements.length + 1);
              refMap.set(refId, _WeakRef ? new _WeakRef(el) : el);
              elements.push({
                ref: refId,
                role: fields.role,
                tag: fields.tag,
                name: fields.name,
                inputType: fields.inputType,
                href: fields.href,
                formAction: fields.formAction,
                buttonType: fields.buttonType,
                isSensitive: fields.isSensitive,
                value: valuePreview,
                origin: pageOrigin,
                frameOrigin: frameOrigin,
                rect: fields.rect,
                siblingIndex: fields.siblingIndex,
                domPath: fields.domPath
              });
            }
            const allNodes = root.querySelectorAll ? root.querySelectorAll('*') : [];
            for (const node of allNodes) {
              if (elements.length >= \(clampedMax)) break;
              if (node.shadowRoot) {
                collectRoot(node.shadowRoot, frameOrigin);
              }
            }
          }

          function collectDocument(doc, frameOrigin) {
            if (!doc || !doc.body) return;
            collectRoot(doc.body, frameOrigin);
            const frames = _apply(_docQSA, doc, ['iframe']);
            for (const frame of frames) {
              const src = (safeAttr(frame, 'src') || '').trim().toLowerCase();
              if (src.startsWith('chrome-extension:') || src.startsWith('chrome:')) {
                skippedExtensionFrames++;
                continue;
              }
              try {
                const fWin = frame.contentWindow;
                const fDoc = frame.contentDocument;
                if (!fWin || !fDoc) continue;
                const fOrigin = fWin.location.origin || 'null';
                if (fOrigin.startsWith('chrome-extension:')) {
                  skippedExtensionFrames++;
                  continue;
                }
                const isSrcDoc = safeHasAttr(frame, 'srcdoc') && (fOrigin === pageOrigin || fOrigin === 'null');
                if (fOrigin !== pageOrigin && !isSrcDoc) {
                  if (!\(includeCrossOriginFrames ? "true" : "false")) {
                    skippedCrossOriginFrames++;
                    continue;
                  }
                }
                collectDocument(fDoc, isSrcDoc ? pageOrigin : fOrigin);
              } catch (_) {
                skippedCrossOriginFrames++;
              }
            }
          }

          collectDocument(document, pageOrigin);
          _defineProperty(globalThis, REF_SYMBOL, {
            value: _freeze({
              documentSequence: \(documentSequence),
              snapshotGeneration: \(snapshotGeneration),
              refs: refMap
            }),
            enumerable: false,
            configurable: true,
            writable: false
          });

          const textChunks = [];
          let textLength = 0;
          const MAX_TEXT = 16000;
          const walker = _apply(_createTreeWalker, document, [document.body || document.documentElement, NodeFilter.SHOW_TEXT]);
          let node;
          while ((node = walker.nextNode()) && textLength < MAX_TEXT) {
            const parent = node.parentElement;
            if (!parent) continue;
            const pTag = parent.tagName.toLowerCase();
            if (pTag === 'script' || pTag === 'style' || pTag === 'noscript' || pTag === 'template') continue;
            if (!isElementVisible(parent, true)) continue;
            if (checkOcclusion(parent).occluded) continue;
            if (isSensitiveElement(parent)) {
              textChunks.push(REDACTED);
              textLength += REDACTED.length + 1;
              continue;
            }
            const chunk = cleanText(node.nodeValue || '', 512);
            if (!chunk) continue;
            textChunks.push(chunk);
            textLength += chunk.length + 1;
          }

          return {
            url: pageURL,
            origin: pageOrigin,
            title: pageTitle,
            documentSequence: \(documentSequence),
            snapshotGeneration: \(snapshotGeneration),
            elements: elements,
            visibleText: textChunks.join('\\n').slice(0, MAX_TEXT),
            skippedCrossOriginFrames: skippedCrossOriginFrames,
            skippedExtensionFrames: skippedExtensionFrames
          };
        })()
        """
    }

    /// Probes a previously snapshotted `@eN` reference right before dispatching an interaction.
    static func probeRefScript(
      sessionToken: String, ref: String, expectedDocumentSequence: UInt64,
      expectedSnapshotGeneration: UInt64
    ) -> String {
      """
      (() => {
        \(sharedHelpersJS(sessionToken: sessionToken))
        const registry = globalThis[REF_SYMBOL];
        if (!registry
            || registry.documentSequence !== \(expectedDocumentSequence)
            || registry.snapshotGeneration !== \(expectedSnapshotGeneration)) {
          return { stale: true, connected: false };
        }
        const entry = registry.refs && registry.refs.get(\(jsLiteral(ref)));
        const el = entry ? (typeof entry.deref === 'function' ? entry.deref() : entry) : null;
        if (!el || !el.isConnected) {
          return { stale: false, connected: false };
        }
        const fields = readElementSnapshotFields(el, location.origin || 'null');
        return {
          stale: false,
          connected: true,
          origin: fields.origin,
          frameOrigin: fields.frameOrigin,
          role: fields.role,
          tag: fields.tag,
          name: fields.name,
          inputType: fields.inputType,
          href: fields.href,
          formAction: fields.formAction,
          buttonType: fields.buttonType,
          isSensitive: fields.isSensitive,
          rect: fields.rect,
          siblingIndex: fields.siblingIndex,
          domPath: fields.domPath,
          occluded: fields.occluded,
          occludingTag: fields.occludingTag
        };
      })()
      """
    }

    /// Resolves a verified `@eN` reference to a live DOM Element handle (used with
    /// `returnByValue: false` + `DOM.describeNode` to obtain `backendNodeId` for `upload`).
    static func resolveElementHandleScript(
      sessionToken: String, ref: String, expectedDocumentSequence: UInt64,
      expectedSnapshotGeneration: UInt64
    ) -> String {
      """
      (() => {
        const sym = Symbol.for('shaar.agent.refs.' + \(jsLiteral(sessionToken)));
        const registry = globalThis[sym];
        if (!registry
            || registry.documentSequence !== \(expectedDocumentSequence)
            || registry.snapshotGeneration !== \(expectedSnapshotGeneration)) {
          return null;
        }
        const entry = registry.refs && registry.refs.get(\(jsLiteral(ref)));
        const el = entry ? (typeof entry.deref === 'function' ? entry.deref() : entry) : null;
        return el && el.isConnected ? el : null;
      })()
      """
    }

    /// Checks whether the currently focused `document.activeElement` (descending through
    /// open shadow roots and same-origin iframes) is a sensitive field before untargeted `press`.
    static func probeActiveElementScript(sessionToken: String) -> String {
      """
      (() => {
        \(sharedHelpersJS(sessionToken: sessionToken))
        let active = document.activeElement;
        let guard = 0;
        while (active && guard < 10) {
          guard++;
          if (active.shadowRoot && active.shadowRoot.activeElement) {
            active = active.shadowRoot.activeElement;
            continue;
          }
          if ((active.tagName || '').toLowerCase() === 'iframe') {
            try {
              const innerDoc = active.contentDocument;
              if (!innerDoc) {
                return { isSensitive: true, tag: 'iframe', crossOrigin: true };
              }
              const inner = innerDoc.activeElement;
              if (inner) {
                active = inner;
                continue;
              }
            } catch (_) {
              return { isSensitive: true, tag: 'iframe', crossOrigin: true };
            }
          }
          break;
        }
        if (!active) return { isSensitive: false, tag: null, crossOrigin: false };
        return {
          isSensitive: isSensitiveElement(active),
          tag: (active.tagName || '').toLowerCase(),
          crossOrigin: false
        };
      })()
      """
    }

    /// Masks sensitive and autofilled fields (traversing open shadow roots, same-origin/`srcdoc`
    /// iframes, top-layer `<dialog>`/`[popover]`, `contenteditable`, `<select>`, and computed
    /// `-webkit-text-security`) AND unconditionally paints opaque `#808080` overlays over every
    /// cross-origin `<iframe>` bounding rect before `Page.captureScreenshot`.
    static func screenshotMaskApplyScript(sessionToken: String, maskID: String) -> String {
      """
      (() => {
        \(sharedHelpersJS(sessionToken: sessionToken))
        const maskId = \(jsLiteral(maskID));
        const maskRuleCSS = `
          input[type="password"],
          input[data-shaar-agent-masked="1"],
          textarea[data-shaar-agent-masked="1"],
          select[data-shaar-agent-masked="1"],
          [data-shaar-agent-masked="1"],
          input:-webkit-autofill,
          textarea:-webkit-autofill,
          select:-webkit-autofill {
            background-color: #808080 !important;
            background-image: none !important;
            color: transparent !important;
            -webkit-text-fill-color: transparent !important;
            caret-color: transparent !important;
            text-shadow: none !important;
            box-shadow: 0 0 0 1000px #808080 inset !important;
          }
        `;

        function injectStyle(targetRoot, doc) {
          if (!targetRoot) return;
          const styleEl = doc.createElement('style');
          styleEl.setAttribute('data-shaar-agent-mask', maskId);
          styleEl.textContent = maskRuleCSS;
          targetRoot.appendChild(styleEl);
        }

        const overlayHost = document.createElement('div');
        overlayHost.setAttribute('data-shaar-agent-mask-host', maskId);
        overlayHost.style.cssText = 'position:fixed;inset:0;width:100vw;height:100vh;margin:0;padding:0;border:0;background:transparent;pointer-events:none;z-index:2147483647;';
        (document.body || document.documentElement).appendChild(overlayHost);
        let overlayInTopLayer = false;
        if (typeof overlayHost.showPopover === 'function') {
          try {
            overlayHost.popover = 'manual';
            overlayHost.showPopover();
            overlayInTopLayer = true;
          } catch (_) {
            overlayInTopLayer = false;
          }
        }

        function paintOverlayRect(r) {
          if (!r || !_isFinite(r.width) || !_isFinite(r.height) || r.width <= 0 || r.height <= 0) return;
          const box = document.createElement('div');
          box.style.cssText = `position:fixed;left:${r.left}px;top:${r.top}px;width:${r.width}px;height:${r.height}px;background:#808080;pointer-events:none;`;
          overlayHost.appendChild(box);
        }

        let maskedCount = 0;
        let maskedCrossOriginFrames = 0;
        let hasCrossOriginFrames = false;
        let hasTopLayerSensitive = false;
        let hasUnverifiedTopLayerCrossOriginFrame = false;
        const seenFrames = new _Set();
        const pageOrigin = location.origin || 'null';

        function isInsideTopLayer(el) {
          let cur = el;
          let guard = 0;
          while (cur && guard < 16) {
            guard++;
            if (cur.closest && (cur.closest('dialog[open]') || cur.closest('[popover]'))) {
              return true;
            }
            cur = cur.getRootNode && cur.getRootNode().host;
          }
          return false;
        }

        function inspectIframe(frame) {
          if (!frame || seenFrames.has(frame)) return;
          seenFrames.add(frame);
          let accessible = false;
          try {
            const fWin = frame.contentWindow;
            const fDoc = frame.contentDocument;
            const fOrigin = fWin && fWin.location && fWin.location.origin;
            const isSrcDoc = safeHasAttr(frame, 'srcdoc');
            if (fDoc && (fOrigin === pageOrigin || (isSrcDoc && (!fOrigin || fOrigin === 'null' || fOrigin === pageOrigin)))) {
              accessible = true;
              scanDocument(fDoc);
            }
          } catch (_) {
            accessible = false;
          }
          if (!accessible) {
            hasCrossOriginFrames = true;
            if (isInsideTopLayer(frame) && !overlayInTopLayer) {
              hasUnverifiedTopLayerCrossOriginFrame = true;
            }
            paintOverlayRect(topViewportRect(frame));
            maskedCrossOriginFrames++;
          }
        }

        function scanRoot(root, doc) {
          if (!root) return;
          const allNodes = root.querySelectorAll ? root.querySelectorAll('*') : [];
          for (const el of allNodes) {
            const tag = (el.tagName || '').toLowerCase();
            if (tag === 'iframe') {
              inspectIframe(el);
              continue;
            }
            let isAutofilled = false;
            try { isAutofilled = _apply(_matches, el, [':-webkit-autofill']); } catch (_) {}
            let hasTextSecurity = false;
            try {
              const ts = (styleFor(el).getPropertyValue('-webkit-text-security') || '').trim().toLowerCase();
              hasTextSecurity = Boolean(ts && ts !== 'none');
            } catch (_) {}
            const isCandidate = tag === 'input' || tag === 'textarea' || tag === 'select'
              || el.isContentEditable || hasTextSecurity || isAutofilled;
            if (isCandidate && (isSensitiveElement(el) || isAutofilled || hasTextSecurity)) {
              el.setAttribute('data-shaar-agent-masked', '1');
              maskedCount++;
              paintOverlayRect(topViewportRect(el));
              if (isInsideTopLayer(el)) {
                hasTopLayerSensitive = true;
                const topParent = el.closest && (el.closest('dialog[open]') || el.closest('[popover]'));
                if (topParent) injectStyle(topParent, doc);
              }
            }
            if (el.shadowRoot) {
              injectStyle(el.shadowRoot, doc);
              scanRoot(el.shadowRoot, doc);
            }
          }
        }

        function scanDocument(doc) {
          if (!doc) return;
          injectStyle(doc.head || doc.documentElement, doc);
          scanRoot(doc.body || doc.documentElement, doc);
          const frames = _apply(_docQSA, doc, ['iframe']);
          for (const frame of frames) {
            inspectIframe(frame);
          }
        }

        scanDocument(document);
        const scrollHeight = _MathMax(document.documentElement.scrollHeight || 0, (document.body && document.body.scrollHeight) || 0);
        const viewportHeight = window.innerHeight || document.documentElement.clientHeight || 0;
        const fullPageVerified = !hasCrossOriginFrames && !hasTopLayerSensitive
          && !hasUnverifiedTopLayerCrossOriginFrame
          && (maskedCount === 0 || scrollHeight <= viewportHeight + 2);
        return {
          maskedCount: maskedCount,
          maskedCrossOriginFrames: maskedCrossOriginFrames,
          hasCrossOriginFrames: hasCrossOriginFrames,
          overlayInTopLayer: overlayInTopLayer,
          hasUnverifiedTopLayerCrossOriginFrame: hasUnverifiedTopLayerCrossOriginFrame,
          fullPageVerified: fullPageVerified,
          scrollHeight: scrollHeight,
          viewportHeight: viewportHeight
        };
      })()
      """
    }

    /// Removes temporary screenshot mask styles and overlay containers across documents & shadow roots.
    static func screenshotMaskRemoveScript(maskID: String) -> String {
      """
      (() => {
        const maskId = \(jsLiteral(maskID));
        function cleanRoot(root) {
          if (!root || !root.querySelectorAll) return;
          root.querySelectorAll('[data-shaar-agent-mask="' + maskId + '"]').forEach(n => n.remove());
          root.querySelectorAll('[data-shaar-agent-mask-host="' + maskId + '"]').forEach(n => n.remove());
          root.querySelectorAll('[data-shaar-agent-masked="1"]').forEach(n => n.removeAttribute('data-shaar-agent-masked'));
          root.querySelectorAll('*').forEach(el => {
            if (el.shadowRoot) cleanRoot(el.shadowRoot);
          });
        }
        function cleanDoc(doc) {
          if (!doc) return;
          cleanRoot(doc);
          doc.querySelectorAll('iframe').forEach(frame => {
            try { if (frame.contentDocument) cleanDoc(frame.contentDocument); } catch (_) {}
          });
        }
        cleanDoc(document);
        return true;
      })()
      """
    }

    /// Phase 1 guarded `dom_fallback` click script (ABI < 28) with atomic inline fingerprint check.
    static func domFallbackClickScript(
      sessionToken: String, ref: AgentSnapshotRef
    ) -> String {
      let fp = ref.fingerprint
      return """
        (() => {
          \(sharedHelpersJS(sessionToken: sessionToken))
          const registry = globalThis[REF_SYMBOL];
          if (!registry
              || registry.documentSequence !== \(ref.documentSequence)
              || registry.snapshotGeneration !== \(ref.snapshotGeneration)) {
            return { ok: false, error: 'stale_ref' };
          }
          const entry = registry.refs && registry.refs.get(\(jsLiteral(ref.ref)));
          const el = entry ? (typeof entry.deref === 'function' ? entry.deref() : entry) : null;
          if (!el || !el.isConnected) return { ok: false, error: 'stale_ref' };
          const live = readElementSnapshotFields(el, location.origin || 'null');
          if (live.isSensitive) return { ok: false, error: 'sensitive_field' };
          if (live.occluded) return { ok: false, error: 'occluded' };
          if (live.origin !== \(jsLiteral(fp.origin))
              || live.frameOrigin !== \(jsLiteral(fp.frameOrigin))
              || live.role !== \(jsLiteral(fp.role))
              || live.tag !== \(jsLiteral(fp.tag))
              || live.name !== \(jsLiteral(fp.name))
              || (live.href || null) !== \(fp.href.map(jsLiteral) ?? "null")
              || (live.formAction || null) !== \(fp.formAction.map(jsLiteral) ?? "null")
              || (live.buttonType || null) !== \(fp.buttonType.map(jsLiteral) ?? "null")
              || live.siblingIndex !== \(fp.siblingIndex)
              || live.domPath !== \(jsLiteral(fp.domPath))) {
            return { ok: false, error: 'mutated' };
          }
          const cx = live.rect.x + live.rect.width / 2;
          const cy = live.rect.y + live.rect.height / 2;
          if (typeof el.focus === 'function') el.focus({ preventScroll: true });
          for (const evtType of ['pointerdown', 'mousedown', 'pointerup', 'mouseup']) {
            el.dispatchEvent(new MouseEvent(evtType, { bubbles: true, cancelable: true, clientX: cx, clientY: cy, button: 0 }));
          }
          if (typeof el.click === 'function') {
            el.click();
          } else {
            el.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, clientX: cx, clientY: cy, button: 0 }));
          }
          return { ok: true, x: cx, y: cy };
        })()
        """
    }

    /// Phase 1 guarded `dom_fallback` fill script (ABI < 28) with atomic inline fingerprint & sensitivity check.
    static func domFallbackFillScript(
      sessionToken: String, ref: AgentSnapshotRef, value: String, submit: Bool
    ) -> String {
      let fp = ref.fingerprint
      return """
        (() => {
          \(sharedHelpersJS(sessionToken: sessionToken))
          const registry = globalThis[REF_SYMBOL];
          if (!registry
              || registry.documentSequence !== \(ref.documentSequence)
              || registry.snapshotGeneration !== \(ref.snapshotGeneration)) {
            return { ok: false, error: 'stale_ref' };
          }
          const entry = registry.refs && registry.refs.get(\(jsLiteral(ref.ref)));
          const el = entry ? (typeof entry.deref === 'function' ? entry.deref() : entry) : null;
          if (!el || !el.isConnected) return { ok: false, error: 'stale_ref' };
          const live = readElementSnapshotFields(el, location.origin || 'null');
          if (live.isSensitive) return { ok: false, error: 'sensitive_field' };
          if (live.occluded) return { ok: false, error: 'occluded' };
          if (live.origin !== \(jsLiteral(fp.origin))
              || live.frameOrigin !== \(jsLiteral(fp.frameOrigin))
              || live.role !== \(jsLiteral(fp.role))
              || live.tag !== \(jsLiteral(fp.tag))
              || live.name !== \(jsLiteral(fp.name))
              || live.siblingIndex !== \(fp.siblingIndex)
              || live.domPath !== \(jsLiteral(fp.domPath))) {
            return { ok: false, error: 'mutated' };
          }
          const nextValue = \(jsLiteral(value));
          if (typeof el.focus === 'function') el.focus({ preventScroll: true });
          const tag = live.tag;
          if (tag === 'input' || tag === 'textarea' || tag === 'select') {
            const proto = tag === 'textarea'
              ? HTMLTextAreaElement.prototype
              : (tag === 'select' ? HTMLSelectElement.prototype : HTMLInputElement.prototype);
            const desc = _getOwnPropertyDescriptor(proto, 'value');
            if (desc && desc.set) {
              _apply(desc.set, el, [nextValue]);
            } else {
              el.value = nextValue;
            }
            el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
            if (\(submit ? "true" : "false") && el.form) {
              if (typeof el.form.requestSubmit === 'function') {
                el.form.requestSubmit();
              } else {
                el.form.submit();
              }
            }
            return { ok: true, valueLength: nextValue.length };
          }
          if (el.isContentEditable) {
            el.textContent = nextValue;
            el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
            return { ok: true, valueLength: nextValue.length };
          }
          return { ok: false, error: 'not_editable' };
        })()
        """
    }

    /// Focuses a verified non-sensitive element before trusted `press(key:, ref:)`.
    static func focusVerifiedRefScript(
      sessionToken: String, ref: AgentSnapshotRef
    ) -> String {
      """
      (() => {
        \(sharedHelpersJS(sessionToken: sessionToken))
        const registry = globalThis[REF_SYMBOL];
        if (!registry
            || registry.documentSequence !== \(ref.documentSequence)
            || registry.snapshotGeneration !== \(ref.snapshotGeneration)) {
          return { ok: false, error: 'stale_ref' };
        }
        const entry = registry.refs && registry.refs.get(\(jsLiteral(ref.ref)));
        const el = entry ? (typeof entry.deref === 'function' ? entry.deref() : entry) : null;
        if (!el || !el.isConnected) return { ok: false, error: 'stale_ref' };
        if (isSensitiveElement(el)) return { ok: false, error: 'sensitive_field' };
        if (typeof el.focus === 'function') el.focus({ preventScroll: true });
        return { ok: true };
      })()
      """
    }

    /// Phase 1 guarded `dom_fallback` key press script (ABI < 28).
    static func domFallbackPressScript(
      sessionToken: String, ref: AgentSnapshotRef?, key: String
    ) -> String {
      let targetLookup: String
      if let ref {
        targetLookup = """
          const registry = globalThis[REF_SYMBOL];
          if (!registry
              || registry.documentSequence !== \(ref.documentSequence)
              || registry.snapshotGeneration !== \(ref.snapshotGeneration)) {
            return { ok: false, error: 'stale_ref' };
          }
          const entry = registry.refs && registry.refs.get(\(jsLiteral(ref.ref)));
          const target = entry ? (typeof entry.deref === 'function' ? entry.deref() : entry) : null;
          if (!target || !target.isConnected) return { ok: false, error: 'stale_ref' };
          if (isSensitiveElement(target)) return { ok: false, error: 'sensitive_field' };
          if (typeof target.focus === 'function') target.focus({ preventScroll: true });
          """
      } else {
        targetLookup = """
          const target = document.activeElement || document.body || document.documentElement;
          if (isSensitiveElement(target)) return { ok: false, error: 'sensitive_field' };
          """
      }
      return """
        (() => {
          \(sharedHelpersJS(sessionToken: sessionToken))
          \(targetLookup)
          const keyName = \(jsLiteral(key));
          const opts = { key: keyName, bubbles: true, cancelable: true };
          const downAllowed = target.dispatchEvent(new KeyboardEvent('keydown', opts));
          if (keyName === 'Enter' || keyName.length === 1) {
            target.dispatchEvent(new KeyboardEvent('keypress', opts));
          }
          target.dispatchEvent(new KeyboardEvent('keyup', opts));
          if (downAllowed && keyName === 'Enter' && target.form) {
            if (typeof target.form.requestSubmit === 'function') {
              target.form.requestSubmit();
            } else {
              target.form.submit();
            }
          }
          return { ok: true, key: keyName };
        })()
        """
    }

    /// Phase 1 guarded `dom_fallback` scroll script (ABI < 28).
    static func domFallbackScrollScript(
      sessionToken: String, ref: AgentSnapshotRef?, deltaX: Double, deltaY: Double
    ) -> String {
      let dx = deltaX.isFinite ? deltaX : 0
      let dy = deltaY.isFinite ? deltaY : 0
      if let ref {
        return """
          (() => {
            \(sharedHelpersJS(sessionToken: sessionToken))
            const registry = globalThis[REF_SYMBOL];
            if (!registry
                || registry.documentSequence !== \(ref.documentSequence)
                || registry.snapshotGeneration !== \(ref.snapshotGeneration)) {
              return { ok: false, error: 'stale_ref' };
            }
            const entry = registry.refs && registry.refs.get(\(jsLiteral(ref.ref)));
            const target = entry ? (typeof entry.deref === 'function' ? entry.deref() : entry) : null;
            if (!target || !target.isConnected) return { ok: false, error: 'stale_ref' };
            if (typeof target.scrollBy === 'function') {
              target.scrollBy({ left: \(dx), top: \(dy), behavior: 'instant' });
            }
            return { ok: true, scrollX: target.scrollLeft || 0, scrollY: target.scrollTop || 0 };
          })()
          """
      }
      return """
        (() => {
          window.scrollBy({ left: \(dx), top: \(dy), behavior: 'instant' });
          return { ok: true, scrollX: window.scrollX || 0, scrollY: window.scrollY || 0 };
        })()
        """
    }

    /// Evaluates wait conditions (`selector`, `text`, `urlContains`, `urlEquals`, `loadState`).
    static func waitConditionScript(
      sessionToken: String, selector: String? = nil, text: String? = nil, loadState: String? = nil
    ) -> String {
      """
      (() => {
        \(sharedHelpersJS(sessionToken: sessionToken))
        const sel = \(selector.map(jsLiteral) ?? "null");
        const needle = \(text.map(jsLiteral) ?? "null");
        const wantedLoad = \(loadState.map(jsLiteral) ?? "null");
        const ready = document.readyState || 'loading';
        if (wantedLoad) {
          if (wantedLoad === 'complete') return { matched: ready === 'complete', readyState: ready, url: location.href };
          if (wantedLoad === 'interactive') return { matched: ready === 'interactive' || ready === 'complete', readyState: ready, url: location.href };
          return { matched: true, readyState: ready, url: location.href };
        }
        if (sel) {
          const el = document.querySelector(sel);
          return { matched: Boolean(el && isElementVisible(el, false)), readyState: ready, url: location.href };
        }
        if (needle) {
          const walker = _apply(_createTreeWalker, document, [document.body || document.documentElement, NodeFilter.SHOW_TEXT]);
          let node;
          while ((node = walker.nextNode())) {
            const p = node.parentElement;
            if (!p || !isElementVisible(p, true) || isSensitiveElement(p)) continue;
            if ((node.nodeValue || '').includes(needle)) {
              return { matched: true, readyState: ready, url: location.href };
            }
          }
          return { matched: false, readyState: ready, url: location.href };
        }
        return { matched: false, readyState: ready, url: location.href };
      })()
      """
    }
  }
#endif
