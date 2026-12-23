# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the tests judge a tab that comes forward and a site that asks for a certificate. The app runs only in CI."""

from pathlib import Path
import re
import socket
import ssl
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from browser import BrowserError
from desktop import DesktopError
import evidence
from scenarios import certificate_choice, tab_comes_forward


FRAME = {"x": 0, "y": 0, "width": 900, "height": 700}
APP, OTHER = 7, 9


def screen(*windows, pid=OTHER):
    return {"app": "Another app" if pid == OTHER else "Shaar", "pid": pid,
            "windows": [{"id": number, "title": "Shaar", "frame": FRAME} for number in windows]}


class JudgeTests(unittest.TestCase):
    def failed(self, before, *seen):
        """The names of the checks that fail."""
        with tempfile.TemporaryDirectory() as directory:
            case = tab_comes_forward.TwoWindows(mock.Mock(), evidence.Evidence(Path(directory)), "case")
            with mock.patch.object(case, "check", side_effect=lambda name, passed, detail="": results.append(
                    (name, bool(passed)))):
                results = []
                tab_comes_forward.judge(case, before, list(seen))
        self.assertEqual(len(results), 3)
        return [name for name, passed in results if not passed]

    def test_nothing_changes(self):
        self.assertEqual(self.failed(screen(1, 2), screen(1, 2)), [])

    def test_shaar_takes_the_place_of_the_other_app(self):
        self.assertEqual(self.failed(screen(1), screen(1), screen(1, pid=APP)), ["the app in front stays in front"])

    def test_a_window_that_was_not_there_is_reported_even_when_it_goes_again(self):
        self.assertEqual(self.failed(screen(1), screen(1, 5), screen(1)), ["no other window appears"])

    def test_the_first_window_comes_over_the_second(self):
        self.assertEqual(self.failed(screen(2, 1, pid=APP), screen(1, 2, pid=APP)),
                         ["the front Shaar window stays the front one"])

    def test_a_window_that_disappears_is_not_a_pass(self):
        self.assertEqual(self.failed(screen(1), screen()), ["the front Shaar window stays the front one"])


class PageTests(unittest.TestCase):
    def setUp(self):
        self.page = (ROOT / "Tests/RealWindowTests/pages/tab-opener.html").read_text(encoding="utf-8")

    def test_a_click_counts_for_five_seconds(self):
        soon, late = (int(re.search(rf"{name} = (\d+)", self.page)[1]) / 1000 for name in ("SOON", "LATE"))
        self.assertLess(soon, 5)
        self.assertGreater(late, 5)
        self.assertGreater(tab_comes_forward.LATER_SECONDS, late)

    def test_the_control_differs_only_in_what_the_page_does(self):
        self.assertIn("later(SOON, () => other.focus())", self.page)
        self.assertIn("later(SOON, () => {})", self.page)

    def test_the_page_notes_the_click_before_the_call(self):
        self.assertLess(self.page.index("userActivation.isActive"), self.page.index("action();"))


class OtherAppTests(unittest.TestCase):
    """The click on the page brings Shaar's window forward, so the other app has to stand beside it."""

    CORNER = {"x": 764, "y": 520, "width": 260, "height": 188}

    def case(self, placed):
        case = mock.MagicMock()
        case.desktop.other_app.return_value.__enter__.return_value.pid = OTHER
        case.desktop.windows.return_value = [{"frame": self.CORNER}]
        case.desktop.session.return_value = {"frontmostPID": OTHER}
        case.browser.window.return_value = {"frame": FRAME}
        case.desktop.place_window.side_effect = lambda pid, frame, target: placed and setattr(
            case.browser.window, "return_value", {"frame": target})
        return case

    def test_the_click_reaches_the_other_app(self):
        case = self.case(placed=True)
        with tab_comes_forward.other_app(case) as move_on:
            case.desktop.click.assert_not_called()
            move_on()
        case.desktop.click.assert_called_once_with(894, 614)

    def test_a_window_that_shaar_would_cover_stops_the_case(self):
        with self.assertRaisesRegex(BrowserError, "cover the other app"), \
                tab_comes_forward.other_app(self.case(placed=False)):
            pass


class CaseTests(unittest.TestCase):
    def outcome(self, action, shown, clicked):
        """Which controls fail when this tab is on the screen, and the click counted or not."""
        case = mock.Mock()
        case.name = "case"
        case.site.events.return_value = []
        case.site.wait.return_value = {"data": {"clicked": clicked, "opened": True}}
        failed = []
        case.check.side_effect = lambda name, passed, detail="": passed or failed.append(name)
        with mock.patch.multiple(tab_comes_forward, seen_now=lambda _: screen(1), watch=lambda _: [screen(1)],
                                 on_screen=lambda *_: shown):
            tab_comes_forward.wait_and_judge(case, 0, action)
        return failed

    def test_the_call_must_reach_the_browser(self):
        action = tab_comes_forward.Action("soon", True, "opened")
        self.assertEqual(self.outcome(action, "opened", True), [])
        self.assertEqual(self.outcome(action, "opener", True), ["control: the opened tab is on the screen"])
        self.assertEqual(self.outcome(action, "opened", False), ["control: the page acts while the click still counts"])

    def test_a_late_call_must_be_late(self):
        action = tab_comes_forward.Action("late", False, "opener")
        self.assertEqual(self.outcome(action, "opener", False), [])
        self.assertEqual(self.outcome(action, "opener", True),
                         ["control: the page acts while the click no longer counts"])

    def test_the_names_of_the_cases_are_names_of_folders(self):
        for scenario in (tab_comes_forward, certificate_choice):
            with mock.patch.object(scenario, "run_cases") as run_cases:
                scenario.run(mock.Mock(), mock.Mock())
            for name in run_cases.call_args.args[2]:
                self.assertRegex(name, r"^[\w ]+$")


class AskingSiteTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        self.certificate, self.bundle = certificate_choice.make_certificate(self.directory)

    def visit(self, site, *own):
        """Connects as a browser does. Gives the answer's first line, and the certificate that the site received."""
        self.addCleanup(site.server_close)
        self.addCleanup(site.shutdown)
        received = []

        class Noting(site.RequestHandlerClass):
            def do_GET(self):
                received.append(self.connection.getpeercert(binary_form=True))
                super().do_GET()

        site.RequestHandlerClass = Noting
        client = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        client.minimum_version = ssl.TLSVersion.TLSv1_2
        client.check_hostname = False  # The test certificate names its host in the old way only.
        client.load_verify_locations(self.directory / "certificate.pem")
        if own:
            client.load_cert_chain(*own)
        with socket.create_connection(("127.0.0.1", site.server_port), 5) as plain, \
                client.wrap_socket(plain, server_hostname="localhost") as secure:
            secure.sendall(b"GET /titled.html HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
            return secure.recv(200).split(b"\r\n")[0], received[0]

    def own_certificate(self):
        return self.certificate, self.directory / "person.key"

    WRAPPED = {"x": 304, "y": 662, "width": 566, "height": 38}  # Its letters are at 665 to 676 and at 690 to 699.

    def leave_warning(self, loading):
        case, site = mock.Mock(), mock.Mock(origin="https://localhost:1", **{"events.return_value": []})
        case.browser.control.return_value = {"frame": self.WRAPPED}
        case.browser.element.side_effect = lambda text: loading and text == "Stop Loading"
        case.browser.windows.return_value = []
        case.check.side_effect = lambda name, passed, detail=None: bool(passed)
        with mock.patch.multiple(certificate_choice, wait_for_control=mock.DEFAULT, LOAD_SECONDS=0,
                                 wait_until=lambda ready, *_: ready()), \
                mock.patch.object(certificate_choice.time, "sleep"):
            certificate_choice.visit(case, site)
        return case

    def test_a_link_in_two_lines_is_pressed_in_its_first_line(self):
        x, y = self.leave_warning(loading=True).desktop.click.call_args.args
        self.assertTrue(304 < x < 511 and 665 <= y <= 676, (x, y))
        self.assertEqual(certificate_choice.start_of_link({"x": 312, "y": 614, "width": 180, "height": 17}), (332, 622.5))

    def test_a_warning_that_stays_is_not_a_missing_question(self):
        with self.assertRaisesRegex(BrowserError, "still there"):
            self.leave_warning(loading=False)

    def test_the_site_asks_and_receives_the_certificate(self):
        answer, received = self.visit(certificate_choice.AskingSite(self.directory, self.certificate),
                                      *self.own_certificate())
        self.assertIn(b"200", answer)
        self.assertEqual(received, ssl.PEM_cert_to_DER_cert(self.certificate.read_text()))

    def test_a_visitor_without_a_certificate_is_let_in(self):
        answer, received = self.visit(certificate_choice.AskingSite(self.directory, self.certificate))
        self.assertIn(b"200", answer)
        self.assertIsNone(received)

    def test_the_control_site_does_not_ask(self):
        answer, received = self.visit(certificate_choice.SecureSite(self.directory), *self.own_certificate())
        self.assertIn(b"200", answer)
        self.assertIsNone(received)

    def test_no_keychain_is_touched_outside_a_hosted_run(self):
        with mock.patch.dict("os.environ", {"GITHUB_ACTIONS": ""}), \
                mock.patch.object(certificate_choice, "security") as security, self.assertRaises(DesktopError):
            with certificate_choice.keychain_with(self.bundle, "teamid:EXAMPLE"):
                pass
        security.assert_not_called()

    def test_the_keychains_are_as_before_when_the_case_stops(self):
        calls = []

        def security(*arguments):
            calls.append([str(item) for item in arguments])
            return '    "/a/login.keychain-db"\n' if arguments == ("list-keychains", "-d", "user") else ""

        with mock.patch.object(certificate_choice, "require_hosted_runner"), \
                mock.patch.object(certificate_choice, "security", side_effect=security), \
                self.assertRaises(RuntimeError):
            with certificate_choice.keychain_with(self.bundle, "teamid:EXAMPLE"):
                raise RuntimeError
        own = str(self.directory / "person.keychain-db")
        self.assertIn(["list-keychains", "-d", "user", "-s", own, "/a/login.keychain-db"], calls)
        self.assertIn(["set-key-partition-list", "-S", "apple-tool:,apple:,teamid:EXAMPLE", "-s", "-k",
                       certificate_choice.PASSWORD, own], calls)
        self.assertEqual(calls[-2:], [["list-keychains", "-d", "user", "-s", "/a/login.keychain-db"],
                                      ["delete-keychain", own]])

    def test_the_site_notes_what_it_received_for_the_page(self):
        for own in (self.own_certificate(), ()):
            site = certificate_choice.AskingSite(self.directory, self.certificate)
            _, received = self.visit(site, *own)
            self.assertEqual(site.received, [received])

    def test_the_keychain_names_the_app_by_its_team_or_its_code(self):
        self.assertEqual(certificate_choice.signature("CDHash=0a1b\nTeamIdentifier=EXAMPLE\n"), "teamid:EXAMPLE")
        self.assertEqual(certificate_choice.signature("CDHash=0a1b\nTeamIdentifier=not set\n"), "cdhash:0a1b")


class AnswerTests(unittest.TestCase):
    """What the cases say about a browser that does this with the question."""

    CERTIFICATE = b"the person's"

    def failed(self, case_action, shown=True, received=(), loads=True, named=True, stays=False):
        case, failed = mock.Mock(), []
        case.check.side_effect = lambda name, passed, detail="": passed or failed.append(name) or False
        case.browser.all_windows.return_value = []
        case.browser.element.side_effect = lambda text: named and text.startswith("Select a certificate to")
        site = mock.Mock(origin="https://example.localhost:1", received=[])
        site.wait.side_effect = lambda *_, **__: site.received.extend(received) or loads
        patches = {"make_certificate": mock.Mock(return_value=(mock.Mock(), mock.Mock())),
                   "keychain_with": mock.MagicMock(), "app_signature": mock.Mock(),
                   "security": mock.Mock(return_value=certificate_choice.PERSON),
                   "AskingSite": mock.Mock(return_value=site), "visit": mock.Mock(return_value=not shown),
                   "choice_shown": mock.Mock(side_effect=[shown, stays])}
        with mock.patch.multiple(certificate_choice, **patches), mock.patch("builtins.print"), \
                mock.patch.object(certificate_choice.ssl, "PEM_cert_to_DER_cert", return_value=self.CERTIFICATE):
            case_action(case)
        return failed

    def test_a_good_answer_passes(self):
        self.assertEqual(self.failed(certificate_choice.one_chosen, received=[self.CERTIFICATE]), [])
        self.assertEqual(self.failed(certificate_choice.cancelled, received=[None]), [])

    def test_a_hidden_question_is_the_only_fault_reported(self):
        for action in (certificate_choice.one_chosen, certificate_choice.cancelled):
            self.assertEqual(self.failed(action, shown=False), ["the choice of a certificate is on the screen"])

    def test_the_answer_must_be_the_one_of_the_person(self):
        self.assertEqual(self.failed(certificate_choice.one_chosen, received=[None]),
                         ["the site receives the chosen certificate"])
        self.assertEqual(self.failed(certificate_choice.cancelled, received=[self.CERTIFICATE]),
                         ["the site receives no certificate"])

    def test_cancel_must_end_the_wait(self):
        self.assertEqual(self.failed(certificate_choice.cancelled, loads=False, stays=True),
                         ["the page loads after the answer", "the question is gone",
                          "the site receives no certificate"])

    def test_a_shortened_name_of_the_site_is_reported(self):
        self.assertEqual(self.failed(certificate_choice.cancelled, received=[None], named=False),
                         ["the question names the whole site"])


if __name__ == "__main__":
    unittest.main()
