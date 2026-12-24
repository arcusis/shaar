// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Saves the word that saved_word.html sends, and says when it is done.
addEventListener('message', event => {
  event.waitUntil((async () => {
    await (await caches.open('worker')).put('/word', new Response(event.data));
    event.ports[0].postMessage('saved');
  })());
});
