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
      "pin code",
      "pincode",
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

    /// Returns `true` for control, format, zero-width, bidi, variation-selector, invisible filler,
    /// Plane-14 tag, or (optionally) Hebrew niqqud/cantillation scalars stripped during sanitization.
    static func isStrippedInvisibleScalar(
      _ scalar: Unicode.Scalar,
      stripHebrewMarks: Bool = true
    ) -> Bool {
      let v = scalar.value
      if v < 0x20 || v == 0x7F || (0x80...0x9F).contains(v) {
        return v != 0x09 && v != 0x0A && v != 0x0D
      }
      if stripHebrewMarks && (0x0591...0x05C7).contains(v) {
        return true
      }
      return v == 0x00AD
        || v == 0x034F
        || (0x17B4...0x17B5).contains(v)
        || (0x180B...0x180F).contains(v)
        || (0x200B...0x200F).contains(v)
        || (0x2028...0x202E).contains(v)
        || (0x2060...0x206F).contains(v)
        || (0xFE00...0xFE0F).contains(v)
        || (0xFFF9...0xFFFB).contains(v)
        || (0xE0000...0xE007F).contains(v)
        || (0xE0100...0xE01EF).contains(v)
        || v == 0x061C || v == 0x2800 || v == 0x3164 || v == 0xFFA0 || v == 0x115F
        || v == 0x1160 || v == 0xFEFF
    }

    /// Applies NFKC normalization, strips control characters, Soft Hyphen (`U+00AD`), CGJ
    /// (`U+034F`), Khmer/Mongolian invisible format scalars (`U+17B4..U+17B5`, `U+180B..U+180F`),
    /// line/paragraph separators (`U+2028`/`U+2029`), bidi overrides/isolates, Word Joiner
    /// (`U+2060`), zero-width characters (`U+200B..U+200F`, `U+FEFF`), Variation Selectors
    /// (`U+FE00..U+FE0F`, `U+E0100..U+E01EF`), interlinear annotations (`U+FFF9..U+FFFB`),
    /// invisible fillers (`U+2800`), Plane-14 Unicode Tags (`U+E0000..U+E007F`), and Hebrew
    /// niqqud/cantillation (`U+0591..U+05C7`), collapses whitespace, and caps at `maxLength` chars.
    static func sanitizeAccessibleLabel(_ raw: String, maxLength: Int = maxAriaLabelLength)
      -> String
    {
      let nfkc = raw.precomposedStringWithCompatibilityMapping
      let filteredScalars = nfkc.unicodeScalars.filter { !isStrippedInvisibleScalar($0) }
      let collapsed = String(String.UnicodeScalarView(filteredScalars))
        .components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
      guard collapsed.count > maxLength else { return collapsed }
      return String(collapsed.prefix(maxLength))
    }

    /// Mirrors the JavaScript sensitive-field classifier for deterministic Swift unit testing.
    static func isSensitiveFieldMetadata(
      type: String? = nil, role: String? = nil, autocomplete: String? = nil, name: String? = nil,
      id: String? = nil, label: String? = nil, placeholder: String? = nil, title: String? = nil,
      webkitTextSecurity: String? = nil, isSplitOTP: Bool = false, wasPassword: Bool = false
    ) -> Bool {
      if wasPassword || isSplitOTP { return true }
      let normalizedType = type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
      if normalizedType == "password" { return true }

      let textSecurity =
        webkitTextSecurity?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
      if !textSecurity.isEmpty && textSecurity != "none" { return true }

      if let autocomplete {
        let tokens = sanitizeAccessibleLabel(autocomplete, maxLength: 256).lowercased()
          .split(whereSeparator: { $0.isWhitespace })
          .map(String.init)
        for token in tokens {
          if token.hasPrefix("cc-") || sensitiveAutocompleteTokens.contains(token) {
            return true
          }
        }
      }

      let combined = sanitizeAccessibleLabel(
        [name, id, label, placeholder, title]
          .compactMap { $0 }
          .joined(separator: " "),
        maxLength: 1_024
      ).lowercased()
      guard !combined.isEmpty else { return false }
      if sensitiveKeywords.contains(where: { combined.contains($0) }) {
        return true
      }
      let tokens = combined.split { ch in
        !(ch.isASCII && (ch.isLetter || ch.isNumber))
      }
      return tokens.contains("pin")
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
      const _arrayPush = Array.prototype.push;
      const _strNormalize = String.prototype.normalize;
      function safePush(arr, item) {
        return _apply(_arrayPush, arr, [item]);
      }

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
        'password', 'passwd', 'passcode', 'passphrase', 'pin code', 'pincode', 'secret',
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
      const PIN_WORD_RE = /(?:^|[^a-z0-9])pin(?:$|[^a-z0-9])/;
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
        let normalized = String(raw);
        try {
          if (typeof _strNormalize === 'function') {
            normalized = _apply(_strNormalize, normalized, ['NFKC']);
          }
        } catch (_) {}
        const stripped = normalized
          .replace(/[\\u0000-\\u0008\\u000B\\u000C\\u000E-\\u001F\\u007F-\\u009F\\u00AD\\u034F\\u0591-\\u05C7\\u061C\\u115F\\u1160\\u17B4-\\u17B5\\u180B-\\u180F\\u200B-\\u200F\\u2028-\\u202E\\u2060-\\u206F\\u2800\\u3164\\uFE00-\\uFE0F\\uFEFF\\uFFA0\\uFFF9-\\uFFFB\\u{E0000}-\\u{E007F}\\u{E0100}-\\u{E01EF}]/gu, '')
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
          safePush(out, node);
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
        if (isInsideSensitiveSubtree(el)) return '';
        const doc = el.ownerDocument || document;
        const walker = _apply(_createTreeWalker, doc, [el, NodeFilter.SHOW_TEXT]);
        const parts = [];
        let node;
        while ((node = walker.nextNode())) {
          const parent = node.parentElement;
          if (!parent || !isElementVisible(parent, true)) continue;
          if (isInsideSensitiveSubtree(parent)) continue;
          const chunk = cleanText(node.nodeValue || '', MAX_LABEL);
          if (chunk) safePush(parts, chunk);
        }
        return cleanText(parts.join(' '), MAX_LABEL);
      }
      function rawLabelTextOfNode(node) {
        if (!node) return '';
        if (node.nodeType === 3) return cleanText(node.nodeValue || '', MAX_LABEL);
        if (node.nodeType !== 1) return '';
        const doc = node.ownerDocument || document;
        const walker = _apply(_createTreeWalker, doc, [node, NodeFilter.SHOW_TEXT]);
        const parts = [];
        let cur;
        while ((cur = walker.nextNode())) {
          const p = cur.parentElement;
          if (!p) continue;
          const pTag = (p.tagName || '').toLowerCase();
          if (pTag === 'script' || pTag === 'style' || pTag === 'noscript' || pTag === 'template') continue;
          if (isEditableContentElement(p) || pTag === 'textarea' || pTag === 'select') continue;
          const chunk = cleanText(cur.nodeValue || '', MAX_LABEL);
          if (chunk) safePush(parts, chunk);
        }
        const joined = cleanText(parts.join(' '), MAX_LABEL);
        if (joined) return joined;
        return cleanText(safeAttr(node, 'aria-label') || '', MAX_LABEL);
      }
      function associatedLabelText(el) {
        const parts = [];
        const ariaLabel = safeAttr(el, 'aria-label');
        if (ariaLabel) safePush(parts, ariaLabel);
        const labelledBy = safeAttr(el, 'aria-labelledby');
        if (labelledBy) {
          const root = el.getRootNode && el.getRootNode();
          const doc = el.ownerDocument || document;
          for (const id of labelledBy.split(/\\s+/)) {
            if (!id) continue;
            const node = (root && root.getElementById ? root.getElementById(id) : null) || doc.getElementById(id);
            if (node) {
              const txt = rawLabelTextOfNode(node);
              if (txt) safePush(parts, txt);
            }
          }
        }
        if (el.labels && el.labels.length) {
          for (const lbl of _arrayFrom(el.labels)) {
            if (lbl) {
              const txt = rawLabelTextOfNode(lbl);
              if (txt) safePush(parts, txt);
            }
          }
        }
        return cleanText(parts.join(' '));
      }
      function composedParent(el) {
        if (!el) return null;
        if (el.assignedSlot) return el.assignedSlot;
        if (el.parentElement) return el.parentElement;
        const root = el.getRootNode && el.getRootNode();
        return (root && root.host) || null;
      }
      function ancestorEditableLabels(el) {
        const parts = [];
        let cur = composedParent(el);
        let guard = 0;
        const visited = new _Set();
        while (cur && cur.nodeType === 1 && guard < 8) {
          if (visited.has(cur)) break;
          visited.add(cur);
          guard++;
          const ancTag = (cur.tagName || '').toLowerCase();
          if (ancTag === 'body' || ancTag === 'html' || ancTag === 'main' || ancTag === 'nav' || ancTag === 'article') {
            break;
          }
          const ancAriaLabel = safeAttr(cur, 'aria-label');
          if (ancAriaLabel) safePush(parts, ancAriaLabel);
          const ancLabelledBy = safeAttr(cur, 'aria-labelledby');
          if (ancLabelledBy) {
            const root = cur.getRootNode && cur.getRootNode();
            const doc = cur.ownerDocument || document;
            for (const id of ancLabelledBy.split(/\\s+/)) {
              if (!id) continue;
              const node = (root && root.getElementById ? root.getElementById(id) : null) || doc.getElementById(id);
              if (node) {
                const txt = rawLabelTextOfNode(node);
                if (txt) safePush(parts, txt);
              }
            }
          }
          cur = composedParent(cur);
        }
        return parts.join(' ');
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
      function isEditableContentElement(el) {
        if (!el || el.nodeType !== 1) return false;
        if (el.isContentEditable) return true;
        if (!safeHasAttr(el, 'contenteditable')) return false;
        const val = (safeAttr(el, 'contenteditable') || '').trim().toLowerCase();
        return val === '' || val === 'true' || val === 'plaintext-only';
      }
      const sensitiveChecking = new _Set();
      function isSensitiveElement(el) {
        if (!el || el.nodeType !== 1) return false;
        if (sensitiveChecking.has(el)) return false;
        sensitiveChecking.add(el);
        try {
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
          const ac = cleanText(safeAttr(el, 'autocomplete') || '', 256).toLowerCase().split(/\\s+/).filter(Boolean);
          for (const tok of ac) {
            if (tok.startsWith('cc-') || SENSITIVE_AUTOCOMPLETE.has(tok)) return true;
          }
          if (isSplitOTPInput(el)) return true;
          const explicitRole = (safeAttr(el, 'role') || '').trim().toLowerCase();
          const isEditableRole = explicitRole === 'textbox' || explicitRole === 'spinbutton';
          if (tag === 'input' || tag === 'textarea' || tag === 'select' || isEditableContentElement(el) || isEditableRole) {
            const bag = cleanText([
              safeAttr(el, 'name') || '',
              safeAttr(el, 'id') || (typeof el.id === 'string' ? el.id : ''),
              safeAttr(el, 'placeholder') || '',
              safeAttr(el, 'title') || '',
              associatedLabelText(el),
              ancestorEditableLabels(el)
            ].join(' '), 1024).toLowerCase();
            for (const kw of SENSITIVE_KEYWORDS) {
              if (bag.includes(kw)) return true;
            }
            if (PIN_WORD_RE.test(bag)) return true;
          }
          return false;
        } finally {
          sensitiveChecking.delete(el);
        }
      }
      function isInsideSensitiveSubtree(el) {
        let cur = el;
        let guard = 0;
        const visited = new _Set();
        while (cur && cur.nodeType === 1 && guard < 64) {
          if (visited.has(cur)) break;
          visited.add(cur);
          guard++;
          if (isSensitiveElement(cur)) return true;
          cur = composedParent(cur);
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
      function resolveOwningForm(el) {
        if (!el || el.nodeType !== 1) return null;
        if (el.form) return el.form;
        const formAttr = safeAttr(el, 'form');
        if (formAttr) {
          const root = (el.getRootNode && el.getRootNode()) || el.ownerDocument || document;
          const doc = el.ownerDocument || document;
          const byId = (root && root.getElementById ? root.getElementById(formAttr) : null)
            || (doc && doc.getElementById ? doc.getElementById(formAttr) : null);
          if (byId && (byId.tagName || '').toLowerCase() === 'form') return byId;
        }
        return (el.closest && el.closest('form')) || null;
      }
      function isSubmitButtonElement(node) {
        if (!node || node.nodeType !== 1) return false;
        const t = (node.tagName || '').toLowerCase();
        if (t === 'button') {
          const rawType = safeAttr(node, 'type');
          if (rawType === null) return true;
          const lowered = rawType.trim().toLowerCase();
          return lowered !== 'button' && lowered !== 'reset';
        }
        if (t === 'input') {
          const rawType = (safeAttr(node, 'type') || node.type || '').trim().toLowerCase();
          return rawType === 'submit' || rawType === 'image';
        }
        return false;
      }
      function collectFormControls(form) {
        if (!form) return [];
        const seen = new _Set();
        const out = [];
        function addNode(n) {
          if (!n || n.nodeType !== 1 || seen.has(n)) return;
          seen.add(n);
          safePush(out, n);
        }
        const descendantSelector = 'input, textarea, select, button, [contenteditable], [role="textbox"]';
        for (const n of _apply(_elQSA, form, [descendantSelector])) {
          if (n.form && n.form !== form) continue;
          addNode(n);
        }
        if (form.elements && form.elements.length) {
          for (const n of _arrayFrom(form.elements)) {
            addNode(n);
          }
        }
        const formId = safeAttr(form, 'id') || form.id || '';
        if (formId) {
          const root = (form.getRootNode && form.getRootNode()) || form.ownerDocument || document;
          const externalCandidates = root && root.querySelectorAll ? root.querySelectorAll('[form]') : [];
          for (const n of externalCandidates) {
            if (safeAttr(n, 'form') === formId || n.form === form) {
              addNode(n);
            }
          }
        }
        return out;
      }
      function findDefaultSubmitButton(form) {
        if (!form) return null;
        const formId = safeAttr(form, 'id') || form.id || '';
        const root = (form.getRootNode && form.getRootNode()) || form.ownerDocument || document;
        const searchRoot = formId ? root : form;
        if (!searchRoot || !searchRoot.querySelectorAll) return null;
        const candidates = searchRoot.querySelectorAll(
          'button[type="submit"], button:not([type]), input[type="submit"], input[type="image"], button'
        );
        for (const btn of candidates) {
          if (isSubmitButtonElement(btn) && resolveOwningForm(btn) === form) {
            return btn;
          }
        }
        return null;
      }
      function resolveActionURLValue(rawAttr, propValue) {
        if (rawAttr !== null) {
          const trimmed = String(rawAttr).trim();
          try {
            return cleanText(new URL(trimmed, location.href).href, 512) || null;
          } catch (_) {
            return cleanText(trimmed, 512) || null;
          }
        }
        if (typeof propValue === 'string' && propValue) {
          return cleanText(propValue, 512) || null;
        }
        return null;
      }
      function computeActionMetadata(el) {
        const tag = (el.tagName || '').toLowerCase();
        let href = null;
        if (tag === 'a' && safeHasAttr(el, 'href')) {
          href = cleanText(el.href || safeAttr(el, 'href') || '', 512) || null;
        }
        const owningForm = resolveOwningForm(el);
        let formAction = null;
        if (safeHasAttr(el, 'formaction')) {
          formAction = resolveActionURLValue(safeAttr(el, 'formaction'), el.formAction);
        } else if (owningForm) {
          // Read the content attribute BEFORE property access so `<input name="action">` cannot DOM-clobber `owningForm.action`.
          const ownActionAttr = safeAttr(owningForm, 'action');
          formAction = resolveActionURLValue(ownActionAttr, owningForm.action);
        }
        let buttonType = null;
        if (tag === 'button') {
          buttonType = (safeAttr(el, 'type') || el.type || 'submit').toLowerCase();
        } else if (tag === 'input') {
          const t = (el.type || 'text').toLowerCase();
          if (t === 'submit' || t === 'button' || t === 'reset' || t === 'image') buttonType = t;
        }
        return { href, formAction, buttonType };
      }
      function isRedDestructiveColor(colorStr) {
        if (!colorStr) return false;
        const m = String(colorStr).trim().toLowerCase().match(/^rgba?\\(([^)]+)\\)$/);
        if (!m) return false;
        const parts = m[1].split(/[,/\\s]+/).filter(Boolean);
        if (parts.length < 3) return false;
        const r = _parseFloat(parts[0]);
        const g = _parseFloat(parts[1]);
        const b = _parseFloat(parts[2]);
        const a = parts.length >= 4 ? (parts[3].endsWith('%') ? _parseFloat(parts[3]) / 100 : _parseFloat(parts[3])) : 1;
        return _isFinite(r) && _isFinite(g) && _isFinite(b) && _isFinite(a)
          && a >= 0.7 && r >= 180 && g <= 80 && b <= 80;
      }
      function computeFormContextMetadata(el, tag, role, name, inputType, meta, pageOrigin) {
        const form = resolveOwningForm(el);
        const searchLandmark = el.closest && el.closest('[role="search"], search');
        const formMethodRaw = safeAttr(el, 'formmethod')
          || (form ? (safeAttr(form, 'method') || (typeof form.method === 'string' ? form.method : '')) : '');
        let formMethod = formMethodRaw ? cleanText(formMethodRaw, 16).toLowerCase() : null;
        let effectiveFormAction = meta.formAction;
        let hasDefaultSubmitOverride = false;
        const defaultSubmitBtn = findDefaultSubmitButton(form);
        if (defaultSubmitBtn && !isSubmitButtonElement(el)) {
          const defaultMethodAttr = safeAttr(defaultSubmitBtn, 'formmethod');
          if (defaultMethodAttr !== null && defaultMethodAttr.trim() !== '') {
            const defaultMethod = cleanText(defaultMethodAttr, 16).toLowerCase();
            if (defaultMethod) {
              hasDefaultSubmitOverride = true;
              if (defaultMethod !== 'get') {
                formMethod = defaultMethod;
              }
            }
          }
          if (safeHasAttr(defaultSubmitBtn, 'formaction')) {
            const defaultActionAttr = safeAttr(defaultSubmitBtn, 'formaction');
            effectiveFormAction = resolveActionURLValue(defaultActionAttr, defaultSubmitBtn.formAction) || effectiveFormAction;
            hasDefaultSubmitOverride = true;
          }
        } else if (isSubmitButtonElement(el)) {
          const ownMethodAttr = safeAttr(el, 'formmethod');
          if (ownMethodAttr !== null && ownMethodAttr.trim() !== '') {
            const ownMethod = cleanText(ownMethodAttr, 16).toLowerCase();
            if (ownMethod && ownMethod !== 'get') {
              formMethod = ownMethod;
              hasDefaultSubmitOverride = true;
            }
          }
          if (safeHasAttr(el, 'formaction')) {
            hasDefaultSubmitOverride = true;
          }
        }
        const formRoleRaw = (form && safeAttr(form, 'role')) || (searchLandmark ? 'search' : '');
        const formRole = formRoleRaw ? cleanText(formRoleRaw, 32).toLowerCase() : null;
        const autocomplete = cleanText(safeAttr(el, 'autocomplete') || '', 64).toLowerCase() || null;

        let hasFileInputInForm = false;
        let hasCredentialFieldInForm = false;
        let hasMultilineComposer = tag === 'textarea' || isEditableContentElement(el)
          || (role === 'textbox' && safeAttr(el, 'aria-multiline') === 'true');
        let hasNonSearchInputsInForm = false;

        if (form) {
          const controls = collectFormControls(form);
          let searchLikeInputs = 0;
          for (const ctrl of controls) {
            const cTag = (ctrl.tagName || '').toLowerCase();
            const cType = cTag === 'input' ? (safeAttr(ctrl, 'type') || ctrl.type || 'text').toLowerCase() : '';
            const cRole = (safeAttr(ctrl, 'role') || '').trim().toLowerCase();
            const cEditable = isEditableContentElement(ctrl);
            if (cTag === 'button') {
              continue;
            }
            if (cTag === 'input' && cType === 'file') {
              hasFileInputInForm = true;
            }
            if (isSensitiveElement(ctrl)) {
              hasCredentialFieldInForm = true;
            }
            if (cTag === 'textarea' || cEditable
                || (cRole === 'textbox' && safeAttr(ctrl, 'aria-multiline') === 'true')) {
              hasMultilineComposer = true;
            }
            if (cTag === 'input' && (cType === 'hidden' || cType === 'submit' || cType === 'button' || cType === 'reset' || cType === 'image')) {
              continue;
            }
            if (cTag === 'textarea' || cTag === 'select' || cEditable || cRole === 'textbox') {
              hasNonSearchInputsInForm = true;
              continue;
            }
            if (cTag === 'input') {
              const cHint = cleanText([
                safeAttr(ctrl, 'name') || '',
                ctrl.id || '',
                safeAttr(ctrl, 'placeholder') || '',
                safeAttr(ctrl, 'aria-label') || ''
              ].join(' '), 256).toLowerCase();
              const isSearchCtrl = cType === 'search' || cRole === 'searchbox'
                || (cType === 'text' && (formRole === 'search' || Boolean(searchLandmark)
                    || /(?:^|[^a-z0-9])(q|query|search|find|filter|lookup)(?:$|[^a-z0-9])/.test(cHint)));
              if (isSearchCtrl) {
                searchLikeInputs++;
                if (searchLikeInputs > 1) hasNonSearchInputsInForm = true;
              } else {
                hasNonSearchInputsInForm = true;
              }
            }
          }
        }

        const isInAlertDialog = Boolean(
          el.closest && el.closest('[role="alertdialog"], dialog[open], [role="dialog"][aria-modal="true"]')
        );

        let isDestructiveStyled = false;
        const cls = (typeof el.className === 'string' ? el.className : (safeAttr(el, 'class') || '')).toLowerCase();
        const variant = [
          safeAttr(el, 'data-variant') || '',
          safeAttr(el, 'data-intent') || '',
          safeAttr(el, 'data-tone') || ''
        ].join(' ').toLowerCase();
        if (/(?:^|[^a-z0-9])(danger|destructive|btn-danger|is-danger|error-button)(?:$|[^a-z0-9])/.test(cls + ' ' + variant)) {
          isDestructiveStyled = true;
        } else if (tag === 'button' || role === 'button') {
          try {
            if (isRedDestructiveColor(styleFor(el).backgroundColor)) {
              isDestructiveStyled = true;
            }
          } catch (_) {}
        }

        let actionSameOrigin = true;
        if (effectiveFormAction) {
          try {
            const resolvedAction = new URL(effectiveFormAction, location.href);
            actionSameOrigin = resolvedAction.origin === pageOrigin;
          } catch (_) {
            actionSameOrigin = false;
          }
        }
        const selfSearchHint = cleanText([
          safeAttr(el, 'name') || '',
          el.id || '',
          safeAttr(el, 'placeholder') || '',
          name || ''
        ].join(' '), 256).toLowerCase();
        const hasSearchSignal = formRole === 'search'
          || role === 'searchbox'
          || inputType === 'search'
          || Boolean(searchLandmark)
          || /(?:^|[^a-z0-9])(search|find|filter|query|lookup)(?:$|[^a-z0-9])/.test(selfSearchHint);
        const isSameOriginSearchForm = Boolean(
          hasSearchSignal
          && actionSameOrigin
          && !hasDefaultSubmitOverride
          && (!formMethod || formMethod === 'get')
          && !hasNonSearchInputsInForm
          && !hasFileInputInForm
          && !hasCredentialFieldInForm
          && !hasMultilineComposer
          && !isInAlertDialog
          && !isDestructiveStyled
          && !meta.href
        );

        return {
          autocomplete,
          formAction: effectiveFormAction,
          formMethod,
          formRole,
          hasFileInputInForm,
          hasCredentialFieldInForm,
          hasMultilineComposer,
          isInAlertDialog,
          isDestructiveStyled,
          hasNonSearchInputsInForm,
          isSameOriginSearchForm
        };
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
          safePush(parts, tag + '[' + idx + ']');
          cur = cur.parentElement;
          depth++;
        }
        return parts.reverse().join('/');
      }
      function readElementSnapshotFields(el, pageOrigin) {
        const rect = topViewportRect(el);
        const occ = checkOcclusion(el);
        const sensitive = isInsideSensitiveSubtree(el);
        const tag = (el.tagName || '').toLowerCase();
        const role = computeRole(el);
        const name = computeAccessibleName(el, sensitive);
        const inputType = tag === 'input' ? (el.type || 'text').toLowerCase() : null;
        const meta = computeActionMetadata(el);
        const formCtx = computeFormContextMetadata(el, tag, role, name, inputType, meta, pageOrigin);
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
          autocomplete: formCtx.autocomplete,
          href: meta.href,
          formAction: formCtx.formAction,
          formMethod: formCtx.formMethod,
          formRole: formCtx.formRole,
          buttonType: meta.buttonType,
          hasFileInputInForm: formCtx.hasFileInputInForm,
          hasCredentialFieldInForm: formCtx.hasCredentialFieldInForm,
          hasMultilineComposer: formCtx.hasMultilineComposer,
          isInAlertDialog: formCtx.isInAlertDialog,
          isDestructiveStyled: formCtx.isDestructiveStyled,
          hasNonSearchInputsInForm: formCtx.hasNonSearchInputsInForm,
          isSameOriginSearchForm: formCtx.isSameOriginSearchForm,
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
            '[contenteditable]:not([contenteditable="false"])', '[tabindex]:not([tabindex="-1"])'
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
              } else if (fields.isSensitive && (fields.role === 'textbox' || fields.role === 'spinbutton' || isEditableContentElement(el))) {
                valuePreview = REDACTED;
              }
              const refId = '@e' + (elements.length + 1);
              refMap.set(refId, _WeakRef ? new _WeakRef(el) : el);
              safePush(elements, {
                ref: refId,
                role: fields.role,
                tag: fields.tag,
                name: fields.name,
                inputType: fields.inputType,
                autocomplete: fields.autocomplete,
                href: fields.href,
                formAction: fields.formAction,
                formMethod: fields.formMethod,
                formRole: fields.formRole,
                buttonType: fields.buttonType,
                hasFileInputInForm: fields.hasFileInputInForm,
                hasCredentialFieldInForm: fields.hasCredentialFieldInForm,
                hasMultilineComposer: fields.hasMultilineComposer,
                isInAlertDialog: fields.isInAlertDialog,
                isDestructiveStyled: fields.isDestructiveStyled,
                hasNonSearchInputsInForm: fields.hasNonSearchInputsInForm,
                isSameOriginSearchForm: fields.isSameOriginSearchForm,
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
            if (isInsideSensitiveSubtree(parent)) {
              safePush(textChunks, REDACTED);
              textLength += REDACTED.length + 1;
              continue;
            }
            const chunk = cleanText(node.nodeValue || '', 512);
            if (!chunk) continue;
            safePush(textChunks, chunk);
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
          autocomplete: fields.autocomplete,
          href: fields.href,
          formAction: fields.formAction,
          formMethod: fields.formMethod,
          formRole: fields.formRole,
          buttonType: fields.buttonType,
          hasFileInputInForm: fields.hasFileInputInForm,
          hasCredentialFieldInForm: fields.hasCredentialFieldInForm,
          hasMultilineComposer: fields.hasMultilineComposer,
          isInAlertDialog: fields.isInAlertDialog,
          isDestructiveStyled: fields.isDestructiveStyled,
          hasNonSearchInputsInForm: fields.hasNonSearchInputsInForm,
          isSameOriginSearchForm: fields.isSameOriginSearchForm,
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
          isSensitive: isInsideSensitiveSubtree(active),
          tag: (active.tagName || '').toLowerCase(),
          crossOrigin: false
        };
      })()
      """
    }

    /// Masks sensitive and autofilled fields (traversing open shadow roots, same-origin/`srcdoc`
    /// iframes, top-layer `<dialog>`/`[popover]`, `contenteditable`, `<select>`, `<div role="textbox">`,
    /// and computed `-webkit-text-security`) AND unconditionally paints opaque `#808080` overlays
    /// over every cross-origin `<iframe>` bounding rect before `Page.captureScreenshot`.
    static func screenshotMaskApplyScript(sessionToken: String, maskID: String) -> String {
      let safeMaskSuffix = sanitizeMaskAttributeSuffix(maskID)
      let maskedAttr = "data-shaar-agent-mask-\(safeMaskSuffix)"
      return """
        (() => {
          \(sharedHelpersJS(sessionToken: sessionToken))
          const maskId = \(jsLiteral(maskID));
          const maskedAttr = \(jsLiteral(maskedAttr));
          const maskRuleCSS = `
            input[type="password"],
            input[${maskedAttr}="1"],
            textarea[${maskedAttr}="1"],
            select[${maskedAttr}="1"],
            [${maskedAttr}="1"],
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
              const explicitRole = (safeAttr(el, 'role') || '').trim().toLowerCase();
              const isCandidate = tag === 'input' || tag === 'textarea' || tag === 'select'
                || isEditableContentElement(el) || explicitRole === 'textbox' || explicitRole === 'spinbutton'
                || hasTextSecurity || isAutofilled;
              if (isCandidate && (isSensitiveElement(el) || isAutofilled || hasTextSecurity)) {
                el.setAttribute(maskedAttr, '1');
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
          const _setTimeout = typeof window.setTimeout === 'function' ? window.setTimeout.bind(window) : null;
          const _removeAttribute = Element.prototype.removeAttribute;
          function selfCleanMaskRoot(root) {
            if (!root || !root.querySelectorAll) return;
            root.querySelectorAll('[data-shaar-agent-mask="' + maskId + '"]').forEach(n => n.remove());
            root.querySelectorAll('[data-shaar-agent-mask-host="' + maskId + '"]').forEach(n => n.remove());
            root.querySelectorAll('[' + maskedAttr + '="1"]').forEach(n => {
              try { _apply(_removeAttribute, n, [maskedAttr]); } catch (_) {}
            });
            root.querySelectorAll('*').forEach(el => {
              if (el.shadowRoot) selfCleanMaskRoot(el.shadowRoot);
            });
          }
          function selfCleanMaskDoc(doc) {
            if (!doc) return;
            selfCleanMaskRoot(doc);
            doc.querySelectorAll('iframe').forEach(frame => {
              try { if (frame.contentDocument) selfCleanMaskDoc(frame.contentDocument); } catch (_) {}
            });
          }
          if (_setTimeout) {
            try { _setTimeout(() => { try { selfCleanMaskDoc(document); } catch (_) {} }, 30000); } catch (_) {}
          }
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

    /// Removes temporary screenshot mask styles and overlay containers across documents & shadow
    /// roots scoped strictly to `maskID` (`data-shaar-agent-mask-<maskID>`).
    static func screenshotMaskRemoveScript(maskID: String) -> String {
      let safeMaskSuffix = sanitizeMaskAttributeSuffix(maskID)
      let maskedAttr = "data-shaar-agent-mask-\(safeMaskSuffix)"
      return """
        (() => {
          const maskId = \(jsLiteral(maskID));
          const maskedAttr = \(jsLiteral(maskedAttr));
          function cleanRoot(root) {
            if (!root || !root.querySelectorAll) return;
            root.querySelectorAll('[data-shaar-agent-mask="' + maskId + '"]').forEach(n => n.remove());
            root.querySelectorAll('[data-shaar-agent-mask-host="' + maskId + '"]').forEach(n => n.remove());
            root.querySelectorAll('[' + maskedAttr + '="1"]').forEach(n => n.removeAttribute(maskedAttr));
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

    private static func sanitizeMaskAttributeSuffix(_ maskID: String) -> String {
      let filtered = maskID.lowercased().unicodeScalars.filter { scalar in
        (scalar.value >= 0x30 && scalar.value <= 0x39)
          || (scalar.value >= 0x61 && scalar.value <= 0x7A)
          || scalar.value == 0x2D
      }
      let result = String(String.UnicodeScalarView(filtered.prefix(64)))
      return result.isEmpty ? "default" : result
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
              || (live.inputType || null) !== \(fp.inputType.map(jsLiteral) ?? "null")
              || (live.href || null) !== \(fp.href.map(jsLiteral) ?? "null")
              || (live.formAction || null) !== \(fp.formAction.map(jsLiteral) ?? "null")
              || (live.buttonType || null) !== \(fp.buttonType.map(jsLiteral) ?? "null")
              || live.siblingIndex !== \(fp.siblingIndex)
              || live.domPath !== \(jsLiteral(fp.domPath))) {
            return { ok: false, error: 'mutated' };
          }
          if ((live.autocomplete || null) !== \(fp.autocomplete.map(jsLiteral) ?? "null")
              || (live.formMethod || null) !== \(fp.formMethod.map(jsLiteral) ?? "null")
              || (live.formRole || null) !== \(fp.formRole.map(jsLiteral) ?? "null")
              || Boolean(live.hasFileInputInForm) !== \(fp.hasFileInputInForm ? "true" : "false")
              || Boolean(live.hasCredentialFieldInForm) !== \(fp.hasCredentialFieldInForm ? "true" : "false")
              || Boolean(live.hasMultilineComposer) !== \(fp.hasMultilineComposer ? "true" : "false")
              || Boolean(live.isInAlertDialog) !== \(fp.isInAlertDialog ? "true" : "false")
              || Boolean(live.isDestructiveStyled) !== \(fp.isDestructiveStyled ? "true" : "false")
              || Boolean(live.hasNonSearchInputsInForm) !== \(fp.hasNonSearchInputsInForm ? "true" : "false")
              || Boolean(live.isSameOriginSearchForm) !== \(fp.isSameOriginSearchForm ? "true" : "false")) {
            return { ok: false, error: 'stale_ref' };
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
              || (live.inputType || null) !== \(fp.inputType.map(jsLiteral) ?? "null")
              || (live.href || null) !== \(fp.href.map(jsLiteral) ?? "null")
              || (live.buttonType || null) !== \(fp.buttonType.map(jsLiteral) ?? "null")
              || live.siblingIndex !== \(fp.siblingIndex)
              || live.domPath !== \(jsLiteral(fp.domPath))) {
            return { ok: false, error: 'mutated' };
          }
          if ((live.autocomplete || null) !== \(fp.autocomplete.map(jsLiteral) ?? "null")
              || (live.formAction || null) !== \(fp.formAction.map(jsLiteral) ?? "null")
              || (live.formMethod || null) !== \(fp.formMethod.map(jsLiteral) ?? "null")
              || (live.formRole || null) !== \(fp.formRole.map(jsLiteral) ?? "null")
              || Boolean(live.hasFileInputInForm) !== \(fp.hasFileInputInForm ? "true" : "false")
              || Boolean(live.hasCredentialFieldInForm) !== \(fp.hasCredentialFieldInForm ? "true" : "false")
              || Boolean(live.hasMultilineComposer) !== \(fp.hasMultilineComposer ? "true" : "false")
              || Boolean(live.isInAlertDialog) !== \(fp.isInAlertDialog ? "true" : "false")
              || Boolean(live.isDestructiveStyled) !== \(fp.isDestructiveStyled ? "true" : "false")
              || Boolean(live.hasNonSearchInputsInForm) !== \(fp.hasNonSearchInputsInForm ? "true" : "false")
              || Boolean(live.isSameOriginSearchForm) !== \(fp.isSameOriginSearchForm ? "true" : "false")) {
            return { ok: false, error: 'stale_ref' };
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
            const submitForm = resolveOwningForm(el);
            if (\(submit ? "true" : "false") && submitForm) {
              if (typeof submitForm.requestSubmit === 'function') {
                submitForm.requestSubmit();
              } else {
                submitForm.submit();
              }
            }
            return { ok: true, valueLength: nextValue.length };
          }
          if (isEditableContentElement(el)) {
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
        if (isInsideSensitiveSubtree(el)) return { ok: false, error: 'sensitive_field' };
        if (typeof el.focus === 'function') el.focus({ preventScroll: true });
        return { ok: true };
      })()
      """
    }

    /// Phase 1 guarded `dom_fallback` key press script (ABI < 28).
    /// Descends open shadow roots and same-origin iframes for untargeted key presses and forwards
    /// non-command modifiers (`altKey`, `ctrlKey`, `shiftKey`; always `metaKey: false`).
    static func domFallbackPressScript(
      sessionToken: String, ref: AgentSnapshotRef?, key: String, modifiers: [String] = []
    ) -> String {
      let normalizedMods = Set(
        modifiers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
      let altKey =
        normalizedMods.contains("alt") || normalizedMods.contains("option")
        || normalizedMods.contains("opt") || normalizedMods.contains("altleft")
        || normalizedMods.contains("altright")
      let ctrlKey =
        normalizedMods.contains("ctrl") || normalizedMods.contains("control")
        || normalizedMods.contains("controlleft") || normalizedMods.contains("controlright")
      let shiftKey =
        normalizedMods.contains("shift") || normalizedMods.contains("shiftleft")
        || normalizedMods.contains("shiftright")

      let targetLookup: String
      if let ref {
        let fp = ref.fingerprint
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
          const live = readElementSnapshotFields(target, location.origin || 'null');
          if (live.isSensitive) return { ok: false, error: 'sensitive_field' };
          if (live.origin !== \(jsLiteral(fp.origin))
              || live.frameOrigin !== \(jsLiteral(fp.frameOrigin))
              || live.role !== \(jsLiteral(fp.role))
              || live.tag !== \(jsLiteral(fp.tag))
              || live.name !== \(jsLiteral(fp.name))
              || (live.inputType || null) !== \(fp.inputType.map(jsLiteral) ?? "null")
              || (live.href || null) !== \(fp.href.map(jsLiteral) ?? "null")
              || (live.formAction || null) !== \(fp.formAction.map(jsLiteral) ?? "null")
              || (live.buttonType || null) !== \(fp.buttonType.map(jsLiteral) ?? "null")
              || live.siblingIndex !== \(fp.siblingIndex)
              || live.domPath !== \(jsLiteral(fp.domPath))) {
            return { ok: false, error: 'mutated' };
          }
          if ((live.autocomplete || null) !== \(fp.autocomplete.map(jsLiteral) ?? "null")
              || (live.formMethod || null) !== \(fp.formMethod.map(jsLiteral) ?? "null")
              || (live.formRole || null) !== \(fp.formRole.map(jsLiteral) ?? "null")
              || Boolean(live.hasFileInputInForm) !== \(fp.hasFileInputInForm ? "true" : "false")
              || Boolean(live.hasCredentialFieldInForm) !== \(fp.hasCredentialFieldInForm ? "true" : "false")
              || Boolean(live.hasMultilineComposer) !== \(fp.hasMultilineComposer ? "true" : "false")
              || Boolean(live.isInAlertDialog) !== \(fp.isInAlertDialog ? "true" : "false")
              || Boolean(live.isDestructiveStyled) !== \(fp.isDestructiveStyled ? "true" : "false")
              || Boolean(live.hasNonSearchInputsInForm) !== \(fp.hasNonSearchInputsInForm ? "true" : "false")
              || Boolean(live.isSameOriginSearchForm) !== \(fp.isSameOriginSearchForm ? "true" : "false")) {
            return { ok: false, error: 'stale_ref' };
          }
          if (typeof target.focus === 'function') target.focus({ preventScroll: true });
          """
      } else {
        targetLookup = """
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
                  return { ok: false, error: 'sensitive_field' };
                }
                if (innerDoc.activeElement) {
                  active = innerDoc.activeElement;
                  continue;
                }
              } catch (_) {
                return { ok: false, error: 'sensitive_field' };
              }
            }
            break;
          }
          const target = active || document.body || document.documentElement;
          if (isInsideSensitiveSubtree(target)) return { ok: false, error: 'sensitive_field' };
          """
      }
      return """
        (() => {
          \(sharedHelpersJS(sessionToken: sessionToken))
          \(targetLookup)
          const keyName = \(jsLiteral(key));
          const targetWin = (target.ownerDocument && target.ownerDocument.defaultView) || window;
          const KbdEvent = targetWin.KeyboardEvent || KeyboardEvent;
          const opts = {
            key: keyName,
            bubbles: true,
            cancelable: true,
            altKey: \(altKey ? "true" : "false"),
            ctrlKey: \(ctrlKey ? "true" : "false"),
            shiftKey: \(shiftKey ? "true" : "false"),
            metaKey: false
          };
          const downAllowed = target.dispatchEvent(new KbdEvent('keydown', opts));
          if (keyName === 'Enter' || keyName.length === 1) {
            target.dispatchEvent(new KbdEvent('keypress', opts));
          }
          target.dispatchEvent(new KbdEvent('keyup', opts));
          const submitForm = resolveOwningForm(target);
          if (downAllowed && keyName === 'Enter' && submitForm) {
            if (typeof submitForm.requestSubmit === 'function') {
              submitForm.requestSubmit();
            } else {
              submitForm.submit();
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
          let el = null;
          try { el = document.querySelector(sel); } catch (_) { el = null; }
          return { matched: Boolean(el && isElementVisible(el, false) && !isInsideSensitiveSubtree(el)), readyState: ready, url: location.href };
        }
        if (needle) {
          const walker = _apply(_createTreeWalker, document, [document.body || document.documentElement, NodeFilter.SHOW_TEXT]);
          let node;
          while ((node = walker.nextNode())) {
            const p = node.parentElement;
            if (!p || !isElementVisible(p, true) || isInsideSensitiveSubtree(p)) continue;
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
