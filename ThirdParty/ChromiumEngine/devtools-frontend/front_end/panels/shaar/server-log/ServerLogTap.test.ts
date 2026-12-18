// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {assert} from 'chai';

import * as ServerLog from './server-log.js';

const {ServerLogTap, POLL_MS} = ServerLog.ServerLogTap;

class FakeHandle implements ServerLog.ServerLogTap.LogFileHandle {
  readonly name = 'dev.log';
  text = '';
  missing = false;

  async getFile(): Promise<Blob> {
    if (this.missing) {
      throw new DOMException('gone', 'NotFoundError');
    }
    return new Blob([this.text]);
  }
}

class ManualScheduler {
  pending: Array<() => void> = [];
  delays: number[] = [];

  readonly schedule: ServerLog.ServerLogTap.Scheduler = (callback, ms) => {
    this.pending.push(callback);
    this.delays.push(ms);
    return () => {
      this.pending = this.pending.filter(item => item !== callback);
    };
  };
}

describe('ServerLogTap', () => {
  it('sends the lines of each read to the sink and polls again', async () => {
    const batches: string[][] = [];
    const scheduler = new ManualScheduler();
    const tap = new ServerLogTap((lines, name) => {
      assert.strictEqual(name, 'dev.log');
      batches.push([...lines]);
      return true;
    }, () => {}, scheduler.schedule);
    const handle = new FakeHandle();
    handle.text = 'ready\n';
    await tap.connect(handle);
    assert.deepEqual(batches, [['ready']]);
    assert.deepEqual(tap.state, {kind: 'connected', name: 'dev.log', lines: 1});
    assert.deepEqual(scheduler.delays, [POLL_MS]);

    handle.text = 'ready\nGET / 200\n';
    await tap.poll();
    assert.deepEqual(batches, [['ready'], ['GET / 200']]);
    assert.deepEqual(tap.state, {kind: 'connected', name: 'dev.log', lines: 2});
    assert.lengthOf(scheduler.pending, 1);
  });

  it('stops polling on disconnect', async () => {
    const scheduler = new ManualScheduler();
    let calls = 0;
    const tap = new ServerLogTap(() => {
      calls++;
      return true;
    }, () => {}, scheduler.schedule);
    const handle = new FakeHandle();
    handle.text = 'a\n';
    await tap.connect(handle);
    tap.disconnect();
    assert.deepEqual(tap.state, {kind: 'idle'});
    assert.lengthOf(scheduler.pending, 0);
    handle.text = 'a\nb\n';
    await tap.poll();
    assert.strictEqual(calls, 1);
  });

  it('fails and stops when the file can no longer be read', async () => {
    const scheduler = new ManualScheduler();
    const tap = new ServerLogTap(() => true, () => {}, scheduler.schedule);
    const handle = new FakeHandle();
    await tap.connect(handle);
    handle.missing = true;
    await tap.poll();
    assert.deepEqual(tap.state, {kind: 'failed', name: 'dev.log'});
    assert.lengthOf(scheduler.pending, 0);
  });

  it('does not count lines that no page could show', async () => {
    const scheduler = new ManualScheduler();
    const tap = new ServerLogTap(() => false, () => {}, scheduler.schedule);
    const handle = new FakeHandle();
    handle.text = 'a\nb\n';
    await tap.connect(handle);
    assert.deepEqual(tap.state, {kind: 'connected', name: 'dev.log', lines: 0});
  });
});
