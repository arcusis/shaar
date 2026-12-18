// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {assert} from 'chai';

import * as Common from '../../../core/common/common.js';
import * as Platform from '../../../core/platform/platform.js';
import * as SDK from '../../../core/sdk/sdk.js';
import {describeWithEnvironment} from '../../../testing/EnvironmentHelpers.js';
import {createTarget} from '../../../testing/TargetHelpers.js';

import * as NetworkRules from './network-rules.js';

const APP = 'file:///work/app';
const OTHER = 'file:///work/other';
const FRONT = 'http://localhost:5173';
const API = 'http://localhost:3000';
const SITE_RULE = 'http://localhost:5173/site.json';
const PROJECT_RULE = 'http://localhost:3000/api/user';

class FakeFolders implements NetworkRules.ProjectFolders.ProjectFolderSource {
  workspace: string[] = [];
  picked: string|null = null;
  adds = 0;

  folders(): string[] {
    return [...this.workspace];
  }

  async add(): Promise<string|null> {
    this.adds++;
    if (this.picked) {
      this.workspace.push(this.picked);
    }
    return this.picked;
  }

  observe(): () => void {
    return () => {};
  }
}

function document(url: string, id: string): unknown {
  return {
    schemaVersion: 1,
    rules: [{
      id,
      enabled: true,
      method: 'GET',
      url,
      kind: 'mock',
      status: 200,
      headers: [],
      bodyText: '{}',
      redirectURL: '',
      delayMilliseconds: 0,
    }],
  };
}

function seed(value: unknown): void {
  Common.Settings.Settings.instance()
      .createSetting<unknown>('shaar.network-rules', NetworkRules.NetworkRulesScope.emptyStore())
      .set(value);
}

function stored(): NetworkRules.NetworkRulesScope.StoredRules {
  return NetworkRules.NetworkRulesScope.readStore(
      Common.Settings.Settings.instance()
          .createSetting<unknown>('shaar.network-rules', NetworkRules.NetworkRulesScope.emptyStore())
          .get());
}

function inspect(url: string): void {
  const target = SDK.TargetManager.TargetManager.instance().primaryPageTarget() ?? createTarget();
  target.setInspectedURL(url as Platform.DevToolsPath.UrlString);
}

function shown(view: NetworkRules.NetworkRulesView.NetworkRulesView): {text: string, menu: string[], selected: string} {
  view.performUpdate();
  const menu = view.contentElement.querySelector('select.scope');
  assert.instanceOf(menu, HTMLSelectElement);
  return {
    text: view.contentElement.textContent ?? '',
    menu: [...menu.options].map(option => option.textContent?.trim() ?? ''),
    selected: menu.value,
  };
}

describeWithEnvironment('NetworkRulesView project folders', () => {
  const views: NetworkRules.NetworkRulesView.NetworkRulesView[] = [];

  function mount(folders: FakeFolders): NetworkRules.NetworkRulesView.NetworkRulesView {
    const view = new NetworkRules.NetworkRulesView.NetworkRulesView(folders);
    views.push(view);
    return view;
  }

  beforeEach(() => {
    seed({
      schemaVersion: 1,
      sites: {[FRONT]: document(SITE_RULE, '11111111-1111-4111-8111-111111111111')},
      projects: {[APP]: document(PROJECT_RULE, '22222222-2222-4222-8222-222222222222')},
    });
    inspect(`${FRONT}/app`);
  });

  afterEach(() => {
    views.splice(0).forEach(view => view.onDetach());
  });

  it('offers this site, the Workspace folders and Add folder', () => {
    const folders = new FakeFolders();
    folders.workspace = [APP, OTHER];
    const view = mount(folders);
    const state = shown(view);
    assert.deepEqual(state.menu, ['This site', 'Project: app', 'Project: other', 'Add folder…']);
    assert.strictEqual(state.selected, 'site');
    assert.include(state.text, SITE_RULE);
  });

  it('switches the site to a project folder and back without losing either rule list', () => {
    const folders = new FakeFolders();
    folders.workspace = [APP, OTHER];
    const view = mount(folders);
    view.useProjectFolder(APP);
    let state = shown(view);
    assert.strictEqual(state.selected, APP);
    assert.include(state.text, PROJECT_RULE);
    assert.notInclude(state.text, SITE_RULE);
    assert.strictEqual(stored().siteProjects[FRONT], APP);

    view.useProjectFolder(OTHER);
    state = shown(view);
    assert.include(state.text, 'No rules for this project folder');
    assert.include(state.text, 'Every site set to other shares these rules.');

    view.useProjectFolder(null);
    state = shown(view);
    assert.strictEqual(state.selected, 'site');
    assert.include(state.text, SITE_RULE);
    assert.notProperty(stored().siteProjects, FRONT);
    assert.property(stored().projects, APP);
  });

  it('adds a Workspace folder through Chromium and uses it for the site', async () => {
    const folders = new FakeFolders();
    folders.picked = APP;
    const view = mount(folders);
    await view.addProjectFolder();
    const state = shown(view);
    assert.strictEqual(folders.adds, 1);
    assert.deepEqual(state.menu, ['This site', 'Project: app', 'Add folder…']);
    assert.strictEqual(state.selected, APP);
    assert.include(state.text, PROJECT_RULE);
  });

  it('keeps the site rules when the folder pick is cancelled', async () => {
    const folders = new FakeFolders();
    const view = mount(folders);
    await view.addProjectFolder();
    const state = shown(view);
    assert.strictEqual(folders.adds, 1);
    assert.strictEqual(state.selected, 'site');
    assert.include(state.text, SITE_RULE);
    assert.deepEqual(stored().siteProjects, {});
  });

  it('shares one folder rule list between two sites and remembers each site choice', () => {
    const folders = new FakeFolders();
    folders.workspace = [APP];
    const view = mount(folders);
    view.useProjectFolder(APP);

    inspect(`${API}/`);
    let state = shown(view);
    assert.strictEqual(state.selected, 'site');
    assert.include(state.text, 'No rules for this site');
    view.useProjectFolder(APP);
    state = shown(view);
    assert.include(state.text, PROJECT_RULE);

    inspect(`${FRONT}/other-page`);
    state = shown(view);
    assert.strictEqual(state.selected, APP);
    assert.include(state.text, PROJECT_RULE);
  });

  it('lists a folder the Workspace no longer has so the site can leave it', () => {
    seed({...stored(), siteProjects: {[FRONT]: OTHER}});
    const view = mount(new FakeFolders());
    const state = shown(view);
    assert.deepEqual(state.menu, ['This site', 'Project: other', 'Add folder…']);
    assert.strictEqual(state.selected, OTHER);
  });

  it('refuses a folder that is not a local project folder', () => {
    const view = mount(new FakeFolders());
    view.useProjectFolder('file:///');
    const state = shown(view);
    assert.strictEqual(state.selected, 'site');
    assert.include(state.text, SITE_RULE);
    assert.deepEqual(stored().siteProjects, {});
  });
});
