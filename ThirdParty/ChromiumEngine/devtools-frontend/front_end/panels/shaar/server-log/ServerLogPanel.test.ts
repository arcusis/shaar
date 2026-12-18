// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {assert} from 'chai';

import {describeWithEnvironment} from '../../../testing/EnvironmentHelpers.js';

import * as ServerLog from './server-log.js';

const {ServerLogPanel} = ServerLog.ServerLogPanel;

const openPanels: ServerLog.ServerLogPanel.ServerLogPanel[] = [];

function mount(options: ServerLog.ServerLogPanel.ServerLogPanelOptions): ServerLog.ServerLogPanel.ServerLogPanel {
  const panel = new ServerLogPanel({schedule: () => () => {}, ...options});
  openPanels.push(panel);
  return panel;
}

function text(panel: ServerLog.ServerLogPanel.ServerLogPanel): string {
  panel.performUpdate();
  return panel.contentElement.textContent ?? '';
}

function button(panel: ServerLog.ServerLogPanel.ServerLogPanel, name: string): HTMLButtonElement {
  panel.performUpdate();
  const element = panel.contentElement.querySelector(`button.${name}`);
  assert.instanceOf(element, HTMLButtonElement);
  return element;
}

const handle: ServerLog.ServerLogTap.LogFileHandle = {
  name: 'dev.log',
  getFile: async () => new Blob(['ready\nGET / 200\n']),
};

describeWithEnvironment('ServerLogPanel', () => {
  afterEach(() => {
    openPanels.pop()?.tap.disconnect();
  });

  it('asks for a log file before one is connected', () => {
    const panel = mount({pick: async () => ({kind: 'cancelled'})});
    assert.include(text(panel), 'No log file connected');
    button(panel, 'connect');
  });

  it('connects the picked file and counts the lines sent to the Console', async () => {
    const sent: string[] = [];
    const panel = mount({
      pick: async () => ({kind: 'picked', handle}),
      sink: lines => {
        sent.push(...lines);
        return true;
      },
    });
    await panel.connectLogFile();
    const shown = text(panel);
    assert.include(shown, 'Reading dev.log');
    assert.include(shown, '2 lines sent to the Console');
    assert.include(shown, 'url:server-log:///dev.log');
    assert.deepEqual(sent, ['ready', 'GET / 200']);
    button(panel, 'disconnect').click();
    assert.include(text(panel), 'No log file connected');
  });

  it('says when no page can show the lines yet', async () => {
    const panel = mount({pick: async () => ({kind: 'picked', handle}), sink: () => false});
    await panel.connectLogFile();
    const shown = text(panel);
    assert.include(shown, '0 lines sent to the Console');
    assert.include(shown, 'No page is open to show the lines in.');
  });

  it('stays idle when the user cancels the file panel', async () => {
    const panel = mount({pick: async () => ({kind: 'cancelled'})});
    await panel.connectLogFile();
    assert.deepEqual(panel.tap.state, {kind: 'idle'});
    assert.include(text(panel), 'No log file connected');
  });

  it('says when this build cannot open files', async () => {
    const panel = mount({
      pick: async () => ({kind: 'unavailable'}),
    });
    await panel.connectLogFile();
    assert.include(text(panel), 'cannot open local files');
  });

  it('says when the file panel fails', async () => {
    const panel = mount({
      pick: async () => {
        throw new DOMException('blocked', 'SecurityError');
      },
    });
    await panel.connectLogFile();
    assert.include(text(panel), 'The log file could not be opened.');
  });

  it('opens the Console', () => {
    let shown = 0;
    const panel = mount({
      pick: async () => ({kind: 'cancelled'}),
      showConsole: () => {
        shown++;
      },
    });
    button(panel, 'show-console').click();
    assert.strictEqual(shown, 1);
  });
});
