// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {LINES_PER_READ, type LogSnapshot, LogTail} from './LogTail.js';

export const POLL_MS = 250;
/**
 * Reads that may fail in a row before the tap stops. A read fails with
 * `NotReadableError` when the writer changes the file between `getFile()` and
 * the read, which a busy log does often. 40 polls is ten seconds.
 */
export const MAX_FAILED_READS = 40;

/** The file the user picked. `FileSystemFileHandle` fits. */
export interface LogFileHandle {
  readonly name: string;
  getFile(): Promise<LogSnapshot>;
}

/**
 * `waiting` is true while no page can show the lines. The newest lines are kept
 * and sent once a page can show them.
 */
export type TapState =
    {kind: 'idle'}|{kind: 'connected', name: string, lines: number, waiting: boolean}|{kind: 'failed', name: string};

/** Receives each batch of new lines. Returns false when no page can show them. */
export type LineSink = (lines: readonly string[], fileName: string) => boolean;

/** Runs `callback` after `ms` and returns a function that cancels it. */
export type Scheduler = (callback: () => void, ms: number) => () => void;

const timerScheduler: Scheduler = (callback, ms) => {
  const id = window.setTimeout(callback, ms);
  return () => window.clearTimeout(id);
};

/**
 * Tails one local log file into the console. The tap keeps running while its
 * panel is hidden. It stops on disconnect, when the file is gone or no longer
 * allowed, after too many failed reads in a row, or when DevTools closes.
 */
export class ServerLogTap {
  #sink: LineSink;
  #onChange: () => void;
  #schedule: Scheduler;
  #handle: LogFileHandle|null = null;
  #tail = new LogTail();
  #cancel: (() => void)|null = null;
  #generation = 0;
  #failedReads = 0;
  #unsent: string[] = [];
  #state: TapState = {kind: 'idle'};

  constructor(sink: LineSink, onChange: () => void, schedule: Scheduler = timerScheduler) {
    this.#sink = sink;
    this.#onChange = onChange;
    this.#schedule = schedule;
  }

  get state(): TapState {
    return this.#state;
  }

  async connect(handle: LogFileHandle): Promise<void> {
    this.disconnect();
    this.#handle = handle;
    this.#tail = new LogTail();
    this.#failedReads = 0;
    this.#unsent = [];
    this.#setState({kind: 'connected', name: handle.name, lines: 0, waiting: false});
    await this.poll();
  }

  disconnect(): void {
    this.#generation++;
    this.#cancel?.();
    this.#cancel = null;
    this.#handle = null;
    this.#unsent = [];
    this.#setState({kind: 'idle'});
  }

  /** Reads once, then schedules the next read while still connected. */
  async poll(): Promise<void> {
    const handle = this.#handle;
    if (!handle) {
      return;
    }
    this.#cancel?.();
    this.#cancel = null;
    const generation = this.#generation;
    const tail = this.#tail;
    let lines: string[];
    try {
      lines = await tail.read(await handle.getFile());
    } catch (error) {
      if (generation !== this.#generation) {
        return;
      }
      if (isRetryable(error) && ++this.#failedReads < MAX_FAILED_READS) {
        this.#scheduleNext();
      } else {
        this.#fail(handle.name);
      }
      return;
    }
    if (generation !== this.#generation) {
      return;
    }
    this.#failedReads = 0;
    this.#deliver([...this.#unsent, ...lines].slice(-LINES_PER_READ), handle.name);
    this.#scheduleNext();
  }

  /** Sends the lines, or keeps them for the next poll when no page can show them. */
  #deliver(lines: string[], name: string): void {
    if (lines.length === 0 || this.#state.kind !== 'connected') {
      return;
    }
    const shown = this.#sink(lines, name);
    this.#unsent = shown ? [] : lines;
    const sent = shown ? lines.length : 0;
    this.#setState({...this.#state, lines: this.#state.lines + sent, waiting: !shown});
  }

  #scheduleNext(): void {
    this.#cancel = this.#schedule(() => void this.poll(), POLL_MS);
  }

  #fail(name: string): void {
    this.#generation++;
    this.#handle = null;
    this.#unsent = [];
    this.#setState({kind: 'failed', name});
  }

  #setState(state: TapState): void {
    this.#state = state;
    this.#onChange();
  }
}

function isRetryable(error: unknown): boolean {
  return error instanceof DOMException && error.name === 'NotReadableError';
}
