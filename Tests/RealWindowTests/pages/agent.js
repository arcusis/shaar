// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

document.title = `Page ${pageName}`;
console.log('written-at-load');
Promise.reject(new Error('refused-at-load'));
// A request whose answer the page does not read never ends.
fetch('/agent-moved').then(answer => answer.text());
fetch('/agent-broken').catch(() => {});
new WebSocket(`ws://${location.host}/agent-socket`);
throw new Error('broken-at-load');
