// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {siteOrigin} from './NetworkRules.js';

/**
 * Where a site's saved rules live. By default each site keeps its own rules.
 * A site can instead use a project folder from the DevTools Workspace; every
 * site that uses the same folder shares one rule list, so a front end on one
 * port and its API on another see the same rules.
 *
 * Site rules and project rules are two settings. Builds before project folders
 * rewrite all of `shaar.network-rules` on save, so project data kept there
 * would be lost after a downgrade; it lives in its own setting instead.
 */

export const STORE_VERSION = 1;
export const MAX_FOLDER_BYTES = 4_096;
export const SITES_SETTING = 'shaar.network-rules';
export const PROJECTS_SETTING = 'shaar.network-rules.projects';

/** Both settings read together. */
export interface StoredRules {
  sites: Record<string, unknown>;
  projects: Record<string, unknown>;
  siteProjects: Record<string, string>;
}

export interface SitesValue {
  schemaVersion: typeof STORE_VERSION;
  sites: Record<string, unknown>;
}

export interface ProjectsValue {
  schemaVersion: typeof STORE_VERSION;
  projects: Record<string, unknown>;
  siteProjects: Record<string, string>;
}

export type RuleScope = {kind: 'site', key: string}|{kind: 'project', key: string};

export function emptyStore(): StoredRules {
  return {sites: {}, projects: {}, siteProjects: {}};
}

/** Reads the `shaar.network-rules` and `shaar.network-rules.projects` values. Either may be missing or malformed. */
export function readStore(sitesValue: unknown, projectsValue: unknown): StoredRules {
  const sites = isRecord(sitesValue) && isRecord(sitesValue.sites) ? sitesValue.sites : {};
  if (!isRecord(projectsValue)) {
    return {sites, projects: {}, siteProjects: {}};
  }
  const siteProjects: Record<string, string> = {};
  if (isRecord(projectsValue.siteProjects)) {
    for (const [origin, folder] of Object.entries(projectsValue.siteProjects)) {
      if (siteOrigin(origin) === origin && typeof folder === 'string' && isProjectFolder(folder)) {
        siteProjects[origin] = folder;
      }
    }
  }
  return {
    sites,
    projects: isRecord(projectsValue.projects) ? projectsValue.projects : {},
    siteProjects,
  };
}

export function sitesValue(store: StoredRules): SitesValue {
  return {schemaVersion: STORE_VERSION, sites: store.sites};
}

export function projectsValue(store: StoredRules): ProjectsValue {
  return {schemaVersion: STORE_VERSION, projects: store.projects, siteProjects: store.siteProjects};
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
  return folderParts(folder).at(-1) || folder;
}

/**
 * Menu labels for folders. A folder is named by its last path part; folders
 * that share it get as many parent parts as it takes to tell them apart, so
 * `/a/app` and `/b/app` read `a/app` and `b/app`.
 */
export function folderLabels(folders: readonly string[]): Map<string, string> {
  const parts = new Map(folders.map(folder => [folder, folderParts(folder)]));
  const labels = new Map<string, string>();
  for (const [folder, own] of parts) {
    const clashes = (depth: number): boolean => [...parts].some(
        ([other, otherParts]) => other !== folder && tail(otherParts, depth) === tail(own, depth));
    let depth = 1;
    while (depth < own.length && clashes(depth)) {
      depth++;
    }
    labels.set(folder, own.length && !clashes(depth) ? tail(own, depth) : folder);
  }
  return labels;
}

function folderParts(folder: string): string[] {
  return folder.replace(/^file:\/\/\/?/, '').split('/').filter(Boolean).map(decodePart);
}

function decodePart(part: string): string {
  try {
    return decodeURIComponent(part);
  } catch {
    return part;
  }
}

function tail(parts: readonly string[], depth: number): string {
  return parts.slice(-depth).join('/');
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}
