// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  /// The scripts that Shaar runs in a page. Each is one expression.
  enum AgentPageScript {
    /// `document` is another one after every load. `field` names the field that takes the keys, if one
    /// does.
    static let facts = """
      (() => {
        \(signature)
        \(focused)
        const element = focused();
        const isField = element?.isContentEditable || element?.matches('textarea, select, input:not('
          + '[type=button], [type=submit], [type=reset], [type=image], [type=checkbox], [type=radio], '
          + '[type=file])');
        return {document: String(performance.timeOrigin), url: location.href, title: document.title,
          state: document.readyState, width: innerWidth, height: innerHeight, scrollX, scrollY,
          field: isField ? signature(element) : ''};
      })()
      """

    /// Recheck identity after the hit test without asking for another layout.
    static let document = "({document: String(performance.timeOrigin)})"

    /// Scrolling to a node can change both the viewport and the document.
    static let viewport = """
      ({document: String(performance.timeOrigin), width: innerWidth, height: innerHeight,
        scrollX, scrollY})
      """

    /// The text as it is shown, with that of the frames of the same site.
    static let text = """
      (() => {
        const read = (page) => [page.body?.innerText ?? '',
          ...[...page.querySelectorAll('iframe, frame')].map((frame) =>
            frame.contentDocument ? read(frame.contentDocument) : '')].filter(Boolean).join('\\n\\n');
        return read(document);
      })()
      """

    static func isVisible(_ selector: String) -> String {
      """
      [...document.querySelectorAll(\(quoted(selector)))].some((element) =>
        element.checkVisibility({visibilityProperty: true}) && element.getClientRects().length > 0)
      """
    }

    /// The element with the focus, also in a frame or a shadow tree.
    private static let focused = """
      const focused = () => {
        let element = document.activeElement;
        for (;;) {
          const inner = element?.shadowRoot?.activeElement ?? element?.contentDocument?.activeElement;
          if (!inner) return element;
          element = inner;
        }
      };
      const tell = (element) => {
        element.dispatchEvent(new Event('input', {bubbles: true, composed: true}));
        element.dispatchEvent(new Event('change', {bubbles: true}));
      };
      """

    /// Names an element like `AgentPageNode.signature`.
    private static let signature = """
      const signature = (element) => [element.localName.toLowerCase(),
        ...['id', 'name', 'type', 'value'].map((name) => element.getAttribute(name) ?? '')].join('|');
      """

    /// What is at a point of the visible part, also in a frame or a shadow tree. `x` and `y` are the
    /// point in the page of the element.
    private static let at = """
      const at = (x, y, root = document) => {
        const element = root.elementFromPoint(x, y);
        const inner = element?.shadowRoot?.elementFromPoint(x, y);
        if (inner?.getRootNode() === element?.shadowRoot && inner) {
          return at(x, y, element.shadowRoot);
        }
        if (!element?.contentDocument) return {element, x, y};
        const box = element.getBoundingClientRect();
        return at(x - box.left - element.clientLeft, y - box.top - element.clientTop,
          element.contentDocument);
      };
      """

    static let activeElement = """
      (() => {
        \(focused)
        return focused();
      })()
      """

    /// The element with the focus, and all frames and shadow trees around it.
    static func focusedElements(measure: Bool) -> String {
      """
      (() => {
        \(signature)
        const focused = [], measure = \(measure);
        let x = 0, y = 0, point;
        for (let element = document.activeElement; element;) {
          focused.push(signature(element));
          const inner = element.shadowRoot?.activeElement ?? element.contentDocument?.activeElement;
          if (measure && !inner) {
            const box = element.getBoundingClientRect();
            const left = Math.max(0, x + box.left), right = Math.min(innerWidth, x + box.right);
            const top = Math.max(0, y + box.top), bottom = Math.min(innerHeight, y + box.bottom);
            if (right > left && bottom > top) {
              point = {x: (left + right) / 2, y: (top + bottom) / 2};
            }
          } else if (measure && inner.ownerDocument !== element.ownerDocument) {
            const box = element.getBoundingClientRect();
            x += box.left + element.clientLeft;
            y += box.top + element.clientTop;
          }
          element = inner;
        }
        return {document: String(performance.timeOrigin), focused, point};
      })()
      """
    }

    /// Checks focus and prepares a text field for typing in one round-trip.
    /// Picker inputs (`date`, `color`, etc.) return `picker` without mutating `value`, so Swift
    /// still proves focus by backend node ID before writing anything.
    static func focusAndPrepareFill(
      expectedSignature: String, isAdded: Bool, measure: Bool
    ) -> String {
      """
      (() => {
        \(signature)
        const focused = [], measure = \(measure);
        let x = 0, y = 0, point, field;
        for (let element = document.activeElement; element;) {
          focused.push(signature(element));
          const inner = element.shadowRoot?.activeElement ?? element.contentDocument?.activeElement;
          if (!inner) {
            field = element;
            if (measure) {
              const box = element.getBoundingClientRect();
              const left = Math.max(0, x + box.left), right = Math.min(innerWidth, x + box.right);
              const top = Math.max(0, y + box.top), bottom = Math.min(innerHeight, y + box.bottom);
              if (right > left && bottom > top) {
                point = {x: (left + right) / 2, y: (top + bottom) / 2};
              }
            }
          } else if (measure && inner.ownerDocument !== element.ownerDocument) {
            const box = element.getBoundingClientRect();
            x += box.left + element.clientLeft;
            y += box.top + element.clientTop;
          }
          element = inner;
        }
        let fill = null;
        if (focused.includes(\(quoted(expectedSignature)))) {
          const view = field?.ownerDocument.defaultView ?? window;
          if (field?.isContentEditable) {
            view.getSelection().selectAllChildren(field);
            if (\(isAdded)) view.getSelection().collapseToEnd();
            fill = 'type';
          } else if (field?.tagName === 'SELECT') {
            fill = 'This is a list. Use choose.';
          } else if (!(field instanceof view.HTMLTextAreaElement)
              && !(field instanceof view.HTMLInputElement)) {
            fill = 'This is no field.';
          } else if (field.readOnly || field.disabled) {
            fill = 'This field cannot be changed.';
          } else if (['checkbox', 'radio', 'button', 'submit', 'file', 'reset', 'image']
              .includes(field.type)) {
            fill = 'This is no field for text. Click it.';
          } else if (\(isAdded)) {
            if (field.selectionStart === null) {
              fill = 'Nothing can be added here. Fill in all of it.';
            } else {
              field.setSelectionRange(field.value.length, field.value.length);
              fill = 'type';
            }
          } else if (['date', 'time', 'datetime-local', 'month', 'week', 'color', 'range']
              .includes(field.type)) {
            fill = 'picker';
          } else {
            field.select();
            fill = 'type';
          }
        }
        return {document: String(performance.timeOrigin), focused, point, fill};
      })()
      """
    }

    /// Selects what is in the field with the focus, so that typing replaces it, or goes to its end.
    /// Fields that open a picker, such as a date or a color, get their value at once. Says `type`,
    /// `done`, or what is wrong.
    static func fill(_ value: String, isAdded: Bool) -> String {
      """
      (() => {
        \(focused)
        const field = focused(), view = field?.ownerDocument.defaultView ?? window;
        if (field?.isContentEditable) {
          view.getSelection().selectAllChildren(field);
          if (\(isAdded)) view.getSelection().collapseToEnd();
          return 'type';
        }
        const isArea = field instanceof view.HTMLTextAreaElement;
        if (field?.tagName === 'SELECT') return 'This is a list. Use choose.';
        if (!isArea && !(field instanceof view.HTMLInputElement)) return 'This is no field.';
        if (field.readOnly || field.disabled) return 'This field cannot be changed.';
        if (['checkbox', 'radio', 'button', 'submit', 'file', 'reset', 'image'].includes(field.type)) {
          return 'This is no field for text. Click it.';
        }
        if (\(isAdded)) {
          // Such as one for a date, a number or a mail address.
          if (field.selectionStart === null) return 'Nothing can be added here. Fill in all of it.';
          field.setSelectionRange(field.value.length, field.value.length);
          return 'type';
        }
        if (['date', 'time', 'datetime-local', 'month', 'week', 'color', 'range'].includes(field.type)) {
          const type = view.HTMLInputElement.prototype;
          Object.getOwnPropertyDescriptor(type, 'value').set.call(field, \(quoted(value)));
          tell(field);
          return field.value === \(quoted(value)) ? 'done' : `The field shows '${field.value}' now.`;
        }
        field.select();
        return 'type';
      })()
      """
    }

    /// Chooses in the list with the focus. Says `done` or what is wrong.
    static func choose(_ option: String) -> String {
      """
      (() => {
        \(focused)
        const list = focused(), wanted = \(quoted(option)).trim();
        if (list?.tagName !== 'SELECT') {
          return 'This is no list of the browser. Click it and then its option.';
        }
        const options = [...list.options];
        const option = options.find((option) => option.text.trim() === wanted)
          ?? options.find((option) => option.value === wanted);
        if (!option) {
          return 'There is only: ' + options.slice(0, 50).map((option) => option.text.trim()).join(', ');
        }
        if (option.disabled) return 'This option cannot be chosen.';
        option.selected = true;
        tell(list);
        return 'done';
      })()
      """
    }

    /// What a person sees at a point: `name` for the answer to the agent, and in `control` what a
    /// click there ticks, if it is on a label.
    static func seen(at point: CGPoint) -> String {
      """
      (() => {
        \(signature)
        \(at)
        const say = (element) =>
          (element.ariaLabel || element.innerText || '').trim().replace(/\\s+/g, ' ').slice(0, 100);
        const top = at(\(point.x), \(point.y)).element;
        // A link or a button in a label is pressed itself.
        const own = top?.closest('a[href], button, input, select, textarea, summary, label');
        const control = own?.localName === 'label' ? own.control : null;
        let named = top;
        while (named && !say(named) && named.parentElement !== named.ownerDocument.body) {
          named = named.parentElement;
        }
        return {document: String(performance.timeOrigin),
          name: `${top?.localName ?? 'nothing'} "${named ? say(named) : ''}"`,
          control: control ? signature(control) : null};
      })()
      """
    }

    /// Scrolls what is in the middle of the page. If that is at its end, what is around it.
    static func scroll(x: Int, y: Int) -> String {
      """
      (() => {
        let element = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
        const place = (element) => element.scrollLeft + element.scrollTop;
        for (; element; element = element.parentElement ?? element.getRootNode().host) {
          const before = place(element);
          element.scrollBy({left: \(x), top: \(y), behavior: 'instant'});
          if (place(element) !== before) return true;
        }
        return false;
      })()
      """
    }

    /// Drags what the page itself lets one drag. The mouse would start a real drag on the screen of
    /// the user. Says `false` if this is none of those.
    static func drag(from start: CGPoint, to end: CGPoint) -> String {
      """
      (() => {
        \(at)
        const start = at(\(start.x), \(start.y)), end = at(\(end.x), \(end.y));
        const from = start.element?.closest('[draggable=true], img, a[href]'), to = end.element;
        if (!from?.draggable || !to) return false;
        const dataTransfer = new DataTransfer();
        const send = (element, type, {x, y}) => element.dispatchEvent(new DragEvent(type, {
          bubbles: true, cancelable: true, composed: true, clientX: x, clientY: y, dataTransfer}));
        send(from, 'dragstart', start);
        send(to, 'dragenter', end);
        const isWelcome = !send(to, 'dragover', end);
        if (isWelcome) send(to, 'drop', end);
        send(from, 'dragend', end);
        return true;
      })()
      """
    }

    /// A text of an agent as a text in a script.
    static func quoted(_ text: String) -> String {
      (try? JSONEncoder().encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "''"
    }
  }
#endif
