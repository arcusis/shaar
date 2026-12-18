// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {assert} from 'chai';

import * as Common from '../../../core/common/common.js';
import * as SDK from '../../../core/sdk/sdk.js';
import * as TextUtils from '../../../core/text_utils/text_utils.js';
import * as Protocol from '../../../generated/protocol.js';
import {createTarget, describeWithEnvironment} from '../../../testing/EnvironmentHelpers.js';

import * as ServerLog from './server-log.js';

const {addLinesToConsole, serverLogURL} = ServerLog.ServerLogConsole;

describeWithEnvironment('ServerLogConsole', () => {
  it('reports when no page is open', () => {
    assert.isFalse(addLinesToConsole(['lost'], 'dev.log'));
  });

  it('adds each line to the page console under the log file URL', () => {
    const target = createTarget();
    const model = target.model(SDK.ConsoleModel.ConsoleModel);
    assert.exists(model);
    assert.isTrue(addLinesToConsole(['ready on :3000', 'GET / 200'], 'dev.log'));
    const messages = model.messages();
    assert.deepEqual(messages.map(message => message.messageText), ['ready on :3000', 'GET / 200']);
    for (const message of messages) {
      assert.strictEqual(message.url, 'server-log:///dev.log');
      assert.strictEqual(message.source, Protocol.Log.LogEntrySource.Other);
      assert.strictEqual(message.level, Protocol.Log.LogEntryLevel.Info);
    }
    target.dispose('test done');
  });

  it('escapes the file name in the URL', () => {
    assert.strictEqual(serverLogURL('my server.log'), 'server-log:///my%20server.log');
  });

  it('gives a URL the Console filter reads as one url: filter', () => {
    // The Console parses its filter box with these keys (ConsoleFilter.FilterType).
    const parser = new TextUtils.TextUtils.FilterParser(['context', 'source', 'url']);
    const url = serverLogURL('my server.log');
    assert.deepEqual(parser.parse(`url:${url}`), [{key: 'url', text: url, negative: false}]);
  });

  it('gives a URL the Console sidebar names after the file', () => {
    // The sidebar names each URL group with ParsedURL.displayName.
    assert.strictEqual(Common.ParsedURL.ParsedURL.fromString(serverLogURL('dev.log'))?.displayName, 'dev.log');
  });
});
