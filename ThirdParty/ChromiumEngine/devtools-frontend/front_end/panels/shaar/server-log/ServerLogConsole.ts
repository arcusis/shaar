// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import type * as Platform from '../../../core/platform/platform.js';
import * as SDK from '../../../core/sdk/sdk.js';
import * as Protocol from '../../../generated/protocol.js';

import type {LogFileHandle} from './ServerLogTap.js';

/**
 * Console messages carry this URL so the console sidebar groups them under the
 * file name and the `url:` filter can show or hide them.
 */
export function serverLogURL(fileName: string): Platform.DevToolsPath.UrlString {
  return `server-log:///${encodeURIComponent(fileName)}` as Platform.DevToolsPath.UrlString;
}

/** Adds the lines to the inspected page's console. */
export function addLinesToConsole(lines: readonly string[], fileName: string): boolean {
  const target = SDK.TargetManager.TargetManager.instance().primaryPageTarget();
  const model = target?.model(SDK.ConsoleModel.ConsoleModel);
  if (!model) {
    return false;
  }
  const url = serverLogURL(fileName);
  for (const line of lines) {
    model.addMessage(new SDK.ConsoleModel.ConsoleMessage(
        null, Protocol.Log.LogEntrySource.Other, Protocol.Log.LogEntryLevel.Info, line, {url}));
  }
  return true;
}

export type PickResult = {kind: 'picked', handle: LogFileHandle}|{kind: 'cancelled'}|{kind: 'unavailable'};

interface OpenFilePickerWindow {
  showOpenFilePicker?: (options: {multiple: boolean}) => Promise<LogFileHandle[]>;
}

/**
 * Asks the user for one file with the system open panel. In a sandboxed build
 * the panel grants read access to that file. Other failures throw.
 */
export async function pickLogFile(): Promise<PickResult> {
  const host = window as unknown as OpenFilePickerWindow;
  if (typeof host.showOpenFilePicker !== 'function') {
    return {kind: 'unavailable'};
  }
  try {
    const [handle] = await host.showOpenFilePicker({multiple: false});
    return handle ? {kind: 'picked', handle} : {kind: 'cancelled'};
  } catch (error) {
    if (error instanceof DOMException && error.name === 'AbortError') {
      return {kind: 'cancelled'};
    }
    throw error;
  }
}
