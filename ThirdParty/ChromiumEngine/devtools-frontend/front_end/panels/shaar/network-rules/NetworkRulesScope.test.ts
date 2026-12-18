// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {assert} from 'chai';

import * as NetworkRules from './network-rules.js';

const Scope = NetworkRules.NetworkRulesScope;
const APP = 'file:///work/app';
const OTHER = 'file:///work/other%20app';
const FRONT = 'http://localhost:5173';
const API = 'http://localhost:3000';
const DOCUMENT = {schemaVersion: 1, rules: []};

describe('NetworkRulesScope', () => {
  it('reads a store saved before project folders as site rules only', () => {
    const store = Scope.readStore({schemaVersion: 1, sites: {[FRONT]: DOCUMENT}});
    assert.deepEqual(store, {schemaVersion: 1, sites: {[FRONT]: DOCUMENT}, projects: {}, siteProjects: {}});
    assert.deepEqual(Scope.scopeFor(store, FRONT), {kind: 'site', key: FRONT});
    assert.strictEqual(Scope.storedDocument(store, Scope.scopeFor(store, FRONT)), DOCUMENT);
  });

  it('drops malformed stores and invalid site-to-folder links', () => {
    assert.deepEqual(Scope.readStore(null), Scope.emptyStore());
    assert.deepEqual(Scope.readStore([]), Scope.emptyStore());
    const store = Scope.readStore({
      sites: 'broken',
      projects: [],
      siteProjects: {
        [FRONT]: APP,
        [`${FRONT}/path`]: APP,
        'javascript:alert(1)': APP,
        [API]: 'https://example.test/app',
        'http://localhost:4000': 'file:///',
        'http://localhost:4001': 7,
      },
    });
    assert.deepEqual(store, {schemaVersion: 1, sites: {}, projects: {}, siteProjects: {[FRONT]: APP}});
  });

  it('accepts only bounded local folder URLs below the root', () => {
    assert.isTrue(Scope.isProjectFolder(APP));
    assert.isTrue(Scope.isProjectFolder(OTHER));
    assert.isFalse(Scope.isProjectFolder('file:///'));
    assert.isFalse(Scope.isProjectFolder('file:////'));
    assert.isFalse(Scope.isProjectFolder('file://server/share'));
    assert.isFalse(Scope.isProjectFolder('/work/app'));
    assert.isFalse(Scope.isProjectFolder('http://localhost:3000/'));
    assert.isFalse(Scope.isProjectFolder(`${APP}?q=1`));
    assert.isFalse(Scope.isProjectFolder(`${APP}#top`));
    assert.isFalse(Scope.isProjectFolder(`file:///${'a'.repeat(Scope.MAX_FOLDER_BYTES)}`));
  });

  it('shares one rule list between every site set to the same folder', () => {
    let store = Scope.emptyStore();
    store = Scope.withDocument(store, Scope.scopeFor(store, FRONT), {site: 'front'});
    store = Scope.withProject(store, FRONT, APP);
    store = Scope.withProject(store, API, APP);
    assert.deepEqual(Scope.scopeFor(store, FRONT), {kind: 'project', key: APP});
    assert.isUndefined(Scope.storedDocument(store, Scope.scopeFor(store, FRONT)));

    store = Scope.withDocument(store, Scope.scopeFor(store, FRONT), DOCUMENT);
    assert.strictEqual(Scope.storedDocument(store, Scope.scopeFor(store, API)), DOCUMENT);
    assert.deepEqual(store.sites, {[FRONT]: {site: 'front'}});

    store = Scope.withProject(store, FRONT, null);
    assert.deepEqual(Scope.scopeFor(store, FRONT), {kind: 'site', key: FRONT});
    assert.deepEqual(Scope.storedDocument(store, Scope.scopeFor(store, FRONT)), {site: 'front'});
    assert.strictEqual(Scope.storedDocument(store, Scope.scopeFor(store, API)), DOCUMENT);
    assert.strictEqual(store.projects[APP], DOCUMENT);
  });

  it('keeps folders apart and refuses an invalid folder', () => {
    let store = Scope.withProject(Scope.emptyStore(), FRONT, APP);
    store = Scope.withDocument(store, Scope.scopeFor(store, FRONT), DOCUMENT);
    store = Scope.withProject(store, FRONT, OTHER);
    assert.isUndefined(Scope.storedDocument(store, Scope.scopeFor(store, FRONT)));
    const unchanged = Scope.withProject(store, FRONT, 'file:///');
    assert.strictEqual(unchanged, store);
    assert.strictEqual(Scope.projectFor(unchanged, FRONT), OTHER);
  });

  it('does not read inherited keys as saved rules', () => {
    const store = Scope.readStore({sites: {}});
    assert.isUndefined(Scope.storedDocument(store, {kind: 'site', key: 'toString'}));
    assert.isUndefined(Scope.storedDocument(store, {kind: 'project', key: '__proto__'}));
  });

  it('lists Workspace folders and keeps a site folder the Workspace no longer has', () => {
    assert.deepEqual(Scope.folderChoices([APP, OTHER, APP, 'file:///'], null), [APP, OTHER]);
    assert.deepEqual(Scope.folderChoices([OTHER], APP), [OTHER, APP]);
    assert.deepEqual(Scope.folderChoices([APP], APP), [APP]);
  });

  it('names a folder by its last path part', () => {
    assert.strictEqual(Scope.folderName(APP), 'app');
    assert.strictEqual(Scope.folderName(`${APP}/`), 'app');
    assert.strictEqual(Scope.folderName(OTHER), 'other app');
    assert.strictEqual(Scope.folderName('file:///work/%E0%A4%A'), '%E0%A4%A');
  });
});
