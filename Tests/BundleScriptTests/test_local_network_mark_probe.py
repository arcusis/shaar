# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import importlib.util
from pathlib import Path
import re
import socket
import sys
import unittest
from unittest import mock
from urllib.request import HTTPRedirectHandler, Request, build_opener, urlopen


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "local_network_mark_probe", ROOT / "scripts/test-tabs-without-local-network.py")
PROBE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = PROBE
SPEC.loader.exec_module(PROBE)
SWIFT = (ROOT / "Sources/ShaarVerification/LocalNetworkMarkProbe.swift").read_text()


def hits(*paths):
    return [(path, []) for path in paths]


CONNECTED = {"normal": 0, "marked": 0}
FILES = {"kept-stays.txt", "kept-normal.txt"}
HOME = hits("/page", "/answered", "/slow/marked")
PROVABLE = [way for way in PROBE.WAYS if way not in PROBE.NOT_PROVABLE]
NORMAL = hits(*(f"/hit/normal-{way}" for way in PROVABLE))


class VerdictTests(unittest.TestCase):
    def test_the_normal_tab_reaches_everything_and_the_marked_tab_nothing(self):
        self.assertTrue(all(PROBE.judge(HOME, NORMAL, CONNECTED, FILES).values()))

    def test_every_way_of_the_marked_tab_counts(self):
        for way in (*PROBE.WAYS, "typed", "left"):
            with self.subTest(way=way):
                verdict = PROBE.judge(HOME, NORMAL + hits(f"/hit/marked-{way}"), CONNECTED, FILES)
                self.assertEqual([name for name, held in verdict.items() if not held],
                                 [f"marked {way}"])

    def test_a_silent_control_proves_nothing(self):
        verdict = PROBE.judge(HOME, [], {"normal": 0, "marked": 0}, FILES)
        failed = [name for name, held in verdict.items() if not held]
        self.assertEqual(failed, [f"normal {way}" for way in PROVABLE])

    def test_what_the_normal_tab_does_not_try_is_named(self):
        verdict = PROBE.judge(HOME, NORMAL, CONNECTED, FILES)
        for way in PROBE.NOT_PROVABLE:
            self.assertNotIn(f"normal {way}", verdict)
            self.assertIn(f"marked {way}", verdict)

    def test_a_connection_ahead_of_a_request_counts(self):
        verdict = PROBE.judge(HOME, NORMAL, {"normal": 0, "marked": 1}, FILES)
        self.assertEqual([name for name, held in verdict.items() if not held], ["marked preconnect"])

    def test_an_own_address_needs_its_control_too(self):
        verdict = PROBE.judge(HOME, NORMAL, CONNECTED, FILES, (*PROBE.WAYS, "own"))
        self.assertEqual([name for name, held in verdict.items() if not held], ["normal own"])

    def test_a_load_without_the_allowance_counts(self):
        for path in PROBE.NOT_ALLOWED:
            with self.subTest(path=path):
                self.assertFalse(PROBE.judge(hits(path), NORMAL, CONNECTED, FILES)[f"not loaded {path}"])

    def test_a_file_of_a_marked_page_without_its_frame_counts(self):
        def failed(home, files):
            return [name for name, held in PROBE.judge(home, NORMAL, CONNECTED, files).items() if not held]
        self.assertEqual(failed(HOME, FILES | {"kept-marked.txt.crdownload"}), ["marked file without its frame"])
        self.assertEqual(failed(HOME, set()), ["normal file without its frame"])
        self.assertEqual(failed(hits("/page"), FILES), ["marked file was asked for"])

    def test_requests_of_two_runs_can_be_compared(self):
        def run(port):
            headers = [("Host", f"127.0.0.1:{port}"), ("Sec-WebSocket-Key", str(port))]
            return PROBE.normal_requests([("/hit/normal-fetch", headers), ("/hit/marked-fetch", [])],
                                         f"http://127.0.0.1:{port}")
        self.assertEqual(run(4000), {"fetch": [["Host", "server-0"]]})
        self.assertEqual(run(4000), run(5000))


class PageTests(unittest.TestCase):
    def test_the_page_has_every_way_and_every_call_of_the_probe(self):
        for way in PROBE.WAYS:
            self.assertRegex(PROBE.PAGE, rf"\n  '?{way}'?: hit =>")
        calls = set(re.findall(r'of: "(\w+)\(', SWIFT))
        self.assertGreater(len(calls), 3)
        for call in calls:
            self.assertIn(f"window.{call} = ", PROBE.PAGE)
        actions = re.findall(r'openedTab\(by: "(\w+)"', SWIFT)
        self.assertEqual(actions, ["popup", "later"])
        for action in actions:
            self.assertRegex(PROBE.PAGE, rf"\b{action}: \(\) =>")

    def test_every_way_to_a_file_panel_is_tried_in_the_marked_tab(self):
        ways = re.search(r"const fileWays = \{(.*?)\n\};", PROBE.PAGE, re.S).group(1)
        names = re.findall(r"\n  (\w+): \(\) =>", ways)
        self.assertEqual(names, ["field", "open", "save", "directory"])
        self.assertIn(f"for way in {str(names).replace(chr(39), chr(34))} {{", SWIFT)
        for picker in ("showOpenFilePicker", "showSaveFilePicker", "showDirectoryPicker"):
            self.assertIn(picker, ways)
        for way in re.findall(r'askForFile\("(\w+)"', SWIFT):
            self.assertIn(way, names)

    def test_the_probe_uses_the_paths_that_are_judged(self):
        self.assertIn('page("answered?later")', SWIFT)
        self.assertIn('"hit/marked-typed"', SWIFT)
        for label in ("stays", "normal", "marked"):
            self.assertIn(f"loadFile('{label}'", SWIFT)
            self.assertIn(f'download("/slow/{label}")', SWIFT)

    def test_a_redirect_leads_to_the_second_server(self):
        with PROBE.Server() as other, PROBE.Server({"OTHER": other.origin}) as home:
            self.assertEqual(urlopen(f"{home.origin}/redirect/hit/normal-redirect").read(), b"hit")
            page = build_opener(HTTPRedirectHandler).open(f"{home.origin}/page?marked").read().decode()
            worker = urlopen(f"{home.origin}/worker.js").read().decode()
        self.assertEqual([path for path, _ in other.hits], ["/hit/normal-redirect"])
        self.assertIn(f"const other = '{other.origin}';", page)
        self.assertIn("const own = '';", page)
        self.assertIn(f"fetch('{other.origin}' + pathname", worker)

    def test_a_slow_answer_is_a_file(self):
        with PROBE.Server() as server, mock.patch.object(PROBE, "SLOW_SECONDS", 0):
            answer = urlopen(f"{server.origin}/slow/normal")
            self.assertEqual(answer.headers["Content-Disposition"], 'attachment; filename="kept-normal.txt"')
            self.assertEqual(answer.read(), b"file")

    def test_every_kind_of_request_is_counted(self):
        with PROBE.Server() as server:
            for method in ("GET", "HEAD", "POST"):
                urlopen(Request(f"{server.origin}/hit/{method}", method=method, data=b"" if method == "POST" else None))
            with socket.create_connection(("127.0.0.1", server.server_port)):
                urlopen(f"{server.origin}/hit/last").read()
        self.assertEqual([path for path, _ in server.hits],
                         ["/hit/GET", "/hit/HEAD", "/hit/POST", "/hit/last"])
        self.assertEqual(server.connections, 5)


if __name__ == "__main__":
    unittest.main()
