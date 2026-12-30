// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawn } = require('node:child_process');
const root = path.resolve(__dirname, '../..');
require('./playwright-browsers.cjs');
const esbuild = require('esbuild');
const { chromium } = require('playwright');
const source = fs.readFileSync(path.join(root, 'Sources/InspectorScripts/InspectorPageScript.swift'), 'utf8');
const script = source.match(/static let install = #"""([\s\S]*?)"""#/)[1];
const styleSource = fs.readFileSync(path.join(root, 'Sources/InspectorScripts/InspectorStyleScript.swift'), 'utf8');
const styleScript = styleSource.match(/static let install = #"""([\s\S]*?)"""#/)[1];
const detailsSource = fs.readFileSync(path.join(root, 'Sources/InspectorScripts/InspectorDetailsScript.swift'), 'utf8');
const detailsScript = detailsSource.match(/static let install = #"""([\s\S]*?)"""#/)[1];
const diagnosticsSource = fs.readFileSync(path.join(root, 'Sources/InspectorScripts/InspectorDiagnosticsScript.swift'), 'utf8');
const diagnosticsScript = diagnosticsSource.match(/static let install = #"""([\s\S]*?)"""#/)[1];
const aiSource = fs.readFileSync(path.join(root, 'Sources/InspectorScripts/InspectorAICopyScript.swift'), 'utf8');
const aiScript = aiSource.match(/static let install = #"""([\s\S]*?)"""#/)[1];
const sourceScript = fs.readFileSync(path.join(root, 'Sources/InspectorScripts/InspectorSourceScript.swift'), 'utf8').match(/static let install = #"""([\s\S]*?)"""#/)[1];
const output = path.join(root, 'build/Verification/inspector-contracts.json');
fs.rmSync(output, { force: true });
let server, browser;

async function serve() {
  server = spawn(path.join(root, '.venv/bin/python'), [path.join(__dirname, 'server.py')], {
    cwd: root, stdio: ['ignore', 'pipe', 'inherit'],
  });
  console.log('Owned Inspector fixture PID ' + server.pid);
  return new Promise((resolve, reject) => {
    let buffer = '';
    const timer = setTimeout(() => reject(Error('Fixture startup timed out')), 15000);
    server.once('exit', code => { clearTimeout(timer); reject(Error('Fixture exited ' + code)); });
    server.stdout.on('data', chunk => {
      buffer += chunk;
      if (buffer.includes('\n')) { clearTimeout(timer); resolve(JSON.parse(buffer.split('\n')[0]).url); }
    });
  });
}

(async () => {
  const fixturePin = JSON.parse(fs.readFileSync(path.join(root, 'ThirdParty/InspectorFixtures/pin.json'), 'utf8'));
  for (const [file, expected] of Object.entries(fixturePin.sourceSHA256)) {
    assert.equal(require('node:crypto').createHash('sha256').update(fs.readFileSync(path.join(root, file))).digest('hex'), expected, 'Rebuild stale framework fixture: ' + file);
  }
  const url = await serve();
  browser = await chromium.launch({ headless: true });
  const page = await browser.newPage({ viewport: { width: 1100, height: 850 } });
  await page.goto(url);
  await page.evaluate(script);
  await page.evaluate(styleScript);
  const state = () => page.evaluate(() => globalThis.__shaarInspectorV2.read());
  const waitTag = tag => page.waitForFunction(tag => globalThis.__shaarInspectorV2.read().selection?.tag === tag, tag);
  await page.locator('#save').hover({ force: true });
  await waitTag('span');
  assert.equal((await state()).selection.locked, false);
  const overlay = await page.evaluate(() => globalThis.__shaarInspectorV2.overlay());
  assert.equal(overlay.painted, true);
  assert.deepEqual(overlay.colors, ['#f6b26b77', '#f8d87288', '#93c47d77', '#6fa8dc55']);
  assert.match(overlay.badge, /span#label .*×/);
  await page.evaluate(() => {
    document.getElementById('overlay-proof')?.remove();
    const plate = document.createElement('div');
    plate.id = 'overlay-proof';
    plate.style.cssText = 'position:fixed;left:8px;bottom:8px;width:340px;height:160px;background:#ffffff;z-index:5';
    const named = document.createElement('div');
    named.id = 'overlay-name';
    named.className = 'alpha bravo charlie delta echo';
    named.textContent = 'Named';
    named.style.cssText = 'position:absolute;left:16px;top:64px;width:200px;height:36px;background:#ffffff';
    plate.append(named);
    document.body.append(plate);
  });
  const readBadge = () => page.evaluate(() => globalThis.__shaarInspectorV2.overlay());
  await page.locator('#overlay-name').hover({ force: true });
  await page.waitForFunction(() => (globalThis.__shaarInspectorV2.overlay().badge || '').includes('div#overlay-name'));
  let named = await readBadge();
  assert.equal(named.painted, true);
  assert.equal(named.colors.length, 4);
  assert.match(named.badge, /div#overlay-name\.alpha\.bravo\.charlie\.delta \+1 +\d+(\.\d+)? × \d+/);
  assert.equal(named.badgeFill, 'dark');
  await page.evaluate(() => {
    const plate = document.getElementById('overlay-proof');
    const node = document.getElementById('overlay-name');
    plate.style.background = '#111111';
    node.style.background = '#111111';
  });
  await page.locator('#save').hover({ force: true });
  await page.locator('#overlay-name').hover({ force: true });
  await page.waitForFunction(() => globalThis.__shaarInspectorV2.overlay().badgeFill === 'light');
  named = await readBadge();
  assert.match(named.badge, /div#overlay-name\.alpha\.bravo\.charlie\.delta \+1/);
  assert.equal(named.badgeFill, 'light');
  await page.evaluate(() => document.getElementById('overlay-proof')?.remove());
  await page.locator('#save').hover({ force: true });
  await page.locator('#save').click({ force: true });
  assert.equal((await state()).selection.locked, true);
  assert.equal(await page.evaluate(() => window.clicked || 0), 0);
  await page.keyboard.press('ArrowUp');
  await waitTag('button');
  let selected = (await state()).selection;
  assert.deepEqual(selected.box.padding, ['10px', '20px', '10px', '20px']);
  assert.deepEqual(selected.box.border, ['2px', '2px', '2px', '2px']);
  assert.equal(selected.playwright, 'page.getByTestId("save")');
  assert.equal(await page.getByTestId('save').count(), 1);
  assert.equal(await page.evaluate(s => document.querySelectorAll(s).length, selected.css), 1);
  assert.equal(await page.evaluate(s => document.evaluate(s, document, null, XPathResult.ORDERED_NODE_SNAPSHOT_TYPE, null).snapshotLength, selected.xpath), 1);
  assert.equal(await page.evaluate(expression => eval(expression).id, selected.jsPath), 'save');
  const cdp = await page.context().newCDPSession(page);
  await cdp.send('DOM.enable');
  const doc = await cdp.send('DOM.getDocument');
  const { nodeId } = await cdp.send('DOM.querySelector', { nodeId: doc.root.nodeId, selector: '#save' });
  await cdp.send('CSS.enable');
  const matches = await cdp.send('CSS.getMatchedStylesForNode', { nodeId });
  const authored = matches.matchedCSSRules.find(row => row.rule.origin === 'regular').rule;
  const sourceURL = await page.evaluate(([selector, text]) => globalThis.__shaarInspectorStyles.sourceFor(selector, text), [authored.selectorList.text, authored.style.cssText]);
  assert.equal(sourceURL, url + '#style-1');
  await cdp.detach();
  let edited = await page.evaluate(id => globalThis.__shaarInspectorStyles.edit(id, 'padding', '30px', 'important'), selected.id);
  assert.equal(edited.ok, true);
  assert.equal(await page.locator('#save').evaluate(el => getComputedStyle(el).padding), '30px');
  assert.equal((await page.evaluate(() => globalThis.__shaarInspectorStyles.undo())).ok, true);
  assert.equal(await page.locator('#save').getAttribute('style'), null);
  const ruleEdit = await page.evaluate(({ id, selector, matchText }) => globalThis.__shaarInspectorStyles.editRule(id, selector, matchText, 'outline-offset', '3px', ''), {
    id: selected.id, selector: authored.selectorList.text, matchText: authored.style.cssText,
  });
  assert.equal(ruleEdit.ok, true);
  assert.equal(await page.locator('#save').evaluate(el => getComputedStyle(el).outlineOffset), '3px');
  const turnedOff = await page.evaluate(({ id, selector, matchText }) => globalThis.__shaarInspectorStyles.setEnabled(id, selector, matchText, 'outline-offset', false), {
    id: selected.id, selector: authored.selectorList.text, matchText: ruleEdit.matchText,
  });
  assert.equal(turnedOff.ok, true);
  assert.equal(await page.locator('#save').evaluate(el => getComputedStyle(el).outlineOffset), '0px');
  assert.equal((await page.evaluate(() => globalThis.__shaarInspectorStyles.mutedRows())).some(row => row.property === 'outline-offset'), true);
  const turnedOn = await page.evaluate(({ id, selector, matchText }) => globalThis.__shaarInspectorStyles.setEnabled(id, selector, matchText, 'outline-offset', true), {
    id: selected.id, selector: authored.selectorList.text, matchText: turnedOff.matchText,
  });
  assert.equal(turnedOn.ok, true);
  assert.equal(await page.locator('#save').evaluate(el => getComputedStyle(el).outlineOffset), '3px');
  const added = await page.evaluate(id => globalThis.__shaarInspectorStyles.addRule(id, '#save'), selected.id);
  assert.equal(added.ok, true);
  assert.match((await page.evaluate(id => globalThis.__shaarInspectorStyles.addRule(id, 'div{color:red}'), selected.id)).error, /Invalid selector/);
  while ((await page.evaluate(() => globalThis.__shaarInspectorStyles.undoDepth())) > 0) {
    assert.equal((await page.evaluate(() => globalThis.__shaarInspectorStyles.undo())).ok, true);
  }
  assert.equal(await page.locator('#save').evaluate(el => getComputedStyle(el).outlineOffset), '0px');
  assert.equal(await page.locator('#save').getAttribute('style'), null);
  assert.match((await page.evaluate(id => globalThis.__shaarInspectorStyles.edit(id, 'padding', 'invalid-css', ''), selected.id)).error, /support/);
  await page.keyboard.down('Alt');
  await page.locator('#next').hover({ force: true });
  await page.waitForFunction(() => globalThis.__shaarInspectorStyles.measurement() !== null);
  assert.equal((await page.evaluate(() => globalThis.__shaarInspectorStyles.measurement())).horizontal, 32);
  await page.keyboard.up('Alt');
  assert.equal(await page.evaluate(() => globalThis.__shaarInspectorStyles.measurement()), null);
  await page.keyboard.press('ArrowRight');
  assert.equal((await state()).selection.css, '#next');
  await page.keyboard.press('ArrowLeft');
  assert.equal((await state()).selection.css, '#save');
  await page.keyboard.press('ArrowDown');
  await waitTag('span');
  const parent = (await state()).selection.ancestors.find(n => n.label === 'main');
  await page.evaluate(id => globalThis.__shaarInspectorV2.choose(id), parent.id);
  await waitTag('main');
  await page.evaluate(() => globalThis.__shaarInspectorV2.pick());
  await page.locator('#transparent').click({ force: true });
  selected = (await state()).selection;
  assert.equal(selected.foreground.rgba[3], 0.5);
  assert.equal(selected.contrastLimit, null);
  await page.evaluate(() => globalThis.__shaarInspectorV2.pick());
  await page.locator('#gradient').click({ force: true });
  assert.match((await state()).selection.contrastLimit, /gradient/i);
  await page.evaluate(() => globalThis.__shaarInspectorV2.pick());
  const frame = page.frameLocator('#frame');
  await frame.locator('#nested').click({ force: true });
  selected = (await state()).selection;
  assert.equal(selected.frames.length, 1);
  assert.match(selected.playwright, /frameLocator/);
  assert.equal(await page.evaluate(expression => eval(expression).id, selected.jsPath), 'nested');
  await page.evaluate(() => { document.querySelector('#frame').src = '/inspector-frame?reload=1'; });
  await frame.locator('#nested').waitFor();
  await page.evaluate(() => globalThis.__shaarInspectorV2.pick());
  await frame.locator('#nested').click({ force: true });
  assert.equal((await state()).selection.frames.length, 1);
  selected = (await state()).selection;
  assert.equal((await page.evaluate(id => globalThis.__shaarInspectorStyles.edit(id, 'color', 'red', ''), selected.id)).ok, true);
  await frame.locator('#nested').evaluate(el => { el.style.color = 'blue'; });
  assert.match((await page.evaluate(() => globalThis.__shaarInspectorStyles.undo())).error, /Page styles changed/);
  assert.equal(await frame.locator('#nested').evaluate(el => el.style.color), 'blue');
  await page.keyboard.press('Escape');
  assert.equal((await state()).closed, true);
  assert.equal(await page.locator('[data-shaar-inspector]').count(), 0);
  await page.goto(new URL('/inspector-components', url).href);
  await page.locator('#react-counter').waitFor();
  await page.locator('#vue-counter').waitFor();
  await page.evaluate(script);
  await page.evaluate(styleScript);
  await page.evaluate(detailsScript);
  await page.evaluate(() => globalThis.mountInspectorSvelte());
  await page.locator('#svelte-counter').waitFor();
  const componentData = () => page.evaluate(() => {
    const tree = globalThis.__shaarInspectorDetails.components();
    return { tree, data: globalThis.__shaarInspectorDetails.componentData(tree.selected) };
  });
  const pick = async selector => {
    await page.evaluate(() => globalThis.__shaarInspectorV2.pick());
    await page.locator(selector).click({ force: true });
    await page.waitForFunction(id => {
      const element = globalThis.__shaarInspectorV2.element();
      return (element?.id === id || element?.closest('svg')?.id === id) && globalThis.__shaarInspectorV2.read().selection.locked;
    }, selector.slice(1));
  };
  await pick('#react-counter');
  let component = await componentData();
  assert.equal(component.tree.framework, 'React');
  assert.equal(component.data.name, 'ReactCounter');
  await page.evaluate(aiScript);
  await page.evaluate(sourceScript);
  const reactSource = await page.evaluate(() => __shaarInspectorSource.resolve());
  assert.match(reactSource.source, /ReactCounter\.jsx:8:3/);
  assert.equal(reactSource.component, 'ReactCounter');
  const reactContext = await page.evaluate(() => __shaarInspectorCopy.context(__shaarInspectorV2.read().selection.id));
  assert(reactContext.components.some(name=>name.includes('ReactCounter')));

  assert.equal(JSON.parse(component.data.props).label, 'React counter');
  assert.equal(JSON.parse(component.data.props).accessorProbe.danger, '[Accessor]');
  assert.equal(JSON.parse(component.data.props).accessorProbe.self, '[Circular]');
  assert.equal(await page.evaluate(() => globalThis.inspectorGetterCalls || 0), 0);
  assert.equal(JSON.parse(component.data.hooks)[0].value, 2);
  assert.match(component.data.source, /ReactCounter.jsx:8:3/);
  await page.locator('#react-counter').click();
  await page.waitForFunction(() => document.querySelector('#react-counter').textContent.endsWith(': 3'));
  component = await componentData();
  assert.equal(JSON.parse(component.data.hooks)[0].value, 3);
  await page.keyboard.press('Tab');
  assert.equal(await page.evaluate(() => document.activeElement.id), 'vue-counter');
  await pick('#vue-counter');
  component = await componentData();
  assert.equal(component.tree.framework, 'Vue');
  assert.equal(component.data.name, 'VueCounter');
  const vueContext = await page.evaluate(() => __shaarInspectorCopy.context(__shaarInspectorV2.read().selection.id));
  const vueSource = await page.evaluate(() => __shaarInspectorSource.resolve());
  assert.equal(vueSource.source, '/inspector-source/vue.js');
  assert.equal(vueSource.component, 'VueCounter');
  assert(vueContext.components.some(name=>name.includes('VueCounter')));

  assert.equal(JSON.parse(component.data.state).data.count, 3);
  await page.locator('#vue-counter').click();
  await page.waitForFunction(() => document.querySelector('#vue-counter').textContent.endsWith(': 4'));
  assert.equal(JSON.parse((await componentData()).data.state).data.count, 4);
  assert.equal((await page.evaluate(() => globalThis.__shaarInspectorDetails.accessibility())).tabOrder, 2);
  await pick('#svelte-counter');
  component = await componentData();
  assert.equal(component.tree.framework, 'Svelte');
  assert.equal(component.data.name, 'InspectorCounter');
  const svelteContext = await page.evaluate(() => __shaarInspectorCopy.context(__shaarInspectorV2.read().selection.id));
  assert.match(svelteContext.source,/InspectorCounter.svelte/);

  assert.equal(JSON.parse(component.data.props).label, 'Svelte counter');
  assert.equal(JSON.parse(component.data.state).count, 4);
  assert.match(component.data.source, /InspectorCounter.svelte:9:1/);
  await page.locator('#svelte-counter').click();
  await page.waitForFunction(() => document.querySelector('#svelte-counter').textContent.endsWith(': 5'));
  assert.equal(JSON.parse((await componentData()).data.state).count, 5);
  await pick('#svelte-child-one');
  component = await componentData();
  assert.equal(component.data.name, 'InspectorChild');
  assert.equal(component.data.state, 'null');
  assert.match(component.data.note, /source metadata only/);
  await pick('#asset');
  let asset = (await page.evaluate(() => globalThis.__shaarInspectorDetails.assets())).images[0];
  assert.equal(asset.naturalWidth, 64);
  assert.equal(asset.naturalHeight, 48);
  assert.equal(asset.renderedWidth, 128);
  assert.equal(asset.renderedHeight, 96);
  await pick('#vector');
  assert.match((await page.evaluate(() => globalThis.__shaarInspectorDetails.assets())).svg, /<svg.*Fixture vector/);
  await pick('#missing-alt');
  assert.match((await page.evaluate(() => globalThis.__shaarInspectorDetails.accessibility())).warnings.join(' '), /no alt/);
  await pick('#hidden-focus');
  assert.match((await page.evaluate(() => globalThis.__shaarInspectorDetails.accessibility())).warnings.join(' '), /hidden from the accessibility tree/);
  let duplicateSource = false;
  await page.route('**/source-map-fixture.js*', route => {
    if (route.request().url().endsWith('.map')) {
      const sources = duplicateSource ? ['/src/Mapped.tsx', '/src/Other.tsx'] : ['/src/Mapped.tsx'];
      return route.fulfill({ contentType: 'application/json', body: JSON.stringify({version:3,sources,sourcesContent:sources.map(() => '<button id="mapped">Mapped</button>'),names:[],mappings:''}) });
    }
    return route.fulfill({ contentType: 'application/javascript', body: 'window.mappedLoaded=true;\n//# sourceMappingURL=source-map-fixture.js.map' });
  });
  await page.evaluate(() => {
    const button = document.createElement('button'); button.id = 'mapped'; button.textContent = 'Mapped'; document.body.append(button);
    const script = document.createElement('script'); script.src = '/source-map-fixture.js'; document.body.append(script);
  });
  await page.waitForFunction(() => window.mappedLoaded);
  await pick('#mapped');
  assert.equal((await page.evaluate(() => __shaarInspectorSource.resolve())).source, '/src/Mapped.tsx:1');
  duplicateSource = true;
  assert.equal((await page.evaluate(() => __shaarInspectorSource.resolve())).source, '', 'Ambiguous source map must not guess');
  await page.keyboard.press('Escape');
  assert.equal((await state()).closed, true);

  await page.evaluate(diagnosticsScript);
  const technologies = await page.evaluate(() => globalThis.__shaarBugReportV1.tech());
  assert(technologies.some(row => row.name === 'React'));
  assert(technologies.some(row => row.name === 'Vue'));
  await page.goto(new URL('/inspector-tools', url).href);
  assert.equal(await page.evaluate(() => !!globalThis.__shaarBugReportV1), false, 'No implicit diagnostics');
  await page.evaluate(script);
  await page.evaluate(() => globalThis.__shaarInspectorV2.suspend(true));
  await page.locator('#performance-input').click();
  assert.equal(await page.evaluate(() => window.clicked), 1, 'Page mode passes trusted input');
  await page.keyboard.press('Escape');
  assert.equal((await state()).closed, false, 'Page mode does not steal Escape');
  await page.evaluate(() => {
    window.originalXHROpen = XMLHttpRequest.prototype.open;
    window.originalXHRSend = XMLHttpRequest.prototype.send;
  });
  await page.evaluate(diagnosticsScript);
  await page.evaluate(() => { window.firstDiagnostics = globalThis.__shaarBugReportV1; });
  await page.evaluate(diagnosticsScript);
  assert.equal(await page.evaluate(() => globalThis.__shaarBugReportV1 === window.firstDiagnostics),
    true, 'Idempotent installation');
  assert.equal(await page.evaluate(() =>
    fetch === window.originalFetch && console.error === window.originalConsoleError &&
    XMLHttpRequest.prototype.open === window.originalXHROpen &&
    XMLHttpRequest.prototype.send === window.originalXHRSend
  ), true, 'Native recording leaves page functions untouched');
  await page.evaluate(async () => {
    let reads = 0;
    const value = { get secret() { reads++; return 'secret'; } };
    console.error('diagnostics-error', value);
    if (reads) throw Error('Console collector invoked getter');
    await (await fetch('/inspector-slow?contract', { headers: { Authorization: 'Bearer fixture' } })).text();
    await new Promise((resolve, reject) => {
      const xhr = new XMLHttpRequest(); xhr.open('GET', '/inspector-slow?xhr');
      xhr.onload = resolve; xhr.onerror = reject; xhr.send();
    });
    const api = globalThis.__shaarBugReportV1;
    if (!api.storage('local').items.some(row => row.key === 'inspector-key')) throw Error('Storage not read');
    if (!api.writeStorage('local', 'new-key', 'changed').ok) throw Error('Storage not written');
    if (api.readStorage('local', 'new-key').value !== 'changed') throw Error('Full value not read');
    api.writeStorage('local', 'new-key', null);
    if (localStorage.getItem('new-key') !== null) throw Error('Storage not deleted');
    api.writeStorage('session', 'session-key', 'edited');
    if (sessionStorage.getItem('session-key') !== 'edited') throw Error('Session storage not edited');
    if (!api.writeStorage('local', '', 'empty key').ok) throw Error('Empty storage key rejected');
    if (!api.writeStorage('local', 'big', 'x'.repeat(262145)).error) throw Error('Oversized storage accepted');
  });
  await page.waitForFunction(() => globalThis.__shaarBugReportV1.snapshot().resources.length >= 3);
  const diagnostics = await page.evaluate(() => globalThis.__shaarBugReportV1.snapshot());
  assert.equal('console' in diagnostics, false, 'Console stays in the native recording');
  assert.equal('network' in diagnostics, false, 'Request headers stay in the native recording');
  assert(!JSON.stringify(diagnostics).includes('Bearer fixture'));
  assert(diagnostics.resources.some(row => row.url.includes('?contract') && row.initiator === 'fetch' && row.status === 200));
  assert(diagnostics.resources.some(row => row.url.includes('?xhr') && row.initiator === 'xmlhttprequest' && row.status === 200));
  assert((await page.evaluate(() => globalThis.__shaarBugReportV1.tech())).some(row => row.source === 'Claimed generator metadata'));
  assert.equal(await page.evaluate(() => {
    globalThis.__shaarBugReportV1.dispose();
    return fetch === window.originalFetch && console.error === window.originalConsoleError && !globalThis.__shaarBugReportV1;
  }), true, 'Close removes diagnostics without changing page functions');
  await page.evaluate(() => { globalThis.__shaarInspectorV2.suspend(false); globalThis.__shaarInspectorV2.pick(); });
  await page.locator('#performance-input').click({ force: true });
  assert.equal((await state()).selection.locked, true, 'Element mode resumes picking');
  assert.equal(await page.evaluate(() => window.clicked), 1, 'Element mode intercepts lock click');
  await page.evaluate(() => globalThis.__shaarInspectorV2.stop());

  await page.goto(new URL('/inspector-ai?token=private-query#private-fragment', url).href);
  await page.evaluate(script);
  await page.evaluate(detailsScript);
  await page.evaluate(sourceScript);
  await page.locator('#ai-save').click({ force: true });
  await page.keyboard.press('ArrowUp');
  await page.evaluate(aiScript);
  const ai = await page.evaluate(() => {
    const picker = globalThis.__shaarInspectorV2, api = globalThis.__shaarInspectorCopy;
    const id = picker.read().selection.id, context = api.context(id);
    const token = api.begin(id);
    if (getComputedStyle(document.querySelector('#ai-password')).visibility !== 'hidden') throw Error('Password was not hidden');
    if (!document.querySelector('[data-shaar-copy-mask]')) throw Error('Screenshot mask missing');
    if (api.end('wrong-token')) throw Error('Foreign mask token accepted');
    if (!api.end(token)) throw Error('Mask cleanup failed');
    if (document.querySelector('#ai-password').hasAttribute('style')) throw Error('Original inline style was not restored');
    const scrubbed = api.sanitize({message:'input-private-fixture textarea-private-fixture password-private-fixture'});
    return {context,scrubbed};
  });
  const aiText = JSON.stringify(ai);
  for (const secret of ['password-private-fixture','input-private-fixture','textarea-private-fixture','selected-private-fixture','private-query','private-fragment']) assert(!aiText.includes(secret), secret + ' leaked into AI context');
  assert.match(ai.context.text, /Public nearby context/);
  assert.match(ai.context.domPath, /html:nth-of-type/);
  assert.equal(ai.context.accessibleName, '', 'A section must not inherit its entire text as an accessible name');
  await page.locator('#ai-card').evaluate(node => {
    node.setAttribute('data-source-file', '/src/AccountCard.tsx');
    node.setAttribute('data-source-line', '41');
  });
  assert.equal((await page.evaluate(() => __shaarInspectorSource.resolve())).source, '/src/AccountCard.tsx:41');
  await page.locator('#ai-card').evaluate(node => {
    node.removeAttribute('data-source-file');
    node.removeAttribute('data-source-line');
  });
  assert.equal(await page.evaluate(() => {
    const p=__shaarInspectorV2;p.highlightEdge('padding',1);
    const edge=p.edgeHighlight();if(!edge.painted||edge.active.region!=='padding'||edge.active.index!==1)throw Error('Requested spacing edge was not highlighted');
    p.suspend(true);if(p.edgeHighlight().painted)throw Error('Page mode retained a spacing highlight');
    p.suspend(false);p.highlightEdge('margin',0);p.highlightEdge(null,0);return !p.edgeHighlight().painted;
  }), true, 'Spacing edge highlight and cleanup');
  await page.evaluate(() => {
    const picker=__shaarInspectorV2,api=__shaarInspectorCopy,token=api.begin(picker.read().selection.id);
    const input=document.createElement('input'); input.value='late-private-control';picker.element().append(input);
    if(api.end(token)!==false)throw Error('A newly inserted form control did not invalidate capture');
    if(document.querySelector('[data-shaar-copy-mask]'))throw Error('Invalidated capture left a mask behind');
    input.remove();
  });

  const maskToken = await page.evaluate(() => { const p=__shaarInspectorV2; return __shaarInspectorCopy.begin(p.read().selection.id); });
  await page.evaluate(() => __shaarInspectorV2.visible(false));
  await page.locator('#ai-card').screenshot({path:path.join(root,'build/inspector-ai-mask-headless.png')});
  await page.evaluate(token=>{__shaarInspectorCopy.end(token);__shaarInspectorV2.visible(true);},maskToken);

  await page.evaluate(() => { const picker = globalThis.__shaarInspectorV2; picker.pick(); });
  await page.locator('#ai-password').click({ force: true });
  const protectedContext = await page.evaluate(() => globalThis.__shaarInspectorCopy.context(globalThis.__shaarInspectorV2.read().selection.id));
  assert.equal(protectedContext.protected, true);
  assert.equal(protectedContext.text, '');
  const quality = await page.evaluate(id => {
    const p=__shaarInspectorV2,api=__shaarInspectorCopy,node=document.querySelector('#ai-card');
    node.removeAttribute('id');node.className='via-canvas p-4 flex';node.setAttribute('data-testid','account-card');node.setAttribute('data-qa','authored-card');
    node.__reactFiber$quality={type:function bt(){},return:{type:function ProductCard(){},_debugSource:{fileName:'/src/ProductCard.tsx'},return:null}};
    p.choose(id);let context=api.context(id);
    if(context.selector!=='[data-testid=account-card]'||document.querySelectorAll(context.selector).length!==1)throw Error('Stable unique test selector was not preferred');
    if(context.components.join()!=='React: ProductCard')throw Error('Nearest readable component was not selected');
    node.setAttribute('aria-label','Account details');const authored=api.context(id).accessibleName;
    node.removeAttribute('aria-label');
    const duplicate=document.createElement('div');duplicate.setAttribute('data-testid','account-card');document.body.append(duplicate);
    p.choose(id);context=api.context(id);
    if(context.selector!=='[data-qa=authored-card]'||document.querySelectorAll(context.selector).length!==1)throw Error('Duplicate selector was emitted');
    node.removeAttribute('data-testid');node.removeAttribute('data-qa');p.choose(id);context=api.context(id);
    if(context.selector.includes('.via-canvas')||context.selector.includes('.flex')||document.querySelectorAll(context.selector).length!==1)throw Error('Utility class selector was emitted');
    duplicate.remove();return {authored,empty:context.accessibleName};
  }, ai.context.id);
  assert.equal(quality.authored, 'Account details');
  assert.equal(quality.empty, '');
  const react19Synthetic = await page.evaluate(async () => {
    const picker = globalThis.__shaarInspectorV2;
    const details = globalThis.__shaarInspectorDetails;
    const sourceApi = globalThis.__shaarInspectorSource;
    const copyApi = globalThis.__shaarInspectorCopy;
    const el = document.createElement('div');
    el.id = 'react19-synthetic';
    el.textContent = 'React 19 synthetic';
    el.style.cssText = 'position:fixed;left:16px;top:16px;width:120px;height:32px;';
    document.body.append(el);
    const validStack = [
      'Error: react-stack-top-frame',
      '    at jsxDEV (http://inspector.localhost/react-jsx-dev.js:12:3)',
      '    at eval (<anonymous>:1:1)',
      '    at data:text/javascript,ignored:1:1',
      '    at node:internal/modules:1:1',
      '    at React19Card (http://inspector.localhost/src/React19Card.jsx?t=99:42:7)',
      '    at react_stack_bottom_frame (http://inspector.localhost/react-dom.js:900:10)',
    ].join('\n');
    const unknownOwnerStack = [
      'Error: react-stack-top-frame',
      '    at UnknownOwner (http://inspector.localhost/react.development.js:15:9)',
      '    at react_stack_bottom_frame (http://inspector.localhost/react-dom.development.js:900:10)',
    ].join('\n');
    const hostStack = [
      'Error: react-stack-top-frame',
      '    at createElement (http://inspector.localhost/react.development.js:20:5)',
      '    at HostFallbackCard (http://inspector.localhost/src/HostFallbackCard.jsx?t=99#frag:18:4)',
      '    at react_stack_bottom_frame (http://inspector.localhost/react-dom.development.js:900:10)',
    ].join('\n');
    const inspectFiber = async fiber => {
      el.__reactFiber$react19 = fiber;
      if (!picker.select(el)) throw Error('Failed to select synthetic React 19 element');
      const tree = details.components();
      const data = details.componentData(tree.selected);
      const resolved = await sourceApi.resolve();
      const meta = picker.copyMetadata();
      const context = copyApi.context(picker.read().selection.id);
      return { tree, data, resolved, meta, context };
    };
    try {
      const valid = await inspectFiber({
        type: 'div',
        return: { type: function React19Card() {}, _debugStack: { stack: validStack }, return: null },
      });
      const unknown = await inspectFiber({
        type: 'div',
        return: { type: function UnknownCard() {}, _debugStack: { stack: unknownOwnerStack }, return: null },
      });
      const hostFallback = await inspectFiber({
        type: 'div',
        _debugStack: { stack: hostStack },
        return: { type: function HostFallbackCard() {}, _debugStack: { stack: unknownOwnerStack }, return: null },
      });
      const precedence = await inspectFiber({
        type: 'div',
        return: {
          type: function LegacyPrecedenceCard() {},
          _debugSource: { fileName: '/src/LegacyPrecedenceCard.jsx', lineNumber: 7, columnNumber: 2 },
          _debugStack: { stack: validStack },
          return: null,
        },
      });
      return { valid, unknown, hostFallback, precedence };
    } finally {
      delete el.__reactFiber$react19;
      el.remove();
    }
  });
  assert.equal(react19Synthetic.valid.data.source, 'http://inspector.localhost/src/React19Card.jsx:42:7');
  assert.equal(react19Synthetic.valid.resolved.source, 'http://inspector.localhost/src/React19Card.jsx:42:7');
  assert.equal(react19Synthetic.valid.meta.component.source, 'http://inspector.localhost/src/React19Card.jsx');
  assert.equal(react19Synthetic.valid.context.source, 'http://inspector.localhost/src/React19Card.jsx');
  assert.equal(react19Synthetic.unknown.data.source, null);
  assert.equal(react19Synthetic.unknown.meta.component.source, null);
  assert.equal(react19Synthetic.unknown.context.source, '');
  assert.equal(react19Synthetic.hostFallback.data.source, 'http://inspector.localhost/src/HostFallbackCard.jsx:18:4');
  assert.equal(react19Synthetic.hostFallback.resolved.source, 'http://inspector.localhost/src/HostFallbackCard.jsx:18:4');
  assert.equal(react19Synthetic.hostFallback.meta.component.source, 'http://inspector.localhost/src/HostFallbackCard.jsx');
  assert.equal(react19Synthetic.hostFallback.context.source, 'http://inspector.localhost/src/HostFallbackCard.jsx');
  assert.equal(react19Synthetic.precedence.data.source, '/src/LegacyPrecedenceCard.jsx:7:2');
  assert.equal(react19Synthetic.precedence.resolved.source, '/src/LegacyPrecedenceCard.jsx:7:2');
  assert.equal(react19Synthetic.precedence.meta.component.source, '/src/LegacyPrecedenceCard.jsx');
  assert.equal(react19Synthetic.precedence.context.source, '/src/LegacyPrecedenceCard.jsx');

  await page.evaluate(() => { const p = globalThis.__shaarInspectorV2; p.stop(); if(globalThis.__shaarInspectorCopy) throw Error('Copy collector survived Inspector close'); });

  const reactMajor = Number(JSON.parse(fs.readFileSync(require.resolve('react/package.json'), 'utf8')).version.split('.')[0]);
  const liveReactBundle = (await esbuild.build({
    stdin: {
      contents: [
        "import React from 'react';",
        "import { createRoot } from 'react-dom/client';",
        "import { ReactCounter } from './fixtures/ReactCounter.jsx';",
        "createRoot(document.querySelector('#react-live-root')).render(React.createElement(ReactCounter, { label: 'Live React counter' }));",
      ].join('\n'),
      resolveDir: __dirname,
      sourcefile: 'inspector-react-live-entry.js',
      loader: 'js',
    },
    bundle: true,
    write: false,
    format: 'iife',
    target: 'chrome155',
    keepNames: true,
    define: { 'process.env.NODE_ENV': '"development"' },
  })).outputFiles[0].text;
  await page.route('**/inspector-react-live*', route => {
    const requestURL = new URL(route.request().url());
    if (requestURL.pathname.endsWith('.js')) {
      return route.fulfill({ contentType: 'application/javascript', body: liveReactBundle });
    }
    return route.fulfill({
      contentType: 'text/html; charset=utf-8',
      body: '<!doctype html><html><body><div id="react-live-root"></div><script src="/inspector-react-live.js?t=19"></script></body></html>',
    });
  });
  await page.goto(new URL('/inspector-react-live', url).href);
  await page.locator('#react-counter').waitFor();
  await page.evaluate(script);
  await page.evaluate(detailsScript);
  await page.evaluate(sourceScript);
  await page.evaluate(aiScript);
  const liveReact = await page.evaluate(async () => {
    const el = document.querySelector('#react-counter');
    if (!globalThis.__shaarInspectorV2.select(el)) throw Error('Failed to select live React counter');
    const tree = globalThis.__shaarInspectorDetails.components();
    const data = globalThis.__shaarInspectorDetails.componentData(tree.selected);
    const resolved = await globalThis.__shaarInspectorSource.resolve();
    const meta = globalThis.__shaarInspectorV2.copyMetadata();
    const context = globalThis.__shaarInspectorCopy.context(globalThis.__shaarInspectorV2.read().selection.id);
    return { tree, data, resolved, meta, context };
  });
  assert.equal(liveReact.tree.framework, 'React');
  assert.equal(liveReact.data.name, 'ReactCounter');
  assert.equal(JSON.parse(liveReact.data.props).label, 'Live React counter');
  assert.equal(JSON.parse(liveReact.data.hooks)[0].value, 2);
  assert.equal(liveReact.resolved.component, 'ReactCounter');
  assert.equal(liveReact.meta.component.name, 'ReactCounter');
  assert(liveReact.context.components.some(name => name.includes('ReactCounter')));
  if (reactMajor >= 19) {
    assert.match(liveReact.data.source, /\/inspector-react-live\.js:\d+:\d+$/);
    assert(!liveReact.data.source.includes('?'), 'Query string must be stripped from _debugStack source');
    assert.match(liveReact.resolved.source, /\/inspector-react-live\.js:\d+:\d+$/);
    assert.match(liveReact.meta.component.source, /\/inspector-react-live\.js$/);
    assert.match(liveReact.context.source, /\/inspector-react-live\.js$/);
  } else {
    assert.match(liveReact.data.source, /ReactCounter\.jsx:8:3$/);
    assert.match(liveReact.resolved.source, /ReactCounter\.jsx:8:3$/);
    assert.equal(liveReact.meta.component.source, '/inspector-source/ReactCounter.jsx');
    assert.equal(liveReact.context.source, '/inspector-source/ReactCounter.jsx');
  }
  await page.evaluate(() => globalThis.__shaarInspectorV2.stop());
  await page.unroute('**/inspector-react-live*');
  fs.mkdirSync(path.dirname(output), { recursive: true });
  fs.writeFileSync(output, JSON.stringify({
    passed: true, headless: true, browserVersion: browser.version(),
    sourceSHA256: require('node:crypto').createHash('sha256').update(source).digest('hex'),
    styleSourceSHA256: require('node:crypto').createHash('sha256').update(styleSource).digest('hex'),
    detailsSourceSHA256: require('node:crypto').createHash('sha256').update(detailsSource).digest('hex'),
    aiSourceSHA256: require('node:crypto').createHash('sha256').update(aiSource).digest('hex'),
    sourceScriptSHA256: require('node:crypto').createHash('sha256').update(sourceScript).digest('hex'),
    diagnosticsSourceSHA256: require('node:crypto').createHash('sha256').update(diagnosticsSource).digest('hex'),
    frameworks: JSON.parse(fs.readFileSync(path.join(root, 'ThirdParty/InspectorFixtures/pin.json'), 'utf8')),
    checks: ['hover regions', 'lock interception', 'arrow navigation', 'breadcrumb', 'unique CSS/XPath/JS/Playwright', 'CSS edit and exact undo', 'CSS validation', 'Option measurement and release', 'conflicting page edit preserves page changes', 'alpha precision', 'gradient limit', 'same-origin iframe', 'iframe reload listeners', 'Escape cleanup', 'Page mode passes input', 'Actual runtime technology markers', 'Bounded console without getters', 'fetch and XHR recording', 'Local/session storage CRUD', 'Collector restoration', 'AI context and form privacy', 'Private screenshot mask restoration', 'React Vue Svelte AI context', 'React Vue source actions', 'source attribute and unique source map', 'React 19 _debugStack and live React bundle'],
  }, null, 2));
  console.log('Passed Inspector renderer contracts.');
})().catch(error => { console.error(error); process.exitCode = 1; }).finally(async () => {
  await browser?.close();
  if (server) { console.log('Stopping owned Inspector fixture PID ' + server.pid); server.kill('SIGTERM'); }
});
