// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import * as i18n from '../../../core/i18n/i18n.js';
import * as UI from '../../../ui/legacy/legacy.js';

import type * as ServerLog from './server-log.js';

const UIStrings = {
  /**
   * @description Title of the Server log panel, which streams a local server log file into the Console.
   */
  serverLog: 'Server log',
  /**
   * @description Command for showing the Server log panel.
   */
  showServerLog: 'Show Server log',
} as const;

const str_ = i18n.i18n.registerUIStrings('panels/shaar/server-log/server-log-meta.ts', UIStrings);
const i18nLazyString = i18n.i18n.getLazilyComputedLocalizedString.bind(undefined, str_);

let loadedServerLogModule: (typeof ServerLog|undefined);

async function loadServerLogModule(): Promise<typeof ServerLog> {
  if (!loadedServerLogModule) {
    loadedServerLogModule = await import('./server-log.js');
  }
  return loadedServerLogModule;
}

UI.ViewManager.registerViewExtension({
  location: UI.ViewManager.ViewLocationValues.PANEL,
  id: 'shaar-server-log',
  title: i18nLazyString(UIStrings.serverLog),
  commandPrompt: i18nLazyString(UIStrings.showServerLog),
  order: 209,
  persistence: UI.ViewManager.ViewPersistence.CLOSEABLE,
  async loadView() {
    const ServerLog = await loadServerLogModule();
    return new ServerLog.ServerLogPanel.ServerLogPanel();
  },
});
