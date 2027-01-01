# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Run the Chromium isolated-world media script against deterministic players."""

from pathlib import Path
import json
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/media/shaar_media.cc"
FIXTURE = """
const assert = require('node:assert/strict');
const navigator = {};
class HTMLMediaElement extends EventTarget {
  playbackRate = 1;
  static HAVE_CURRENT_DATA = 2;
  currentSrc = 'fixture';
  readyState = 4;
  currentTime = 40;
  paused = false;
  ended = false;
  seeking = false;
  muted = false;
  volume = 1;
  duration = 100;
  played = {length: 0};
  seekable = {length: 1};
  pause() { this.paused = true; }
  play() { this.paused = false; return Promise.resolve(); }
}
class HTMLAudioElement extends HTMLMediaElement {}
class HTMLVideoElement extends HTMLMediaElement {
  constructor(width) {
    super();
    this.videoWidth = this.videoHeight = width;
  }
  requestPictureInPicture() {
    if (this.denied) return Promise.reject(new Error('denied'));
    document.pictureInPictureElement = this;
    return Promise.resolve();
  }
}
const song = new HTMLAudioElement();
const clip = new HTMLVideoElement(640);
const preview = new HTMLVideoElement(1920);
preview.muted = true;
const document = {
  elements: [preview, song],
  querySelectorAll() { return this.elements; },
  pictureInPictureEnabled: true,
  pictureInPictureElement: null,
  exitPictureInPicture() {
    this.pictureInPictureElement = null;
    return Promise.resolve();
  }
};
let now = 0;
const timers = new Map();
function setTimeout(callback, delay) {
  timers.set(callback, now + delay);
}
function advance(ms) {
  now += ms;
  for (const [callback, deadline] of timers) {
    if (deadline > now) continue;
    timers.delete(callback);
    callback();
  }
}
const run = new Function('document', 'HTMLMediaElement', 'HTMLAudioElement', 'HTMLVideoElement',
  'navigator', 'setTimeout', 'command', 'value', 'ticket', 'probe', 'probePiP', 'debug', 'ownerID',
  'videoOnly', 'audioStart', 'return (()=>{' + BODY);
let ticket = 0, ownerID = 0, videoOnly = false, audioStart = 0;
function command(id, value = 0, probe = false, probePiP = false) {
  const result = run(document, HTMLMediaElement, HTMLAudioElement, HTMLVideoElement, navigator,
                     setTimeout, id, value, ++ticket, probe, probePiP, false, ownerID, videoOnly,
                     audioStart);
  if (id < 0) ownerID = result?.elementID ?? 0;
  return result;
}
async function outcome(id) {
  assert.equal(command(id), 2);
  const request = ticket;
  assert.equal(poll(request), 2);
  await Promise.resolve();
  return poll(request);
}
"""


class MediaScriptTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        source = SOURCE.read_text()
        cls.body = source.split('const std::string body = R"JS(', 1)[1].split(')JS";', 1)[0]
        # Run the actual isolated-world reader too. Its C++ string concatenation
        # is valid JS once the ticket interpolation is supplied by the fixture.
        reader = source.split("void CheckOutcome()", 1)[1].split("const std::string script =", 1)[1]
        expression = reader.split("frame->ExecuteJavaScriptInIsolatedWorld", 1)[0]
        cls.reader = expression.strip().removesuffix(";").replace("std::to_string(ticket)", "ticket")

    def check(self, code):
        script = "const BODY=" + json.dumps(self.body) + ";\n"
        script += f"const poll = ticket => require('node:vm').runInThisContext({self.reader});\n" + FIXTURE
        script += "(async () => {\n" + code + "\n})().catch(e => {console.error(e); process.exitCode=1;});"
        subprocess.run(["node", "-"], input=script, text=True, check=True, timeout=10)

    def test_floating_seeks_only_target_the_current_video(self):
        self.check("""
          document.elements = [song, clip];
          document.pictureInPictureElement = clip;
          const sample = command(-1);
          assert.equal(sample.position.duration, 100);
          assert.equal(sample.position.position, 40);
          clip.currentTime = 41;
          assert.equal(command(-1).position.position, 40);
          assert.equal(command(18, 7), 1);
          clip.dispatchEvent(new Event('seeking'));
          assert.equal(command(-1).position.position, 7);
          assert.equal(song.currentTime, 40);
          clip.pause();
          assert.equal(command(-1).position.rate, 0);
          document.pictureInPictureElement = null;
          assert.equal(command(18, 12), 0);
          assert.equal(clip.currentTime, 7);
        """)

    def test_preloads_in_new_document_do_not_resurrect_a_paused_player(self):
        self.check("""
          document.elements = [song, clip];
          song.paused = clip.paused = true;
          assert.equal(command(-1), null);
          song.paused = false;
          assert.equal(command(-1).hasVideo, false);
          song.paused = true;
          assert.equal(command(-1).playbackState, 'paused');
          document.elements = [clip];
          assert.equal(command(-1), null);
          clip.played.length = 1;
          assert.equal(command(-1).playbackState, 'paused');
        """)

    def test_music_retains_seek_volume_and_pause_over_larger_muted_preview(self):
        self.check("""
          assert.equal(command(-1).hasVideo, false);
          assert.equal(command(5, 10), 1);
          assert.equal(song.currentTime, 50);
          assert.equal(preview.currentTime, 40);
          assert.equal(command(8, 0.4), 1);
          assert.equal(song.volume, 0.4);
          assert.equal(preview.volume, 1);
          assert.equal(preview.muted, true);
          assert.equal(command(1), 1);
          assert.equal(song.paused, true);
          assert.equal(preview.paused, false);
          document.elements = [];
          assert.equal(command(-1), null);
          assert.equal(command(8, 1), 0);
        """)

    def test_audible_video_wins_and_existing_pip_is_never_replaced(self):
        self.check("""
          document.elements = [preview, clip];
          assert.equal(command(-1).videoWidth, 640);
          assert.equal(await outcome(12), 1);
          assert.equal(document.pictureInPictureElement, clip);
          assert.equal(command(12), 0);
          document.elements = [song];
          assert.equal(command(-1).pipVideoState, 'inPictureInPicture');
          assert.equal(command(11, -10), 1);
          assert.equal(clip.currentTime, 30);
          assert.equal(song.currentTime, 40);
          assert.equal(await outcome(13), 1);
          assert.equal(document.pictureInPictureElement, null);
        """)

    def test_looping_video_can_open_while_it_returns_to_the_start(self):
        self.check("""
          document.elements = [clip];
          command(-1);
          clip.readyState = 1;
          clip.seeking = true;
          const sample = command(-1);
          assert.equal(sample.hasVideo, true);
          assert.equal(sample.videoWidth, 640);
          assert.equal(await outcome(12), 1);
          assert.equal(document.pictureInPictureElement, clip);
        """)

    def test_video_without_a_first_picture_is_not_opened(self):
        self.check("""
          document.elements = [clip];
          clip.readyState = 1;
          assert.equal(command(-1).hasVideo, false);
          assert.equal(command(12), 0);
          assert.equal(document.pictureInPictureElement, null);
        """)

    def test_pip_entry_and_exit_survive_a_stalled_first_read_without_replay(self):
        self.check("""
          document.elements = [clip];
          command(-1);
          for (const action of [12, 13]) {
            assert.equal(command(action), 2);
            await Promise.resolve();
            advance(7900);
            assert.equal(poll(ticket), 1);
            assert.equal(poll(ticket), undefined);
            assert.equal(document.pictureInPictureElement, action === 12 ? clip : null);
          }
        """)

    def test_delayed_entry_and_rejected_retry_keep_independent_tickets(self):
        self.check("""
          document.elements = [clip];
          command(-1);
          let accept;
          clip.requestPictureInPicture = () => new Promise(resolve => { accept = resolve; });
          assert.equal(command(12), 2);
          const first = ticket;
          clip.requestPictureInPicture = () => Promise.reject(new Error('denied'));
          assert.equal(command(12), 2);
          const retry = ticket;
          await Promise.resolve();
          advance(3200);
          assert.equal(poll(first), 2);
          document.pictureInPictureElement = clip;
          accept();
          await Promise.resolve();
          assert.equal(poll(retry), 0);
          assert.equal(poll(first), 1);
          assert.equal(poll(retry), undefined);
          assert.equal(poll(first), undefined);
        """)

    def test_rejected_entry_stays_rejected_when_same_video_opens_manually(self):
        self.check("""
          document.elements = [clip];
          command(-1);
          clip.denied = true;
          assert.equal(command(12), 2);
          const denied = ticket;
          await Promise.resolve();
          clip.denied = false;
          await clip.requestPictureInPicture();
          advance(3200);
          assert.equal(poll(denied), 0);
          assert.equal(command(12), 0);
          assert.equal(poll(ticket), undefined);
          assert.equal(document.pictureInPictureElement, clip);
        """)

    def test_expired_entry_cannot_revive_on_late_success(self):
        self.check("""
          document.elements = [clip];
          command(-1);
          let accept;
          clip.requestPictureInPicture = () => new Promise(resolve => { accept = resolve; });
          assert.equal(command(12), 2);
          const expired = ticket;
          advance(10001);
          assert.equal(poll(expired), undefined);
          accept();
          await Promise.resolve();
          assert.equal(poll(expired), undefined);
        """)

    def test_authored_probe_retains_outcome_without_extending_regular_play(self):
        self.check("""
          document.elements = [clip];
          document.getElementById = id => id === 'clip' ? clip : null;
          command(-1);
          assert.equal(command(0), 2);
          const play = ticket;
          assert.equal(command(0, 0, true, true), 2);
          await new Promise(setImmediate);
          advance(3200);
          assert.equal(poll(play), undefined);
          assert.equal(poll(ticket), 1);
          assert.equal(document.pictureInPictureElement, clip);
        """)

    def test_video_only_loop_without_muting_yields_to_music_but_keeps_pip(self):
        self.check("""
          preview.muted = false;
          videoOnly = true;
          const track = command(-1);
          assert.equal(track.hasVideo, false);
          assert.equal(command(8, 0), 1);
          assert.equal(command(-1).elementID, track.elementID);
          assert.equal(command(1), 1);
          const paused = command(-1);
          assert.equal(paused.elementID, track.elementID);
          assert.equal(command(5, 10), 1);
          assert.equal(song.currentTime, 50);
          assert.equal(preview.currentTime, 40);
          assert.equal(preview.volume, 1);
          document.elements = [preview];
          const loop = command(-1);
          assert.ok(loop.score < paused.score);
          assert.equal(loop.hasVideo, true);
          assert.equal(loop.videoOnlyClip, true);
          assert.equal(loop.silent, false);
          assert.equal(await outcome(12), 1);
          document.elements = [preview, song];
          song.paused = false;
          assert.equal(command(-1).pipVideoState, 'inPictureInPicture');
        """)

    def test_live_stream_and_canvas_remain_eligible_for_pip(self):
        self.check("""
          document.elements = [clip];
          videoOnly = true;
          clip.duration = Infinity;
          assert.equal(command(-1).videoOnlyClip, false);
          clip.duration = 30;
          clip.srcObject = {};
          assert.equal(command(-1).videoOnlyClip, false);
          assert.equal(await outcome(12), 1);
        """)

    def test_detached_audio_retires_old_paused_element_until_it_resumes(self):
        self.check("""
          document.elements = [song];
          song.played.length = 1;
          audioStart = 1;
          const original = command(-1);
          song.pause();
          assert.equal(command(-1).elementID, original.elementID);
          audioStart = 2;
          assert.equal(command(-1), null);
          audioStart = 0;
          assert.equal(command(-1), null);
          assert.equal(command(8, 0.25), 0);
          assert.equal(command(6, 42), 0);
          assert.equal(song.volume, 1);
          assert.equal(song.currentTime, 40);
          await song.play();
          assert.equal(command(-1).playbackState, 'playing');
        """)

    def test_music_remains_owner_through_silence_pause_and_resumption(self):
        self.check("""
          const track = command(-1);
          assert.equal(command(8, 0), 1);
          const silent = command(-1);
          assert.equal(silent.elementID, track.elementID);
          assert.equal(silent.pageVolume, 0);
          assert.equal(silent.silent, true);
          assert.equal(command(8, 0.45), 1);
          assert.equal(song.volume, 0.45);
          assert.equal(command(1), 1);
          const paused = command(-1);
          assert.equal(paused.playbackState, 'paused');
          assert.equal(paused.elementID, track.elementID);
          assert.equal(command(5, 10), 1);
          assert.equal(song.currentTime, 50);
          assert.equal(preview.currentTime, 40);
          assert.equal(await outcome(0), 1);
          assert.equal(song.paused, false);
          assert.equal(preview.muted, true);
          assert.equal(preview.volume, 1);
          document.elements = [preview];
          assert.equal(command(8, 0.9), 0);
          assert.equal(preview.muted, true);
          assert.ok(command(-1).score < paused.score);
        """)

    def test_pip_never_switches_to_a_preview_or_replacement(self):
        self.check("""
          document.elements = [preview, clip];
          clip.disablePictureInPicture = true;
          const original = command(-1);
          assert.equal(command(12), 0);
          clip.disablePictureInPicture = false;
          clip.muted = true;
          assert.equal(command(12), 0);
          preview.muted = false;
          document.elements = [preview];
          assert.equal(command(12), 0);
          const replacement = command(-1);
          assert.notEqual(original.elementID, replacement.elementID);
          ownerID = original.elementID;
          assert.equal(command(12), 0);
          assert.equal(command(8, 0.1), 0);
          assert.equal(preview.volume, 1);
          assert.equal(document.pictureInPictureElement, null);
        """)

    def test_blocked_or_rejected_pip_does_not_report_success(self):
        self.check("""
          document.elements = [new HTMLVideoElement(0)];
          command(-1);
          assert.equal(command(12), 0);
          document.elements = [clip];
          command(-1);
          clip.disablePictureInPicture = true;
          assert.equal(command(12), 0);
          clip.disablePictureInPicture = false;
          clip.denied = true;
          assert.equal(await outcome(12), 0);
          clip.play = () => Promise.reject(new Error('blocked'));
          assert.equal(await outcome(0), 0);
          assert.equal(document.pictureInPictureElement, null);
        """)

    def test_paused_and_live_controls_are_scoped_to_the_pip_video(self):
        self.check("""
          document.pictureInPictureElement = clip;
          clip.paused = true;
          clip.duration = Infinity;
          assert.equal(command(-1).pipVideoIsLive, true);
          assert.equal(command(11, 10), 0);
          assert.equal(await outcome(9), 1);
          assert.equal(clip.paused, false);
          assert.equal(command(10), 1);
          assert.equal(clip.paused, true);
          assert.equal(song.paused, false);
        """)


class TabMuteTests(unittest.TestCase):
    def test_every_mute_has_the_reason_that_outlives_the_page(self):
        """Chromium takes a mute without this reason back with the next page."""
        layer = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar"
        plain = [path.name for path in layer.rglob("*.cc") if "SetAudioMuted(" in path.read_text()]
        self.assertEqual(plain, ["shaar_tab_mute_unittest.cc"])
        self.assertIn("SetTabAudioMuted(contents, muted, TabMutedReason::kAudioIndicator,", SOURCE.read_text())

    def test_a_sleeping_tab_hands_its_mute_to_the_new_contents(self):
        """Before the tab points to them, because the mute is read from the old ones."""
        lifecycle = SOURCE.parents[1] / "windows_tabs/shaar_windows_tabs_lifecycle.cc"
        start = "void RetargetDiscardedTab(shaar_tab* tab, content::WebContents* new_contents) {"
        before = lifecycle.read_text().split(start)[1].split("RetargetWebContents(")[0]
        self.assertIn("shaar::media::CarryMuteOver(tab->web_contents(), new_contents);", before)


if __name__ == "__main__":
    unittest.main()
