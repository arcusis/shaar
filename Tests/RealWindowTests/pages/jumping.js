// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// With the option keeps-jumping, the clip jumps for two seconds each time it starts again by itself, and then plays
// from its start. A jump takes about 12 ms and the next one comes after 4, so the clip has almost never data. The
// key P starts the same jumps at once, and in the middle of them the page asks for its floating video itself. A
// second P closes that video.
const JUMPING_MS = 2000, NEXT_JUMP_MS = 4, ASKS_AFTER_MS = 500;
const PLACES = [3.9, 6.9];  // Just before a key frame, so that a jump there takes longest.
const TOO_MANY_TO_REPORT = ['seeking', 'seeked', 'waiting', 'playing'];
let jumping = null;

// Looks first whether the clip got data since the last look. Only a jump takes the data away again, so "withData"
// misses nothing. It counts the whole time between the two looks, which is too much rather than too little.
function jump(place) {
  const now = Date.now() - jumping.since;
  if (clip.readyState >= HTMLMediaElement.HAVE_CURRENT_DATA) jumping.withData.push([jumping.looked, now]);
  jumping.looked = now;
  jumping.jumps += 1;
  clip.currentTime = place;
}

function jumpAgain() {
  if (jumping.looked < JUMPING_MS) return jump(PLACES[jumping.jumps % PLACES.length]);
  clearInterval(jumping.timer);
  jumping.last = true;
  clip.currentTime = 0;
}

function startJumping() {
  jumping = { since: Date.now(), looked: 0, jumps: 0, withData: [], last: false, timer: setInterval(jumpAgain, NEXT_JUMP_MS) };
  report('jumping starts');
  jumpAgain();
}

function stopJumping() {
  const { looked, jumps, withData } = jumping;
  jumping = null;
  report('jumping ends', { ms: looked, jumps, withData });
}

function onSeek(event) {
  if (!jumping) return event.type === 'seeking' && startJumping();
  event.stopImmediatePropagation();
  if (event.type !== 'seeked') return;
  if (!jumping.last) jumpAgain();
  else if (!clip.seeking) stopJumping();
}

function askForVideo() {
  report('asks for its floating video');
  clip.requestPictureInPicture().catch(error => report('floating video refused', { message: String(error) }));
}

if (options === 'keeps-jumping') {
  for (const type of TOO_MANY_TO_REPORT) addEventListener(type, onSeek, true);
  addEventListener('keydown', event => {
    if (event.key !== 'p') return;
    if (document.pictureInPictureElement) return document.exitPictureInPicture();
    if (!jumping) startJumping();
    setTimeout(askForVideo, ASKS_AFTER_MS);
  });
}
