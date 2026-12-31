# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the local program scenario decides, and what its servers say. The app itself runs only in CI."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock
from urllib.error import HTTPError
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from browser import BrowserError
import evidence
from scenarios import local_program
from scenarios.dialogs import PromptCase
from scenarios.local_program import LOCAL_NETWORK, THIS_MAC
from site_server import Site

ORIGIN = "https://example.com"
GREETED = {"answer": {"text": local_program.GREETING}, "reached": True}
REFUSED = {"answer": {"error": "TypeError"}, "reached": False}
SILENT = {"answer": None, "reached": False}


class LocalProgramTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.evidence = evidence.Evidence(Path(directory.name))
        self.case = PromptCase(mock.Mock(), self.evidence, "case")
        self.case.site.origin = "http://127.0.0.1:1"
        self.case.browser.ordinary_windows.return_value = [{"id": 7}]
        self.program = mock.Mock(server_address=("127.0.0.1", 2))
        self.program.events.return_value = []
        for name in ("shoot", "look", "open", "click_page", "press"):
            setattr(self.case, name, mock.Mock())
        self.case.click_page.return_value = 0
        self.case.gone = self.case.no_sheet = mock.Mock(return_value=True)
        for patcher in (mock.patch("builtins.print"), mock.patch.object(local_program.time, "sleep")):
            patcher.start()
            self.addCleanup(patcher.stop)

    def failed(self, action, outcomes, control_outcomes=None):
        self.evidence.checks.clear()
        with mock.patch.object(local_program, "public_outcome", side_effect=outcomes), \
                mock.patch.object(local_program, "outcome", side_effect=control_outcomes or [GREETED]), \
                mock.patch.multiple(local_program, open_private_window=mock.DEFAULT, open_privately=mock.DEFAULT,
                                    close_window=mock.DEFAULT, allow_system_prompt=mock.Mock(return_value=None),
                                    open_public_page=mock.DEFAULT,
                                    open_console=mock.Mock(return_value="inspector"),
                                    open_devtools_console=mock.Mock(return_value="devtools"),
                                    run_fetch=mock.Mock(return_value=0.0),
                                    run_control_fetch=mock.Mock(return_value="200"),
                                    wait_until=mock.Mock(return_value=True)):
            action(self.case)
        self.assertTrue(self.evidence.checks)
        return [check.name for check in self.evidence.checks if check.status != evidence.PASS]

    def answered(self, button, outcomes, language="en", kind=THIS_MAC, lines=None):
        shown = lines or [local_program.said("Allow %@?", language), ORIGIN,
                          local_program.said("This site wants to %@.", language).replace(
                              "%@", local_program.said(kind.purpose, language))]
        self.case.expect_sheet = mock.Mock(return_value={"children": [{"label": line} for line in shown]})
        return self.failed(lambda case: local_program.answer_question(
            case, kind, self.program, ORIGIN, language, button), outcomes)

    def server(self, handler):
        site = Site(handler=handler)
        self.addCleanup(site.server_close)
        self.addCleanup(site.shutdown)
        return site

    def test_allow_has_to_reach_the_program_now_and_after_a_reload(self):
        self.assertEqual(self.answered("Allow", [GREETED, GREETED]), [])
        for wrong in (REFUSED, SILENT):
            self.assertEqual(self.answered("Allow", [wrong, GREETED]),
                             ["this-mac, Allow: the page reaches the program"])
        self.assertEqual(self.answered("Allow", [GREETED, REFUSED]),
                         ["this-mac, Allow: the answer still counts after a reload"])

    def test_block_has_to_end_the_request_with_an_error(self):
        self.assertEqual(self.answered("Block", [REFUSED, REFUSED]), [])
        for wrong in (GREETED, SILENT):
            self.assertEqual(self.answered("Block", [wrong, REFUSED]), ["this-mac, Block: the page gets an error"])

    def test_a_second_question_for_the_same_site_fails(self):
        self.case.no_sheet = mock.Mock(return_value=False)
        self.assertEqual(self.answered("Allow", [GREETED, GREETED]), ["this-mac, Allow: the site is asked only once"])

    def test_the_question_names_the_site_and_what_it_wants_in_both_languages(self):
        for language in local_program.LANGUAGES.values():
            for kind in (THIS_MAC, LOCAL_NETWORK):
                with self.subTest(language=language, kind=kind.name):
                    self.assertEqual(self.answered("Allow", [GREETED, GREETED], language, kind), [])
                    self.case.press.assert_called_with(local_program.said("Allow", language))
        self.assertEqual(self.answered("Allow", [GREETED, GREETED], "he", lines=["This site wants to connect"]),
                         ["this-mac, Allow: the question says what the site wants",
                          "this-mac, Allow: the question names the site"])

    def shows(self, line, wanted):
        """Whether a sheet with this heading and a button of the same name is found, and whether the button is."""
        frame = {"x": 0, "y": 0, "width": 9, "height": 9}
        case = PromptCase(mock.Mock(), self.evidence, "marks")
        case.desktop.sheet.return_value = {"frame": frame, "children": [{"label": line, "frame": frame}]}
        case.browser.windows.return_value = [{"frame": frame}]
        found = bool(case.wait_sheet(wanted, 0)), case.names(case.sheet(), wanted)
        try:
            case.press(wanted)
        except BrowserError:
            return (*found, False)
        return (*found, True)

    def test_marks_around_an_inserted_phrase_do_not_hide_a_text_and_another_text_is_not_found(self):
        for kind, opened, closed in ((THIS_MAC, "\u2068\u2068", "\u2069\u2069"), (LOCAL_NETWORK, "\u2068", "\u2069")):
            question = local_program.said("Allow %@?", "he")
            phrase = local_program.said(kind.title, "he")
            wanted = question.replace("%@", phrase)
            with self.subTest(kind=kind.name):
                self.assertEqual(self.shows(question.replace("%@", opened + phrase + closed), wanted), (True,) * 3)
                self.assertEqual(self.shows(question.replace("%@", opened + phrase[:-1] + closed), wanted), (False,) * 3)
                self.assertEqual(self.shows(question.replace("%@", "\u200f" + phrase), wanted), (False,) * 3)

    def test_a_program_that_hears_the_page_before_the_answer_fails(self):
        self.program.events.return_value = [{"data": {"page": "this-mac-allow"}}]
        self.assertEqual(self.answered("Allow", [GREETED, GREETED]),
                         ["this-mac, Allow: nothing is reached before the answer"])

    def test_a_private_window_has_to_refuse_without_a_question(self):
        action = local_program.private_window({THIS_MAC: self.program, LOCAL_NETWORK: self.program})
        self.assertEqual(self.failed(action, [REFUSED, REFUSED], [GREETED]), [])
        self.assertIsNone(self.case.browser.window_id)
        self.assertEqual(self.failed(action, [REFUSED, SILENT], [GREETED]), ["local-network: the page gets an error"])
        self.case.no_sheet = mock.Mock(return_value=False)
        self.assertEqual(self.failed(action, [REFUSED, REFUSED], [GREETED]),
                         ["this-mac: a private window asks nothing", "local-network: a private window asks nothing"])

    def test_an_address_that_a_private_window_loses_does_not_hide_the_other_checks(self):
        def lose_one(*_):
            self.case.browser.lost_addresses[:] = [{"typed": "http://a/"}]

        action = local_program.private_window({THIS_MAC: self.program, LOCAL_NETWORK: self.program})
        self.case.no_sheet = mock.Mock(side_effect=lambda: lose_one() or True)
        self.assertEqual(self.failed(action, [REFUSED, SILENT], [GREETED]),
                         ["local-network: the page gets an error", "the address panel takes every typed address"])
        self.assertIsNone(self.case.browser.lost_addresses)

    def test_allow_for_this_mac_may_not_answer_for_the_local_network(self):
        action = local_program.separate_questions({THIS_MAC: self.program, LOCAL_NETWORK: self.program})
        self.case.wait_sheet = mock.Mock(side_effect=[{"role": "AXSheet"}, None])
        self.assertEqual(self.failed(action, []), ["the site is asked for local-network"])

    def test_without_a_local_network_its_cases_are_not_tested(self):
        programs = {THIS_MAC: self.program}
        for action in (local_program.questions(LOCAL_NETWORK, "en", programs),
                       local_program.separate_questions(programs)):
            self.evidence.checks.clear()
            action(self.case)
            self.assertEqual([check.status for check in self.evidence.checks], [evidence.NOT_TESTED])

    def test_the_local_address_is_neither_this_mac_nor_a_tunnel(self):
        lines = ("\tinet 127.0.0.1 netmask 0xff000000", "\tinet 10.9.0.2 --> 10.9.0.1 netmask 0xffffffff",
                 "\tinet 8.8.4.4 netmask 0xffffff00 broadcast 8.8.4.255",
                 "\tinet 192.168.64.3 netmask 0xffffff00 broadcast 192.168.64.255")
        self.assertEqual(local_program.local_address("\n".join(lines)), "192.168.64.3")
        self.assertIsNone(local_program.local_address("\n".join(lines[:3])))

    def test_fetch_expression_builds_runtime_markers_without_double_quotes(self):
        expr = local_program.fetch_expression(self.program, "sample-tag")
        self.assertNotIn('"', expr)
        self.assertNotIn("LNA_OK:sample-tag:", expr)
        self.assertNotIn("LNA_ERR:sample-tag:", expr)
        self.assertIn("'LNA_'+'OK:sample-tag:'", expr)
        self.assertIn("'LNA_'+'ERR:sample-tag:'", expr)
        ctrl = local_program.control_fetch_expression("https://example.com/")
        self.assertNotIn('"', ctrl)
        self.assertNotIn("LNA_CTRL:", ctrl)
        self.assertIn("'LNA_'+'CTRL:'", ctrl)

    def test_the_program_greets_every_page_keeps_who_asked_and_takes_nothing(self):
        program = self.server(local_program.ProgramHandler)
        with urlopen(f"{program.origin}/greeting?page=public", timeout=5) as answer:
            self.assertEqual(answer.read().decode(), local_program.GREETING)
            self.assertEqual(answer.headers["Access-Control-Allow-Origin"], "*")
        self.assertTrue(local_program.asked(program, "public", 0))
        self.assertFalse(local_program.asked(program, "another", 0))
        with self.assertRaises(HTTPError) as refused:
            urlopen(f"{program.origin}/upload", data=b"x", timeout=5)
        refused.exception.close()
        self.assertEqual((refused.exception.code, program.uploads), (405, []))


if __name__ == "__main__":
    unittest.main()
