# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/media/shaar_media.cc"


class MediaTrackerPollingTests(unittest.TestCase):
    def test_cross_document_commit_clears_prior_session_before_sampling(self):
        navigation = SOURCE.read_text().split("void DidFinishNavigation(", 1)[1].split(
            "void AboutToBeDiscarded(", 1)[0]
        self.assertIn("navigation->IsSameDocument()", navigation)
        self.assertLess(navigation.index("ResetSample();"), navigation.index("EmitState("))
        self.assertLess(navigation.index("EmitState(EmptyStateFor(contents_))"),
                        navigation.index("Refresh();"))

    def test_inactive_session_still_reports_handlers_for_a_live_element(self):
        method = SOURCE.read_text().split("base::DictValue StateFor(", 1)[1].split(
            "bool ValidScopeForTab(", 1)[0]
        inactive = method.split("SessionState::kInactive", 1)[1]
        self.assertIn("!SelectedElement(contents)", inactive.split("return state;", 1)[0])
        self.assertIn("session->GetMediaSessionMetadata()", inactive)
        self.assertIn("session->GetMediaSessionActionsSync()", inactive)

    @classmethod
    def setUpClass(cls):
        cls.source = SOURCE.read_text()
        start = cls.source.index("class MediaTracker final")
        end = cls.source.index("MediaTrackerPtr CreateMediaTracker", start)
        cls.tracker = cls.source[start:end]

    def test_media_tracker_uses_one_shot_timer(self):
        self.assertIn("base::OneShotTimer timer_;", self.tracker)
        self.assertNotIn("base::RepeatingTimer timer_;", self.tracker)

    def test_partial_timeout_preserves_unanswered_owner_over_preview(self):
        refresh = self.tracker.split("void Refresh() {", 1)[1].split("void OnFrameState", 1)[0]
        self.assertIn("owner_pending_ = owner != nullptr;", refresh)
        self.assertIn("frame == owner)", refresh)
        reply = self.tracker.split("void OnFrameState(", 1)[1].split("void OnSampleTimeout", 1)[0]
        # A reply with no element is definitive, even if another frame times out.
        self.assertLess(reply.index("owner_pending_ = false;"), reply.index("value.is_dict()"))
        completion = self.tracker.split("void CompleteSample(", 1)[1].split("void EmitChangedState", 1)[0]
        preserve = completion.split("ElementStates().erase(contents_);", 1)[0]
        self.assertIn("timed_out && owner_pending_ && SelectedElement(contents_)", preserve)
        self.assertIn('best_state_.FindBool("silent")', preserve)
        self.assertIn('"inPictureInPicture"', preserve)
        self.assertIn("base::Seconds(2)", preserve)

    def test_completed_samples_back_off_by_playback_state(self):
        self.assertIn('playing = playback && *playback == "playing"', self.tracker)
        self.assertIn("playing ? base::Seconds(2) : base::Seconds(10)", self.tracker)
        self.assertIn("this, &MediaTracker::Refresh);", self.tracker)

    def test_stalled_frame_deadline_invalidates_late_replies_and_drains_queue(self):
        refresh = self.tracker.split("void Refresh() {", 1)[1].split("void OnFrameState", 1)[0]
        self.assertLess(refresh.index("sample_deadline_.Start("),
                        refresh.index("ExecuteJavaScriptInIsolatedWorld("))
        self.assertIn("base::Milliseconds(250)", refresh)
        self.assertIn("&MediaTracker::OnSampleTimeout", refresh)
        self.assertIn("weak_factory_.GetWeakPtr()", refresh)
        timeout = self.tracker.split("void OnSampleTimeout() {", 1)[1].split("}", 1)[0]
        self.assertLess(timeout.index("weak_factory_.InvalidateWeakPtrs()"),
                        timeout.index("pending_ = 0"))
        self.assertLess(timeout.index("pending_ = 0"), timeout.index("CompleteSample(true)"))
        completion = self.tracker.split("void CompleteSample(", 1)[1].split("void EmitChangedState", 1)[0]
        self.assertIn("if (timed_out ||", completion)
        self.assertLess(completion.index("EmitChangedState();"), completion.index("Refresh();"))
        self.assertIn("if (refresh_queued_)", completion)
        reset = self.tracker.split("void ResetSample() {", 1)[1].split("void Refresh()", 1)[0]
        self.assertIn("sample_deadline_.Stop()", reset)
        self.assertIn("sample_deadline_.Stop();\n    CompleteSample(false)", self.tracker)

    def test_playback_observers_replace_any_pending_sample(self):
        self.assertRegex(
            self.tracker,
            re.compile(
                r"void MediaStartedPlaying\(.*?override\s*\{\s*"
                r"players_\[id\] = \{info.has_video, info.has_audio\};\s*"
                r"if \(info.has_audio && !info.has_video\)\s*\+\+audio_start_;\s*"
                r"timer_\.Stop\(\);\s*Refresh\(\);\s*\n  \}",
                re.DOTALL,
            ),
        )
        self.assertRegex(
            self.tracker,
            re.compile(
                r"void MediaStoppedPlaying\(.*?override\s*\{\s*"
                r"players_\.erase\(id\);\s*"
                r"timer_\.Stop\(\);\s*Refresh\(\);\s*\n  \}",
                re.DOTALL,
            ),
        )

    def test_video_track_evidence_is_frame_scoped_and_released(self):
        evidence = self.tracker.split("bool VideosHaveNoAudio(", 1)[1].split("void ResetSample()", 1)[0]
        self.assertIn("id.frame_routing_id != frame->GetGlobalId()", evidence)
        self.assertIn("!tracks.video", evidence)
        self.assertRegex(evidence, r"if \(tracks.audio\)\s+return false;")
        self.assertIn("return has_video;", evidence)
        self.assertIn("sample.video_only ||", self.source)
        self.assertRegex(self.tracker, r"void MediaDestroyed\(.*?override \{\s*players_.erase\(id\);")
        reset = self.tracker.split("void ResetSample() {", 1)[1].split("void Refresh()", 1)[0]
        self.assertIn("players_.clear();", reset)


if __name__ == "__main__":
    unittest.main()
