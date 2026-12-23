# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the call scenario takes for a picture that arrives, and that its page and its servers fit together."""

import sys
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))

import call_servers  # noqa: E402
import screen_requests  # noqa: E402
from scenarios import call_with_sharing as scenario, screen_sharing  # noqa: E402

RED, GREEN, BLUE = [220, 30, 30], [30, 160, 30], [30, 30, 220]


class OtherSide:
    """A case whose receiving page reported these colours for its newest picture."""

    def __init__(self, colours, camera=()):
        self.site, self.checks = self, {}
        self.reports = [("track", {"kind": "video", "track": "camera"}), ("track", {"kind": "video", "track": "new"})]
        for track, shown in (("camera", camera), ("new", colours)):
            size = {"width": 480, "height": 270}
            self.reports += [("frame", {"track": track, "frames": number, "colour": colour, **size})
                             for number, colour in enumerate(shown)]

    def events(self, page, event, since=0):
        return [{"data": data} for name, data in self.reports if name == event]

    def check(self, name, passed, detail=""):
        self.checks[name] = bool(passed)


class CallWithSharingTests(unittest.TestCase):
    def arrives(self, *arguments, **named):
        case = OtherSide(*arguments, **named)
        with mock.patch.object(scenario.time, "sleep"):
            scenario.check_picture_arrives(case, "tab", 0)
        return list(case.checks.values()) == [True]

    def test_only_a_picture_that_moves_arrives(self):
        self.assertTrue(self.arrives([RED, GREEN, BLUE]))
        self.assertFalse(self.arrives([RED, RED, RED]))
        self.assertFalse(self.arrives([]))

    def test_the_camera_does_not_stand_in_for_the_shared_picture(self):
        self.assertFalse(self.arrives([], camera=[RED, GREEN, BLUE]))

    def test_the_page_knows_the_servers(self):
        page = (ROOT / "Tests/RealWindowTests/pages/call.html").read_text()
        self.assertIn(f"username: '{call_servers.USER}', credential: '{call_servers.PASSWORD}'", page)
        self.assertIn(f"`{call_servers.LOOPBACK}:${{parameters.get('port')}}`", page)

    def test_the_other_side_has_to_be_told_and_to_get_no_more_frames(self):
        def ends(*muted, late=()):
            case = OtherSide(late)
            case.reports += [("track-mute", {"kind": "video", "track": track}) for track in muted]
            with mock.patch.object(scenario.time, "sleep"), \
                    mock.patch.object(scenario, "wait_until", lambda condition, *_: condition()):
                scenario.check_other_side_ends(case, "tab", 0, "new")
            return list(case.checks.values())

        self.assertEqual(ends("new"), [True, True])
        self.assertEqual(ends("camera"), [False, True])
        self.assertEqual(ends("new", late=[RED]), [True, False])

    def test_the_sign_of_an_own_picture_is_not_the_one_for_sharing(self):
        """A picture shows the sign for a moment only, sharing shows it all the time."""
        case, clock = mock.Mock(), [0]
        for ends, shown in ((5, False), (1000, True)):
            clock[0], checks = 0, {}
            case.check.side_effect = lambda name, passed, *_: checks.update({name: bool(passed)})
            with mock.patch.object(scenario.time, "sleep", lambda seconds: clock.__setitem__(0, clock[0] + seconds)), \
                    mock.patch.object(screen_sharing, "wait_until", lambda condition, *_: True), \
                    mock.patch.object(scenario, "check_shared"), mock.patch.object(scenario, "rest_pointer"), \
                    mock.patch.object(scenario, "windows_titled", lambda *_: {1} if clock[0] < ends else set()):
                scenario.choose_in_macos(case, "screen", scenario.SCREEN, "monitor", lambda: None)
            self.assertEqual(checks["screen: macOS shows its sign"], shown)

    def test_a_covered_window_is_not_in_front(self):
        def window(number, x, width, **more):
            frame = {"x": x, "y": 0, "width": width, "height": 100}
            return {"id": number, "frame": frame, "layer": 0, "alpha": 1, **more}

        case, small = mock.Mock(), window(1, 200, 100)
        for front, seen in ((window(2, 0, 150), True), (window(2, 0, 280), False),
                            (window(2, 0, 280, layer=25), True), (window(2, 0, 280, alpha=0), True)):
            case.desktop.windows.return_value = [front, small]
            self.assertEqual(scenario.is_in_front(case, small), seen, front)


class ScreenRequestTests(unittest.TestCase):
    """Lines as the log of macOS writes them, with invented programs."""

    def requests(self, *, service="kTCCServiceScreenCapture", preflight="no", subject="org.example.app",
                 answered="7.1"):
        start = "2026-12-22 23:40:0{}.100 Df tccd[100:1f2] [com.apple.TCC:access] "
        return screen_requests.requests_in([
            "Timestamp               Ty Process[PID:TID]",
            start.format(1) + f"AUTHREQ_CTX: msgID=7.1, function=TCCAccessRequest, service={service}, "
                              f"preflight={preflight}, query=0,",
            start.format(2) + f"AUTHREQ_SUBJECT: msgID={answered}, subject={subject},",
        ], "org.example.app")

    def test_a_request_for_the_screen_is_found(self):
        self.assertEqual(self.requests(), ["23:40:02.100"])

    def test_everything_else_is_no_request(self):
        for other in ({"service": "kTCCServiceCamera"}, {"preflight": "yes"}, {"subject": "org.example.other"},
                      {"answered": "7.2"}):
            self.assertEqual(self.requests(**other), [], other)


if __name__ == "__main__":
    unittest.main()
