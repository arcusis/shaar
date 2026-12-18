// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import * as Common from '../../../core/common/common.js';
import * as Persistence from '../../../models/persistence/persistence.js';

/**
 * The project folders the panel can offer are the DevTools Workspace folders.
 * Adding one goes through Chromium's own Workspace flow: the system folder
 * panel, then Chromium's access confirmation. The same folder then maps local
 * files in Sources, so one pick covers both network rules and file mapping.
 */
export interface ProjectFolderSource {
  /** Workspace folder URLs, such as `file:///work/app`. */
  folders(): string[];
  /** Resolves to the added folder URL, or null when the user cancels or denies access. */
  add(): Promise<string|null>;
  /** Calls `listener` when a Workspace folder is added or removed. Returns the unsubscribe call. */
  observe(listener: () => void): () => void;
}

/** The part of `IsolatedFileSystemManager` the panel uses. */
export interface WorkspaceFileSystems {
  fileSystems(): Persistence.PlatformFileSystem.PlatformFileSystem[];
  addFileSystem(): Promise<Persistence.PlatformFileSystem.PlatformFileSystem|null>;
  waitForFileSystems(): Promise<unknown>;
  addEventListener: Common.ObjectWrapper.ObjectWrapper<
      Persistence.IsolatedFileSystemManager.EventTypes>['addEventListener'];
}

export class WorkspaceProjectFolders implements ProjectFolderSource {
  readonly #manager: WorkspaceFileSystems;

  constructor(
      manager: WorkspaceFileSystems =
          Persistence.IsolatedFileSystemManager.IsolatedFileSystemManager.instance()) {
    this.#manager = manager;
  }

  folders(): string[] {
    return this.#manager.fileSystems().filter(isProject).map(fileSystem => fileSystem.path());
  }

  async add(): Promise<string|null> {
    const fileSystem = await this.#manager.addFileSystem();
    return fileSystem && isProject(fileSystem) ? fileSystem.path() : null;
  }

  observe(listener: () => void): () => void {
    const events = Persistence.IsolatedFileSystemManager.Events;
    const descriptors = [
      this.#manager.addEventListener(events.FileSystemAdded, listener),
      this.#manager.addEventListener(events.FileSystemRemoved, listener),
    ];
    let observing = true;
    void this.#manager.waitForFileSystems().then(() => {
      if (observing) {
        listener();
      }
    });
    return () => {
      observing = false;
      Common.EventTarget.removeEventListeners(descriptors);
    };
  }
}

function isProject(fileSystem: Persistence.PlatformFileSystem.PlatformFileSystem): boolean {
  return fileSystem.type() === Persistence.PlatformFileSystem.PlatformFileSystemType.WORKSPACE_PROJECT;
}
