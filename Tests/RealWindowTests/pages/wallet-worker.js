// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A payment app that Chromium can offer in its sheet and that refuses every payment.
addEventListener('canmakepayment', event => event.respondWith(true));
addEventListener('paymentrequest', event =>
  event.respondWith(Promise.reject(new Error('The test wallet never pays'))));
