# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The test servers put only their own names into a header, never the text of a request."""

import base64
import http.client
from pathlib import Path
import re
import sys
import unittest
from urllib.parse import parse_qs, urlencode, urlsplit

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts/real_window"
sys.path.insert(0, str(SCRIPTS))
import site_server
from scenarios import clear_site_data, dialogs, session

OTHER_NAMES = ("mallory", "", "alice; Path=/x", "alice\r\nX-Other: 1", "ALICE")


class SiteHandlerTests(unittest.TestCase):
    def site(self, handler):
        site = site_server.Site()
        self.addCleanup(site.server_close)
        self.addCleanup(site.shutdown)
        site.RequestHandlerClass = handler
        return site

    def ask(self, site, path, form=None, headers=None):
        """The answer itself, without following it."""
        connection = http.client.HTTPConnection("127.0.0.1", site.server_port, timeout=5)
        self.addCleanup(connection.close)
        body = None if form is None else urlencode(form)
        connection.request("GET" if body is None else "POST", path, body, headers or {})
        answer = connection.getresponse()
        answer.read()
        return answer

    def assert_refused(self, answer):
        self.assertEqual(answer.status, 400)
        for name in ("Set-Cookie", "Location", "Content-Disposition", "X-Other"):
            self.assertIsNone(answer.getheader(name))

    def test_everyone_whom_the_scenarios_sign_in_is_accepted(self):
        site = self.site(session.AccountHandler)
        scenarios = "".join(file.read_text(encoding="utf-8") for file in (SCRIPTS / "scenarios").glob("*.py"))
        calls = set(re.findall(r'\bsign_in\(browser, "([^"]+)", "([^"]+)"\)', scenarios))
        self.assertEqual({page for page, _ in calls}, set(session.SIGN_IN_PAGES))
        self.assertEqual({user for _, user in calls}, set(session.USERS))
        for page, user in sorted(calls):
            with self.subTest(page=page, user=user):
                answer = self.ask(site, "/sign-in", {"user": user, "page": page})
                self.assertEqual(answer.status, 303)
                self.assertEqual(answer.getheader("Location"), f"/account.html?name={page}")
                self.assertTrue(answer.getheader("Set-Cookie").startswith(f"{session.USER_COOKIE}={user}; "))

    def test_any_other_user_or_page_is_refused(self):
        site = self.site(session.AccountHandler)
        for text in OTHER_NAMES:
            with self.subTest(text=text):
                self.assert_refused(self.ask(site, "/sign-in", {"user": text, "page": "account"}))
                self.assert_refused(self.ask(site, "/sign-in", {"user": "alice", "page": text}))
        self.assert_refused(self.ask(site, "/sign-in", {}))

    def test_only_the_value_of_the_scenario_is_kept(self):
        site = self.site(clear_site_data.KeptHandler)
        self.assertEqual(self.ask(site, f"/keep?value={clear_site_data.VALUE}").status, 200)
        self.assert_refused(self.ask(site, "/keep"))
        for text in OTHER_NAMES:
            with self.subTest(text=text):
                self.assert_refused(self.ask(site, "/keep?" + urlencode({"value": text})))

    def test_only_the_downloads_of_the_pages_have_a_name(self):
        site = self.site(site_server.Handler)
        links = re.findall(r'href="(/download[^"]*)"', "".join(
            page.read_text(encoding="utf-8") for page in site_server.PAGES.glob("*.html")))
        self.assertEqual(len(links), 3)
        for link in links:
            with self.subTest(link=link):
                path = link.replace("&amp;", "&")
                name = parse_qs(urlsplit(path).query).get("name", [site_server.DOWNLOAD_NAME])[0]
                self.assertEqual(self.ask(site, path).getheader("Content-Disposition"),
                                 f'attachment; filename="{name}"')
        for text in ("other.txt", 'a"; x="b', "a\r\nX-Other: 1"):
            with self.subTest(text=text):
                self.assert_refused(self.ask(site, "/download?" + urlencode({"name": text})))

    def test_only_the_two_folders_ask_for_a_password(self):
        site = self.site(dialogs.SignInHandler)
        self.addCleanup(dialogs.SignInHandler.attempts.clear)
        for folder in dialogs.SIGN_IN_FOLDERS:
            with self.subTest(folder=folder):
                answer = self.ask(site, f"/{folder}/plain.html")
                self.assertEqual(answer.status, 401)
                self.assertEqual(answer.getheader("WWW-Authenticate"), f'Basic realm="{dialogs.REALM} {folder}"')
        token = base64.b64encode(f"{dialogs.USER}:{dialogs.PASSWORD}".encode()).decode()
        right = {"Authorization": f"Basic {token}"}
        self.assertEqual(self.ask(site, "/protected/plain.html", headers=right).status, 200)
        answer = self.ask(site, '/other"x/plain.html')
        self.assertEqual((answer.status, answer.getheader("WWW-Authenticate")), (200, None))


if __name__ == "__main__":
    unittest.main()
