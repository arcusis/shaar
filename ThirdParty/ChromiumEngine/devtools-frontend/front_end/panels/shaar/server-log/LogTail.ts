// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/** Bytes read per poll. A file that grew faster skips to its newest bytes. */
export const READ_WINDOW = 128_000;
/** Characters kept per line. */
export const LINE_LIMIT = 4096;
/** Lines returned per poll. */
export const LINES_PER_READ = 80;

/** A point-in-time view of the file. `File` and `Blob` both fit. */
export interface LogSnapshot {
  readonly size: number;
  slice(start?: number, end?: number): {arrayBuffer(): Promise<ArrayBuffer>};
}

/**
 * Reads the lines appended to a log file since the last read. The first read
 * returns the newest lines. A shorter file means it was truncated or rotated,
 * so reading starts again from its beginning. A partial last line waits for
 * its newline.
 */
export class LogTail {
  #offset = 0;
  #pending = '';
  #decoder = new TextDecoder();

  async read(snapshot: LogSnapshot): Promise<string[]> {
    if (snapshot.size < this.#offset) {
      this.#restart(0);
    }
    const start = Math.max(this.#offset, snapshot.size - READ_WINDOW);
    const skipped = start > this.#offset;
    if (skipped) {
      this.#restart(start);
    }
    const end = Math.min(snapshot.size, start + READ_WINDOW);
    if (end <= start) {
      return [];
    }
    const bytes = await snapshot.slice(start, end).arrayBuffer();
    this.#offset = start + bytes.byteLength;
    let text = this.#decoder.decode(bytes, {stream: true});
    if (skipped) {
      text = dropPartialFirstLine(text);
    }
    const parts = (this.#pending + text).split('\n');
    this.#pending = (parts.pop() ?? '').slice(0, LINE_LIMIT);
    return parts.map(cleanLine).filter(line => line.length > 0).slice(-LINES_PER_READ);
  }

  #restart(offset: number): void {
    this.#offset = offset;
    this.#pending = '';
    this.#decoder = new TextDecoder();
  }
}

function dropPartialFirstLine(text: string): string {
  const newline = text.indexOf('\n');
  return newline === -1 ? text : text.slice(newline + 1);
}

function cleanLine(line: string): string {
  return line.replace(/\r$/, '').slice(0, LINE_LIMIT);
}
