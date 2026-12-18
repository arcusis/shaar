// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import * as i18n from '../../../core/i18n/i18n.js';
import * as UI from '../../../ui/legacy/legacy.js';
import {html, nothing, render} from '../../../ui/lit/lit.js';

import {addLinesToConsole, pickLogFile, type PickResult, serverLogURL} from './ServerLogConsole.js';
import {type LineSink, type Scheduler, ServerLogTap, type TapState} from './ServerLogTap.js';

const UIStrings = {
  /**
   * @description Title of the Server log panel. The panel streams a local server log file into the Console.
   */
  title: 'Server log',
  /**
   * @description Short description under the Server log title.
   */
  lede: 'Show the lines your dev server writes to a log file in the Console, next to the page logs.',
  /**
   * @description Button that opens the system file panel to pick a log file.
   */
  connect: 'Connect log file…',
  /**
   * @description Button that stops reading the log file.
   */
  disconnect: 'Disconnect',
  /**
   * @description Button that opens the Console panel.
   */
  showConsole: 'Show Console',
  /**
   * @description Status shown before a log file is connected.
   */
  idle: 'No log file connected. New lines appear in the Console as the file grows.',
  /**
   * @description Status shown while a log file is connected.
   * @example {dev.log} PH1
   */
  connected: 'Reading {PH1}',
  /**
   * @description Count shown when one line from the log file was sent to the Console.
   */
  oneLine: '1 line sent to the Console',
  /**
   * @description Count of lines sent to the Console from the log file.
   * @example {12} PH1
   */
  manyLines: '{PH1} lines sent to the Console',
  /**
   * @description Status shown while no page is open to show the log file lines in the Console.
   */
  waiting: 'No page is open to show the lines in. The newest lines are kept until one opens.',
  /**
   * @description Hint that tells the user how to show only the log file lines in the Console.
   * @example {url:server-log:///dev.log} PH1
   */
  filterHint: 'Type {PH1} in the Console filter to show only these lines.',
  /**
   * @description Status shown when the connected log file can no longer be read.
   * @example {dev.log} PH1
   */
  failed: '{PH1} can no longer be read. Connect it again.',
  /**
   * @description Status shown when this DevTools build cannot open a file panel.
   */
  unavailable: 'This DevTools build cannot open local files.',
  /**
   * @description Status shown when the file panel could not open or the file could not be opened.
   */
  pickFailed: 'The log file could not be opened.',
} as const;

const str_ = i18n.i18n.registerUIStrings('panels/shaar/server-log/ServerLogPanel.ts', UIStrings);
const i18nString = i18n.i18n.getLocalizedString.bind(undefined, str_);

type PickError = 'unavailable'|'pick-failed'|null;

export interface ViewInput {
  state: TapState;
  pickError: PickError;
  picking: boolean;
  onConnect: () => void;
  onDisconnect: () => void;
  onShowConsole: () => void;
}

export type View = (input: ViewInput, output: object, target: HTMLElement) => void;

export const DEFAULT_VIEW: View = (input, _output, target) => {
  const {state} = input;
  // clang-format off
  render(html`
    <style>
      .server-log {
        box-sizing: border-box;
        height: 100%;
        overflow: auto;
        padding: 12px 14px 18px;
        color: var(--sys-color-on-surface);
        background: var(--sys-color-cdt-base);
        font-family: var(--default-font-family);
        font-size: 12px;
        line-height: 1.4;
      }
      h1 {
        margin: 0;
        font-size: 14px;
        font-weight: 650;
      }
      .server-log-lede {
        margin: 2px 0 0;
        color: var(--sys-color-on-surface-subtle);
      }
      .server-log-toolbar {
        display: flex;
        flex-wrap: wrap;
        gap: 8px;
        align-items: center;
        margin-top: 12px;
      }
      .server-log-button {
        appearance: none;
        border: 1px solid transparent;
        border-radius: 4px;
        background: var(--sys-color-tonal-container);
        color: var(--sys-color-on-tonal-container);
        padding: 4px 10px;
        font: inherit;
        font-weight: 650;
      }
      .server-log-button:disabled {
        opacity: 0.55;
      }
      .server-log-button:focus-visible {
        outline: 2px solid var(--sys-color-state-focus-ring);
        outline-offset: 2px;
      }
      .server-log-status {
        margin: 10px 0 0;
      }
      .server-log-status.error {
        color: var(--sys-color-error);
      }
      .server-log-detail {
        margin: 4px 0 0;
        color: var(--sys-color-on-surface-subtle);
        font-variant-numeric: tabular-nums;
      }
    </style>
    <section class="server-log">
      <h1>${i18nString(UIStrings.title)}</h1>
      <p class="server-log-lede">${i18nString(UIStrings.lede)}</p>
      <div class="server-log-toolbar">
        ${state.kind === 'connected' ? html`
          <button class="server-log-button disconnect" type="button" @click=${input.onDisconnect}>
            ${i18nString(UIStrings.disconnect)}
          </button>
        ` : html`
          <button class="server-log-button connect" type="button" ?disabled=${input.picking}
              @click=${input.onConnect}>
            ${i18nString(UIStrings.connect)}
          </button>
        `}
        <button class="server-log-button show-console" type="button" @click=${input.onShowConsole}>
          ${i18nString(UIStrings.showConsole)}
        </button>
      </div>
      ${statusTemplate(state, input.pickError)}
    </section>
  `, target);
  // clang-format on
};

export interface ServerLogPanelOptions {
  pick?: () => Promise<PickResult>;
  sink?: LineSink;
  schedule?: Scheduler;
  showConsole?: () => void;
  view?: View;
}

export class ServerLogPanel extends UI.Panel.Panel {
  #tap: ServerLogTap;
  #pick: () => Promise<PickResult>;
  #showConsole: () => void;
  #view: View;
  #pickError: PickError = null;
  #picking = false;

  constructor(options: ServerLogPanelOptions = {}) {
    super('shaar-server-log', /* useShadowDom */ true);
    this.#pick = options.pick ?? pickLogFile;
    this.#showConsole = options.showConsole ?? revealConsole;
    this.#view = options.view ?? DEFAULT_VIEW;
    this.#tap = new ServerLogTap(options.sink ?? addLinesToConsole, () => this.requestUpdate(), options.schedule);
    this.requestUpdate();
  }

  get tap(): ServerLogTap {
    return this.#tap;
  }

  override performUpdate(): void {
    this.#view(
        {
          state: this.#tap.state,
          pickError: this.#pickError,
          picking: this.#picking,
          onConnect: () => void this.connectLogFile(),
          onDisconnect: () => this.#disconnect(),
          onShowConsole: this.#showConsole,
        },
        {}, this.contentElement);
  }

  /** Asks for a log file and starts reading it. */
  async connectLogFile(): Promise<void> {
    this.#pickError = null;
    this.#picking = true;
    this.requestUpdate();
    try {
      const result = await this.#pick();
      if (result.kind === 'unavailable') {
        this.#pickError = 'unavailable';
      } else if (result.kind === 'picked') {
        await this.#tap.connect(result.handle);
      }
    } catch {
      this.#pickError = 'pick-failed';
    } finally {
      this.#picking = false;
      this.requestUpdate();
    }
  }

  #disconnect(): void {
    this.#pickError = null;
    this.#tap.disconnect();
  }
}

function statusTemplate(state: TapState, pickError: PickError): ReturnType<typeof html> {
  if (pickError === 'unavailable') {
    return html`<p class="server-log-status error" role="alert">${i18nString(UIStrings.unavailable)}</p>`;
  }
  if (pickError === 'pick-failed') {
    return html`<p class="server-log-status error" role="alert">${i18nString(UIStrings.pickFailed)}</p>`;
  }
  if (state.kind === 'failed') {
    return html`<p class="server-log-status error" role="alert">${i18nString(UIStrings.failed, {PH1: state.name})}</p>`;
  }
  if (state.kind === 'idle') {
    return html`<p class="server-log-status" role="status">${i18nString(UIStrings.idle)}</p>`;
  }
  const filter = `url:${serverLogURL(state.name)}`;
  return html`
    <p class="server-log-status" role="status">${i18nString(UIStrings.connected, {PH1: state.name})}</p>
    <p class="server-log-detail">${linesText(state.lines)}</p>
    ${state.waiting ? html`<p class="server-log-detail waiting">${i18nString(UIStrings.waiting)}</p>` : nothing}
    <p class="server-log-detail">${i18nString(UIStrings.filterHint, {PH1: filter})}</p>
  `;
}

function linesText(count: number): string {
  if (count === 1) {
    return i18nString(UIStrings.oneLine);
  }
  return i18nString(UIStrings.manyLines, {PH1: count});
}

function revealConsole(): void {
  void UI.ViewManager.ViewManager.instance().showView('console');
}
