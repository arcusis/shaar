// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {assert} from 'chai';

import * as ServerLog from './server-log.js';

const {ServerLogTap, MAX_FAILED_READS, POLL_MS} = ServerLog.ServerLogTap;

class FakeHandle implements ServerLog.ServerLogTap.LogFileHandle {
  readonly name: string;
  text = '';
  missing = false;
  /** Reads that fail as if the writer changed the file after `getFile()`. */
  changedReads = 0;

  constructor(name = 'dev.log') {
    this.name = name;
  }

  async getFile(): Promise<ServerLog.LogTail.LogSnapshot> {
    if (this.missing) {
      throw new DOMException('gone', 'NotFoundError');
    }
    const blob = new Blob([this.text]);
    if (this.changedReads === 0) {
      return blob;
    }
    this.changedReads--;
    return {
      size: blob.size,
      slice: () => ({arrayBuffer: () => Promise.reject(new DOMException('changed', 'NotReadableError'))}),
    };
  }
}

/** A handle whose `getFile()` waits until the test settles it. */
class SlowHandle implements ServerLog.ServerLogTap.LogFileHandle {
  readonly name = 'old.log';
  readonly #file = Promise.withResolvers<ServerLog.LogTail.LogSnapshot>();

  getFile(): Promise<ServerLog.LogTail.LogSnapshot> {
    return this.#file.promise;
  }

  resolve(text: string): void {
    this.#file.resolve(new Blob([text]));
  }

  reject(): void {
    this.#file.reject(new DOMException('gone', 'NotFoundError'));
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

function recordingTap(scheduler: ManualScheduler, batches: string[][], shown = () => true):
    ServerLog.ServerLogTap.ServerLogTap {
  return new ServerLogTap((lines, name) => {
    batches.push(lines.map(line => `${name}: ${line}`));
    return shown();
  }, () => {}, scheduler.schedule);
}

describe('ServerLogTap', () => {
  it('sends the lines of each read to the sink and polls again', async () => {
    const batches: string[][] = [];
    const scheduler = new ManualScheduler();
    const tap = recordingTap(scheduler, batches);
    const handle = new FakeHandle();
    handle.text = 'ready\n';
    await tap.connect(handle);
    assert.deepEqual(batches, [['dev.log: ready']]);
    assert.deepEqual(tap.state, {kind: 'connected', name: 'dev.log', lines: 1, waiting: false});
    assert.deepEqual(scheduler.delays, [POLL_MS]);

    handle.text = 'ready\nGET / 200\n';
    await tap.poll();
    assert.deepEqual(batches, [['dev.log: ready'], ['dev.log: GET / 200']]);
    assert.deepEqual(tap.state, {kind: 'connected', name: 'dev.log', lines: 2, waiting: false});
    assert.lengthOf(scheduler.pending, 1);
  });

  it('stops polling on disconnect', async () => {
    const batches: string[][] = [];
    const scheduler = new ManualScheduler();
    const tap = recordingTap(scheduler, batches);
    const handle = new FakeHandle();
    handle.text = 'a\n';
    await tap.connect(handle);
    tap.disconnect();
    assert.deepEqual(tap.state, {kind: 'idle'});
    assert.lengthOf(scheduler.pending, 0);
    handle.text = 'a\nb\n';
    await tap.poll();
    assert.lengthOf(batches, 1);
  });

  it('drops a read that finishes after disconnect', async () => {
    const batches: string[][] = [];
    const scheduler = new ManualScheduler();
    const tap = recordingTap(scheduler, batches);
    const handle = new SlowHandle();
    const connecting = tap.connect(handle);
    tap.disconnect();
    handle.resolve('late line\n');
    await connecting;
    assert.lengthOf(batches, 0);
    assert.deepEqual(tap.state, {kind: 'idle'});
    assert.lengthOf(scheduler.pending, 0);
  });

  it('ignores a failed read of the previous file after reconnecting', async () => {
    const batches: string[][] = [];
    const scheduler = new ManualScheduler();
    const tap = recordingTap(scheduler, batches);
    const oldHandle = new SlowHandle();
    const connectingOld = tap.connect(oldHandle);
    const newHandle = new FakeHandle();
    newHandle.text = 'new\n';
    await tap.connect(newHandle);
    oldHandle.reject();
    await connectingOld;
    assert.deepEqual(batches, [['dev.log: new']]);
    assert.deepEqual(tap.state, {kind: 'connected', name: 'dev.log', lines: 1, waiting: false});
    assert.lengthOf(scheduler.pending, 1);
  });

  it('ignores lines of the previous file read after reconnecting', async () => {
    const batches: string[][] = [];
    const scheduler = new ManualScheduler();
    const tap = recordingTap(scheduler, batches);
    const oldHandle = new SlowHandle();
    const connectingOld = tap.connect(oldHandle);
    await tap.connect(new FakeHandle());
    oldHandle.resolve('stale\n');
    await connectingOld;
    assert.lengthOf(batches, 0);
    assert.deepEqual(tap.state, {kind: 'connected', name: 'dev.log', lines: 0, waiting: false});
    assert.lengthOf(scheduler.pending, 1);
  });

  it('fails and stops when the file is gone', async () => {
    const scheduler = new ManualScheduler();
    const tap = new ServerLogTap(() => true, () => {}, scheduler.schedule);
    const handle = new FakeHandle();
    await tap.connect(handle);
    handle.missing = true;
    await tap.poll();
    assert.deepEqual(tap.state, {kind: 'failed', name: 'dev.log'});
    assert.lengthOf(scheduler.pending, 0);
  });

  it('retries when the file changed during a read', async () => {
    const batches: string[][] = [];
    const scheduler = new ManualScheduler();
    const tap = recordingTap(scheduler, batches);
    const handle = new FakeHandle();
    handle.text = 'ready\n';
    handle.changedReads = 1;
    await tap.connect(handle);
    assert.lengthOf(batches, 0);
    assert.deepEqual(tap.state, {kind: 'connected', name: 'dev.log', lines: 0, waiting: false});
    assert.lengthOf(scheduler.pending, 1);

    handle.text = 'ready\nGET / 200\n';
    await tap.poll();
    assert.deepEqual(batches, [['dev.log: ready', 'dev.log: GET / 200']]);
    assert.deepEqual(tap.state, {kind: 'connected', name: 'dev.log', lines: 2, waiting: false});
  });

  it('fails after too many changed reads in a row', async () => {
    const scheduler = new ManualScheduler();
    const tap = new ServerLogTap(() => true, () => {}, scheduler.schedule);
    const handle = new FakeHandle();
    handle.text = 'ready\n';
    handle.changedReads = MAX_FAILED_READS;
    await tap.connect(handle);
    for (let read = 1; read < MAX_FAILED_READS; read++) {
      assert.strictEqual(tap.state.kind, 'connected');
      await tap.poll();
    }
    assert.deepEqual(tap.state, {kind: 'failed', name: 'dev.log'});
    assert.lengthOf(scheduler.pending, 0);
  });

  it('counts changed reads in a row only', async () => {
    const scheduler = new ManualScheduler();
    const tap = new ServerLogTap(() => true, () => {}, scheduler.schedule);
    const handle = new FakeHandle();
    handle.text = 'ready\n';
    handle.changedReads = MAX_FAILED_READS - 1;
    await tap.connect(handle);
    for (let read = 1; read < MAX_FAILED_READS; read++) {
      await tap.poll();
    }
    assert.deepEqual(tap.state, {kind: 'connected', name: 'dev.log', lines: 1, waiting: false});
    handle.text += 'next\n';
    handle.changedReads = MAX_FAILED_READS - 1;
    for (let read = 0; read < MAX_FAILED_READS - 1; read++) {
      await tap.poll();
    }
    assert.strictEqual(tap.state.kind, 'connected');
  });

  it('keeps the newest lines while no page can show them', async () => {
    const batches: string[][] = [];
    const scheduler = new ManualScheduler();
    let pageOpen = false;
    const tap = recordingTap(scheduler, batches, () => pageOpen);
    const handle = new FakeHandle();
    handle.text = 'a\nb\n';
    await tap.connect(handle);
    assert.deepEqual(tap.state, {kind: 'connected', name: 'dev.log', lines: 0, waiting: true});

    handle.text = 'a\nb\nc\n';
    pageOpen = true;
    await tap.poll();
    assert.deepEqual(batches.at(-1), ['dev.log: a', 'dev.log: b', 'dev.log: c']);
    assert.deepEqual(tap.state, {kind: 'connected', name: 'dev.log', lines: 3, waiting: false});

    await tap.poll();
    assert.lengthOf(batches, 2);
  });

  it('keeps at most one read of lines while no page can show them', async () => {
    const batches: string[][] = [];
    const scheduler = new ManualScheduler();
    let pageOpen = false;
    const tap = recordingTap(scheduler, batches, () => pageOpen);
    const handle = new FakeHandle();
    const {LINES_PER_READ} = ServerLog.LogTail;
    handle.text = Array.from({length: LINES_PER_READ}, (_, index) => `old ${index}\n`).join('');
    await tap.connect(handle);
    handle.text += 'new\n';
    pageOpen = true;
    await tap.poll();
    const sent = batches.at(-1) ?? [];
    assert.lengthOf(sent, LINES_PER_READ);
    assert.strictEqual(sent[0], 'dev.log: old 1');
    assert.strictEqual(sent.at(-1), 'dev.log: new');
  });
});
