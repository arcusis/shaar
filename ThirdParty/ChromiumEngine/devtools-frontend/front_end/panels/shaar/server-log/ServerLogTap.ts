// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {LogTail, type LogSnapshot} from './LogTail.js';

export const POLL_MS = 250;

/** The file the user picked. `FileSystemFileHandle` fits. */
export interface LogFileHandle {
  readonly name: string;
  getFile(): Promise<LogSnapshot>;
}

export type TapState = {kind: 'idle'}|{kind: 'connected', name: string, lines: number}|{kind: 'failed', name: string};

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
 * panel is hidden and stops on disconnect, on a read failure, or when DevTools
 * closes.
 */
export class ServerLogTap {
  #sink: LineSink;
  #onChange: () => void;
  #schedule: Scheduler;
  #handle: LogFileHandle|null = null;
  #tail = new LogTail();
  #cancel: (() => void)|null = null;
  #generation = 0;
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
    this.#setState({kind: 'connected', name: handle.name, lines: 0});
    await this.poll();
  }

  disconnect(): void {
    this.#generation++;
    this.#cancel?.();
    this.#cancel = null;
    this.#handle = null;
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
    let lines: string[];
    try {
      lines = await this.#tail.read(await handle.getFile());
    } catch {
      if (generation === this.#generation) {
        this.#fail(handle.name);
      }
      return;
    }
    if (generation !== this.#generation) {
      return;
    }
    if (lines.length > 0 && this.#sink(lines, handle.name) && this.#state.kind === 'connected') {
      this.#setState({...this.#state, lines: this.#state.lines + lines.length});
    }
    this.#cancel = this.#schedule(() => void this.poll(), POLL_MS);
  }

  #fail(name: string): void {
    this.#generation++;
    this.#handle = null;
    this.#setState({kind: 'failed', name});
  }

  #setState(state: TapState): void {
    this.#state = state;
    this.#onChange();
  }
}
