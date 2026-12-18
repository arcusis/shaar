// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {assert} from 'chai';

import * as ServerLog from './server-log.js';

const {LogTail, LINE_LIMIT, LINES_PER_READ, READ_WINDOW} = ServerLog.LogTail;

function file(...parts: Array<string|Uint8Array<ArrayBuffer>>): Blob {
  return new Blob(parts);
}

/** A snapshot whose read fails like a file the writer changed after `getFile()`. */
function changedWhileReading(blob: Blob): ServerLog.LogTail.LogSnapshot {
  return {
    size: blob.size,
    slice: () => ({arrayBuffer: () => Promise.reject(new DOMException('changed', 'NotReadableError'))}),
  };
}

async function assertFails(read: Promise<unknown>): Promise<void> {
  try {
    await read;
  } catch {
    return;
  }
  assert.fail('The read should have failed.');
}

describe('LogTail', () => {
  it('returns new complete lines and keeps a partial line for the next read', async () => {
    const tail = new LogTail();
    assert.deepEqual(await tail.read(file('ready on :3000\nGET / 200\nGET /api')), ['ready on :3000', 'GET / 200']);
    assert.deepEqual(await tail.read(file('ready on :3000\nGET / 200\nGET /api')), []);
    assert.deepEqual(
        await tail.read(file('ready on :3000\nGET / 200\nGET /api 500\r\n\nPOST /x 201\n')),
        ['GET /api 500', 'POST /x 201']);
  });

  it('starts again from the top when the file gets shorter', async () => {
    const tail = new LogTail();
    assert.deepEqual(await tail.read(file('one\ntwo\nthree\n')), ['one', 'two', 'three']);
    assert.deepEqual(await tail.read(file('fresh\n')), ['fresh']);
  });

  it('skips to the newest bytes when the file grew past the read window', async () => {
    const tail = new LogTail();
    const lines = await tail.read(file('x'.repeat(READ_WINDOW), 'cut-off line\nnewest\n'));
    assert.deepEqual(lines, ['newest']);
  });

  it('skips to the newest bytes when the file grew past the read window between reads', async () => {
    const tail = new LogTail();
    assert.deepEqual(await tail.read(file('ready\nGET / 2')), ['ready']);
    const burst = ['ready\nGET / 200\n', 'x'.repeat(READ_WINDOW), 'cut-off line\nnewest\n'];
    assert.deepEqual(await tail.read(file(...burst)), ['newest']);
    assert.deepEqual(await tail.read(file(...burst, 'next\n')), ['next']);
  });

  it('reads on from the new start after the file got shorter and grew again', async () => {
    const tail = new LogTail();
    assert.deepEqual(await tail.read(file('one\ntwo\nthree\n')), ['one', 'two', 'three']);
    assert.deepEqual(await tail.read(file('fresh\n')), ['fresh']);
    assert.deepEqual(await tail.read(file('fresh\nsecond line after rotation\n')), ['second line after rotation']);
  });

  it('keeps its place when a read fails', async () => {
    const tail = new LogTail();
    assert.deepEqual(await tail.read(file('ready\nGET /a')), ['ready']);
    const grown = file('ready\nGET /api 200\nPOST /x 201\n');
    await assertFails(tail.read(changedWhileReading(grown)));
    assert.deepEqual(await tail.read(grown), ['GET /api 200', 'POST /x 201']);
  });

  it('keeps its place when a read that would skip or restart fails', async () => {
    const tail = new LogTail();
    assert.deepEqual(await tail.read(file('one\ntw')), ['one']);
    await assertFails(tail.read(changedWhileReading(file('x'.repeat(READ_WINDOW * 2)))));
    await assertFails(tail.read(changedWhileReading(file('z\n'))));
    assert.deepEqual(await tail.read(file('one\ntwo\n')), ['two']);
  });

  it('returns at most the newest lines of one read', async () => {
    const tail = new LogTail();
    const text = Array.from({length: LINES_PER_READ + 20}, (_, index) => `line ${index}`).join('\n') + '\n';
    const lines = await tail.read(file(text));
    assert.lengthOf(lines, LINES_PER_READ);
    assert.strictEqual(lines[0], 'line 20');
    assert.strictEqual(lines.at(-1), `line ${LINES_PER_READ + 19}`);
  });

  it('caps long lines', async () => {
    const tail = new LogTail();
    const [line] = await tail.read(file('y'.repeat(LINE_LIMIT * 2) + '\n'));
    assert.lengthOf(line, LINE_LIMIT);
  });

  it('decodes a character split across two reads', async () => {
    const tail = new LogTail();
    const bytes = new TextEncoder().encode('שלום\n');
    assert.deepEqual(await tail.read(file(bytes.slice(0, 3))), []);
    assert.deepEqual(await tail.read(file(bytes)), ['שלום']);
  });
});
