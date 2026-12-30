// Copyright 2026 The Shaar Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {assert} from 'chai';
import sinon from 'sinon';

import * as Common from '../../../core/common/common.js';
import * as Host from '../../../core/host/host.js';
import * as Platform from '../../../core/platform/platform.js';
import * as SDK from '../../../core/sdk/sdk.js';
import * as Persistence from '../../../models/persistence/persistence.js';
import {describeWithEnvironment} from '../../../testing/EnvironmentHelpers.js';
import {createTarget} from '../../../testing/TargetHelpers.js';

import * as NetworkRules from './network-rules.js';

const APP = 'file:///work/app';
const OTHER = 'file:///work/other';
const FRONT = 'http://localhost:5173';
const API = 'http://localhost:3000';
const SITE_RULE = 'http://localhost:5173/site.json';
const PROJECT_RULE = 'http://localhost:3000/api/user';
const Scope = NetworkRules.NetworkRulesScope;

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

function rule(url: string, id: string): unknown {
  return {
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
  };
}

function document(url: string, id: string): unknown {
  return {
    schemaVersion: 1,
    rules: [rule(url, id)],
  };
}

/**
 * The host preference store every DevTools window reads and writes. Each test
 * gets a fresh one; the view's settings are an in-memory copy of it.
 */
let host: Common.Settings.InMemoryStorage;

function useHost(): void {
  host = new Common.Settings.InMemoryStorage();
  const storage = new Common.Settings.SettingsStorage({}, host);
  Common.Settings.Settings.instance({
    forceNew: true,
    syncedStorage: storage,
    globalStorage: storage,
    localStorage: storage,
    settingRegistrations: Common.SettingRegistration.getRegisteredSettings(),
    console: new Common.Console.Console(),
  });
}

/** Saves the way this window does: through its own settings. */
function seed(sites: unknown, projects: unknown): void {
  const settings = Common.Settings.Settings.instance();
  settings.createSetting<unknown>(Scope.SITES_SETTING, null).set(sites);
  settings.createSetting<unknown>(Scope.PROJECTS_SETTING, null).set(projects);
}

/** Saves the way another DevTools window does: straight to the host, so this window's copy goes stale. */
function saveFromOtherWindow(name: string, value: unknown): void {
  host.set(name, JSON.stringify(value));
}

function hostValue(name: string): unknown {
  const raw = host.get(name) as unknown;
  return typeof raw === 'string' ? JSON.parse(raw) : undefined;
}

function stored(): NetworkRules.NetworkRulesScope.StoredRules {
  return Scope.readStore(hostValue(Scope.SITES_SETTING), hostValue(Scope.PROJECTS_SETTING));
}

/** Lets queued host reads and writes finish. */
function settle(): Promise<void> {
  return new Promise(resolve => setTimeout(resolve, 0));
}

function inspect(url: string): void {
  const target = SDK.TargetManager.TargetManager.instance().primaryPageTarget() ?? createTarget();
  target.setInspectedURL(Platform.DevToolsPath.urlString`${url}`);
}

function scopeMenu(view: NetworkRules.NetworkRulesView.NetworkRulesView): HTMLSelectElement {
  view.performUpdate();
  const menu = view.contentElement.querySelector('select.scope');
  assert.instanceOf(menu, HTMLSelectElement);
  return menu;
}

/** Picks a menu item the way the user does: set the value, then fire `change`. */
function choose(view: NetworkRules.NetworkRulesView.NetworkRulesView, value: string): void {
  const menu = scopeMenu(view);
  menu.value = value;
  menu.dispatchEvent(new Event('change'));
}

function shown(view: NetworkRules.NetworkRulesView.NetworkRulesView): {text: string, menu: string[], selected: string} {
  const menu = scopeMenu(view);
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
    useHost();
    seed(
        {schemaVersion: 1, sites: {[FRONT]: document(SITE_RULE, '11111111-1111-4111-8111-111111111111')}},
        {schemaVersion: 1, projects: {[APP]: document(PROJECT_RULE, '22222222-2222-4222-8222-222222222222')}});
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

  it('switches the site to a project folder and back without losing either rule list', async () => {
    const folders = new FakeFolders();
    folders.workspace = [APP, OTHER];
    const view = mount(folders);
    await view.useProjectFolder(APP);
    let state = shown(view);
    assert.strictEqual(state.selected, APP);
    assert.include(state.text, PROJECT_RULE);
    assert.notInclude(state.text, SITE_RULE);
    assert.strictEqual(stored().siteProjects[FRONT], APP);

    await view.useProjectFolder(OTHER);
    state = shown(view);
    assert.include(state.text, 'No rules for this project folder');
    assert.include(state.text, 'Every site set to other shares these rules.');

    await view.useProjectFolder(null);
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

  it('shares one folder rule list between two sites and remembers each site choice', async () => {
    const folders = new FakeFolders();
    folders.workspace = [APP];
    const view = mount(folders);
    await view.useProjectFolder(APP);

    inspect(`${API}/`);
    await settle();
    let state = shown(view);
    assert.strictEqual(state.selected, 'site');
    assert.include(state.text, 'No rules for this site');
    await view.useProjectFolder(APP);
    state = shown(view);
    assert.include(state.text, PROJECT_RULE);

    inspect(`${FRONT}/other-page`);
    await settle();
    state = shown(view);
    assert.strictEqual(state.selected, APP);
    assert.include(state.text, PROJECT_RULE);
  });

  it('lists a folder the Workspace no longer has so the site can leave it', () => {
    seed(Scope.sitesValue(stored()), {...Scope.projectsValue(stored()), siteProjects: {[FRONT]: OTHER}});
    const view = mount(new FakeFolders());
    const state = shown(view);
    assert.deepEqual(state.menu, ['This site', 'Project: other', 'Add folder…']);
    assert.strictEqual(state.selected, OTHER);
  });

  it('refuses a folder that is not a local project folder', async () => {
    const view = mount(new FakeFolders());
    await view.useProjectFolder('file:///');
    const state = shown(view);
    assert.strictEqual(state.selected, 'site');
    assert.include(state.text, SITE_RULE);
    assert.deepEqual(stored().siteProjects, {});
  });

  it('switches scope from the Rules for menu', async () => {
    const folders = new FakeFolders();
    folders.workspace = [APP, OTHER];
    const view = mount(folders);

    choose(view, APP);
    // The menu shows the current scope until the new one is saved.
    assert.strictEqual(scopeMenu(view).value, 'site');
    await settle();
    let state = shown(view);
    assert.strictEqual(state.selected, APP);
    assert.include(state.text, PROJECT_RULE);
    assert.strictEqual(stored().siteProjects[FRONT], APP);

    choose(view, 'site');
    await settle();
    state = shown(view);
    assert.strictEqual(state.selected, 'site');
    assert.include(state.text, SITE_RULE);
    assert.notProperty(stored().siteProjects, FRONT);
  });

  it('sends Add folder to Chromium and keeps the site scope when the pick is cancelled', async () => {
    const folders = new FakeFolders();
    const view = mount(folders);
    choose(view, 'add-folder');
    assert.strictEqual(scopeMenu(view).value, 'site');
    await settle();
    assert.strictEqual(folders.adds, 1);
    const state = shown(view);
    assert.strictEqual(state.selected, 'site');
    assert.include(state.text, SITE_RULE);
    assert.deepEqual(stored().siteProjects, {});
  });

  it('uses the folder Add folder returns', async () => {
    const folders = new FakeFolders();
    folders.picked = APP;
    const view = mount(folders);
    choose(view, 'add-folder');
    await settle();
    const state = shown(view);
    assert.strictEqual(folders.adds, 1);
    assert.strictEqual(state.selected, APP);
    assert.strictEqual(stored().siteProjects[FRONT], APP);
  });

  it('labels folders that share a name with their parent folder', () => {
    const folders = new FakeFolders();
    folders.workspace = ['file:///a/app', 'file:///b/app'];
    const view = mount(folders);
    assert.deepEqual(shown(view).menu, ['This site', 'Project: a/app', 'Project: b/app', 'Add folder…']);
  });

  it('does not install rules again when a host read finishes after the drawer closed', async () => {
    const install =
        sinon.spy(SDK.NetworkManager.MultitargetNetworkManager.instance(), 'setInterceptionHandlerForPatterns');
    const view = new NetworkRules.NetworkRulesView.NetworkRulesView(new FakeFolders());
    view.onDetach();
    await settle();
    assert.deepEqual(install.lastCall.args[0], []);
    install.restore();
  });

  it('keeps what another DevTools window saved when this window switches folders', async () => {
    const folders = new FakeFolders();
    folders.workspace = [APP];
    const view = mount(folders);
    await settle();
    const otherRule = 'http://localhost:3000/api/other-window';
    saveFromOtherWindow(Scope.PROJECTS_SETTING, {
      schemaVersion: 1,
      projects: {[APP]: document(otherRule, '33333333-3333-4333-8333-333333333333')},
      siteProjects: {[API]: APP},
    });

    await view.useProjectFolder(APP);
    const state = shown(view);
    assert.include(state.text, otherRule, 'the folder rules come from the host, not this window\'s stale copy');
    assert.deepEqual(stored().siteProjects, {[API]: APP, [FRONT]: APP});
  });

  it('keeps what another DevTools window saved when this window edits site rules', async () => {
    const view = mount(new FakeFolders());
    await settle();
    const apiDocument = document(PROJECT_RULE, '44444444-4444-4444-8444-444444444444');
    saveFromOtherWindow(Scope.SITES_SETTING, {
      schemaVersion: 1,
      sites: {[FRONT]: document(SITE_RULE, '11111111-1111-4111-8111-111111111111'), [API]: apiDocument},
    });

    view.performUpdate();
    const toggle = view.contentElement.querySelector('.row .switch');
    assert.instanceOf(toggle, HTMLButtonElement);
    toggle.click();
    await settle();

    const sites = stored().sites;
    assert.deepEqual(sites[API], apiDocument);
    const front = sites[FRONT] as {rules: Array<{enabled: boolean}>};
    assert.isFalse(front.rules[0].enabled);
  });

  it('keeps rapid edits and never shows an older list while a host read is pending', async () => {
    const secondRule = 'http://localhost:5173/second.json';
    seed(
        {
          schemaVersion: 1,
          sites: {
            [FRONT]: {
              schemaVersion: 1,
              rules: [
                rule(SITE_RULE, '11111111-1111-4111-8111-111111111111'),
                rule(secondRule, '55555555-5555-4555-8555-555555555555'),
              ],
            },
          },
        },
        {schemaVersion: 1, projects: {}});

    const firstRead = Promise.withResolvers<void>();
    let holdFirstRead = true;
    const originalForceGet = Common.Settings.Setting.prototype.forceGet;
    const forceGet = sinon.stub(Common.Settings.Setting.prototype, 'forceGet').callsFake(async function(
        this: Common.Settings.Setting<unknown>): Promise<unknown> {
      if (holdFirstRead) {
        holdFirstRead = false;
        await firstRead.promise;
      }
      return await originalForceGet.call(this);
    });
    const install =
        sinon.spy(SDK.NetworkManager.MultitargetNetworkManager.instance(), 'setInterceptionHandlerForPatterns');

    try {
      const view = mount(new FakeFolders());
      await settle();
      assert.isFalse(holdFirstRead, 'first host read should be held before edits begin');

      view.performUpdate();
      const toggles = [...view.contentElement.querySelectorAll<HTMLButtonElement>('.row .switch')];
      assert.lengthOf(toggles, 2);

      toggles[0].click();
      view.performUpdate();
      const secondToggle = view.contentElement.querySelectorAll<HTMLButtonElement>('.row .switch')[1];
      assert.instanceOf(secondToggle, HTMLButtonElement);
      secondToggle.click();

      view.performUpdate();
      assert.deepEqual(
          [...view.contentElement.querySelectorAll('.row .switch')].map(button => button.getAttribute('aria-checked')),
          ['false', 'false']);

      install.resetHistory();
      const shownWhileDraining: Array<Array<string|null>> = [];
      const requestUpdate = sinon.stub(view, 'requestUpdate').callsFake(() => {
        view.performUpdate();
        shownWhileDraining.push(
            [...view.contentElement.querySelectorAll('.row .switch')].map(
                button => button.getAttribute('aria-checked')));
      });

      try {
        firstRead.resolve();
        await settle();
      } finally {
        requestUpdate.restore();
      }

      const front = stored().sites[FRONT] as {rules: Array<{enabled: boolean}>};
      assert.deepEqual(front.rules.map(item => item.enabled), [false, false]);
      assert.isAtLeast(install.callCount, 1);
      for (const call of install.getCalls()) {
        assert.deepEqual(call.args[0], [], 'older enabled rules must never be installed while pending saves drain');
      }
      assert.deepEqual(shownWhileDraining, [['false', 'false']]);
    } finally {
      install.restore();
      forceGet.restore();
    }
  });
});

class FakeManager extends Common.ObjectWrapper.ObjectWrapper<Persistence.IsolatedFileSystemManager.EventTypes>
    implements NetworkRules.ProjectFolders.WorkspaceFileSystems {
  systems: Persistence.PlatformFileSystem.PlatformFileSystem[] = [];
  next: Persistence.PlatformFileSystem.PlatformFileSystem|null = null;
  readonly loaded = Promise.withResolvers<unknown>();

  fileSystems(): Persistence.PlatformFileSystem.PlatformFileSystem[] {
    return [...this.systems];
  }

  async addFileSystem(): Promise<Persistence.PlatformFileSystem.PlatformFileSystem|null> {
    if (this.next) {
      this.systems.push(this.next);
      this.dispatchEventToListeners(Persistence.IsolatedFileSystemManager.Events.FileSystemAdded, this.next);
    }
    return this.next;
  }

  waitForFileSystems(): Promise<unknown> {
    return this.loaded.promise;
  }
}

function fileSystem(path: string, type: Persistence.PlatformFileSystem.PlatformFileSystemType):
    Persistence.PlatformFileSystem.PlatformFileSystem {
  return new Persistence.PlatformFileSystem.PlatformFileSystem(Platform.DevToolsPath.urlString`${path}`, type, false);
}

describeWithEnvironment('WorkspaceProjectFolders', () => {
  const Type = Persistence.PlatformFileSystem.PlatformFileSystemType;

  it('lists Workspace project folders only', () => {
    const manager = new FakeManager();
    manager.systems = [
      fileSystem(APP, Type.WORKSPACE_PROJECT),
      fileSystem('file:///work/overrides', Type.OVERRIDES),
      fileSystem('snippet://', Type.SNIPPETS),
      fileSystem(OTHER, Type.WORKSPACE_PROJECT),
    ];
    assert.deepEqual(new NetworkRules.ProjectFolders.WorkspaceProjectFolders(manager).folders(), [APP, OTHER]);
  });

  it('resolves Add folder to the added project folder, and to null for an Overrides folder or a cancel', async () => {
    const manager = new FakeManager();
    const folders = new NetworkRules.ProjectFolders.WorkspaceProjectFolders(manager);
    manager.next = fileSystem(APP, Type.WORKSPACE_PROJECT);
    assert.strictEqual(await folders.add(), APP);
    manager.next = fileSystem('file:///work/overrides', Type.OVERRIDES);
    assert.isNull(await folders.add());
    manager.next = null;
    assert.isNull(await folders.add());
  });

  it('reports added and removed folders and the first load until unsubscribed', async () => {
    const manager = new FakeManager();
    const listener = sinon.spy();
    const stop = new NetworkRules.ProjectFolders.WorkspaceProjectFolders(manager).observe(listener);
    const app = fileSystem(APP, Type.WORKSPACE_PROJECT);
    manager.dispatchEventToListeners(Persistence.IsolatedFileSystemManager.Events.FileSystemAdded, app);
    manager.dispatchEventToListeners(Persistence.IsolatedFileSystemManager.Events.FileSystemRemoved, app);
    sinon.assert.callCount(listener, 2);
    manager.loaded.resolve([]);
    await settle();
    sinon.assert.callCount(listener, 3);

    stop();
    manager.dispatchEventToListeners(Persistence.IsolatedFileSystemManager.Events.FileSystemAdded, app);
    sinon.assert.callCount(listener, 3);
  });

  it('does not report the first load after unsubscribing', async () => {
    const manager = new FakeManager();
    const listener = sinon.spy();
    const stop = new NetworkRules.ProjectFolders.WorkspaceProjectFolders(manager).observe(listener);
    stop();
    manager.loaded.resolve([]);
    await settle();
    sinon.assert.notCalled(listener);
  });

  for (const errorMessage of ['<selection cancelled>', '<permission denied>']) {
    it(`resolves Add folder to null when Chromium reports ${errorMessage}`, async () => {
      const frontendHost = Host.InspectorFrontendHost.InspectorFrontendHostInstance;
      const manager = new Persistence.IsolatedFileSystemManager.IsolatedFileSystemManager(
          Common.Settings.Settings.instance(), Common.Console.Console.instance());
      const addFileSystem = sinon.stub(frontendHost, 'addFileSystem').callsFake(() => {
        frontendHost.events.dispatchEventToListeners(
            Host.InspectorFrontendHostAPI.Events.FileSystemAdded, {errorMessage, fileSystem: null});
      });
      try {
        assert.isNull(await new NetworkRules.ProjectFolders.WorkspaceProjectFolders(manager).add());
        sinon.assert.calledOnceWithExactly(addFileSystem, '');
      } finally {
        addFileSystem.restore();
        manager.dispose();
      }
    });
  }
});
