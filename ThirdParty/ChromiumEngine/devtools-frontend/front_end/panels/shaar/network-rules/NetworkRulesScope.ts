// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {siteOrigin} from './NetworkRules.js';

/**
 * Where a site's saved rules live. By default each site keeps its own rules.
 * A site can instead use a project folder from the DevTools Workspace; every
 * site that uses the same folder shares one rule list, so a front end on one
 * port and its API on another see the same rules.
 */

export const STORE_VERSION = 1;
export const MAX_FOLDER_BYTES = 4_096;

export interface StoredRules {
  schemaVersion: typeof STORE_VERSION;
  sites: Record<string, unknown>;
  projects: Record<string, unknown>;
  siteProjects: Record<string, string>;
}

export type RuleScope = {kind: 'site', key: string}|{kind: 'project', key: string};

export function emptyStore(): StoredRules {
  return {schemaVersion: STORE_VERSION, sites: {}, projects: {}, siteProjects: {}};
}

/** Stores written before project folders have only `sites`; they read as having no projects. */
export function readStore(value: unknown): StoredRules {
  if (!isRecord(value)) {
    return emptyStore();
  }
  const siteProjects: Record<string, string> = {};
  if (isRecord(value.siteProjects)) {
    for (const [origin, folder] of Object.entries(value.siteProjects)) {
      if (siteOrigin(origin) === origin && typeof folder === 'string' && isProjectFolder(folder)) {
        siteProjects[origin] = folder;
      }
    }
  }
  return {
    schemaVersion: STORE_VERSION,
    sites: isRecord(value.sites) ? value.sites : {},
    projects: isRecord(value.projects) ? value.projects : {},
    siteProjects,
  };
}

/** A Workspace folder URL such as `file:///work/app`. The file system root is refused. */
export function isProjectFolder(value: string): boolean {
  if (new TextEncoder().encode(value).length > MAX_FOLDER_BYTES || !value.startsWith('file:///')) {
    return false;
  }
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    return false;
  }
  return url.protocol === 'file:' && !url.host && !url.search && !url.hash && url.pathname.replace(/\/+$/, '') !== '';
}

export function projectFor(store: StoredRules, origin: string): string|null {
  return store.siteProjects[origin] ?? null;
}

export function scopeFor(store: StoredRules, origin: string): RuleScope {
  const folder = projectFor(store, origin);
  return folder ? {kind: 'project', key: folder} : {kind: 'site', key: origin};
}

export function storedDocument(store: StoredRules, scope: RuleScope): unknown {
  const documents = scope.kind === 'project' ? store.projects : store.sites;
  return Object.hasOwn(documents, scope.key) ? documents[scope.key] : undefined;
}

export function withDocument(store: StoredRules, scope: RuleScope, document: unknown): StoredRules {
  if (scope.kind === 'project') {
    return {...store, projects: {...store.projects, [scope.key]: document}};
  }
  return {...store, sites: {...store.sites, [scope.key]: document}};
}

/** Points a site at a project folder, or back at its own rules with `null`. Saved rules are kept either way. */
export function withProject(store: StoredRules, origin: string, folder: string|null): StoredRules {
  const siteProjects = {...store.siteProjects};
  if (folder === null) {
    delete siteProjects[origin];
  } else if (isProjectFolder(folder)) {
    siteProjects[origin] = folder;
  } else {
    return store;
  }
  return {...store, siteProjects};
}

/** Workspace folders first, in their order, then the site's folder if the Workspace no longer has it. */
export function folderChoices(workspace: readonly string[], current: string|null): string[] {
  const choices: string[] = [];
  for (const folder of [...workspace, ...(current ? [current] : [])]) {
    if (isProjectFolder(folder) && !choices.includes(folder)) {
      choices.push(folder);
    }
  }
  return choices;
}

export function folderName(folder: string): string {
  const name = folder.replace(/\/+$/, '').split('/').pop() ?? '';
  try {
    return decodeURIComponent(name) || folder;
  } catch {
    return name || folder;
  }
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}
