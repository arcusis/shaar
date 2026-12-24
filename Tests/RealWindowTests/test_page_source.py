# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The source of a page is told from the page itself, and a second answer of the site from the first."""

from pathlib import Path
import sys
import unittest
from unittest import mock
from urllib.request import urlopen

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import page_source
from site_server import Site


def web_area(*pieces):
    return {"role": "AXWebArea", "children": [{"role": "AXStaticText", "value": piece} for piece in pieces]}


class PageSourceTests(unittest.TestCase):
    def shown(self, *pieces):
        with mock.patch.object(page_source, "app_nodes", return_value=[web_area(*pieces)]):
            return page_source.shown_text(mock.Mock())

    def test_a_source_in_pieces_is_read_as_one_text(self):
        text = self.shown("5", "<p ", "id", "=\"", "cormorant", "\">", "Request number 12", "</p>", "6")
        self.assertEqual(page_source.request_number(text), 12)

    def test_the_page_itself_is_no_source(self):
        self.assertEqual(page_source.request_number(self.shown("Request number 12")), 0)
        self.assertEqual(page_source.request_number(""), 0)

    def test_only_a_later_answer_counts_as_loaded_again(self):
        for number, newer in ((1, 0), (2, 2)):
            text = f'<p id="cormorant">Request number {number}</p>'
            with (self.subTest(number=number),
                  mock.patch.object(page_source, "shown_text", return_value=page_source.without_spaces(text))):
                self.assertEqual(page_source.newer_request(mock.Mock(), 1), newer)

    def test_the_site_counts_the_requests_for_the_page_only(self):
        site = Site(handler=page_source.CountingHandler)
        self.addCleanup(site.server_close)
        self.addCleanup(site.shutdown)

        def number(path):
            with urlopen(site.origin + path) as answer:
                return page_source.request_number(page_source.without_spaces(answer.read().decode()))
        first = number("/harbour?name=harbour")
        self.assertGreater(first, 0)
        self.assertEqual(number("/lantern"), 0)
        self.assertEqual(number("/harbour?name=harbour"), first + 1)


if __name__ == "__main__":
    unittest.main()
