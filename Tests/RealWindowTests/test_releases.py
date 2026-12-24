# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Which releases the update tests use. No test may name a version that the next release makes wrong."""

import contextlib
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "scripts/real_window"), str(ROOT / "scripts")]
import release_feed
import releases
from scenarios import update


INFO = {"SUFeedURL": "https://example.com/appcast.xml"}


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder, self.opened = Path(folder.name), []

    def public(self, archive=b"archive", signature="c2lnbmF0dXJl", length=7):
        """Answers like the public feed and the public download."""
        appcast = release_feed.render_appcast(release_feed.load_config(), length=length, signature=signature,
                                              notes_html="<li>News</li>", pub_date="Thu, 24 Dec 2026 10:00:00 +0000")

        def answer(url, timeout):
            self.opened.append(url)
            return contextlib.closing(io.BytesIO(appcast.encode() if url.endswith(".xml") else archive))

        return mock.patch.object(releases, "urlopen", answer)

    def test_the_old_version_is_the_baseline_unless_somebody_names_another(self):
        baseline = json.loads(releases.BUILDS.read_text(encoding="utf-8"))["baseline"]["release"]
        for chosen, expected in ((None, baseline[1:]), ("", baseline[1:]), ("v0.3.4", "0.3.4")):
            environment = {} if chosen is None else {releases.UPDATE_FROM: chosen}
            with self.subTest(chosen=chosen), mock.patch.dict(os.environ, environment), self.public(), \
                    contextlib.redirect_stdout(io.StringIO()) as said:
                archive = releases.archive_before_the_update(self.folder)
                self.assertEqual(archive.name, f"Shaar-{expected}-macos.zip")
                self.assertIn(f"/download/v{expected}/", self.opened[-1])
                self.assertIn(expected, said.getvalue())

    def test_only_the_tag_of_a_release_is_taken(self):
        for tag in ("0.3.4", "v0.3", "v0.3.4/../../other", "v0.3.4\n"):
            with self.subTest(tag=tag), mock.patch.dict(os.environ, {releases.UPDATE_FROM: tag}), \
                    self.assertRaisesRegex(ValueError, "not the tag of a release"):
                releases.version_before_the_update()

    def test_version_archive_and_signature_come_from_the_same_feed(self):
        config = release_feed.load_config()
        with self.public():
            found = releases.published_archive(INFO, self.folder)
        self.assertEqual(self.opened, [INFO["SUFeedURL"], config.zip_url])
        self.assertEqual((found.version, found.signature, found.file.read_bytes()),
                         (config.bundle_version, "c2lnbmF0dXJl", b"archive"))

    def test_an_archive_that_does_not_fit_the_feed_is_refused(self):
        for wrong in ({"signature": None}, {"length": 8}):
            with self.subTest(wrong=wrong), self.public(**wrong), self.assertRaises(ValueError):
                releases.published_archive(INFO, self.folder)

    def test_an_installed_release_must_have_the_known_signature(self):
        with mock.patch.object(releases, "install", return_value="app") as install, \
                mock.patch.object(releases, "require_recorded_requirement") as require:
            releases.install_release("archive", "applications")
        install.assert_called_once_with("archive", "applications")
        require.assert_called_once_with("app")

    def test_a_candidate_has_no_feed_and_nothing_is_downloaded(self):
        browser, found = mock.Mock(info={}), mock.Mock()
        with self.public(), mock.patch.object(update, "clear_feed"):
            update.run(browser, found)
        found.not_tested.assert_called_once()
        self.assertEqual(self.opened, [])

    def test_the_workflow_hands_the_chosen_release_to_both_jobs(self):
        workflow = (ROOT / ".github/workflows/real-window.yml").read_text(encoding="utf-8")
        self.assertEqual(workflow.count("          UPDATE_FROM: ${{ inputs.update_from }}\n"), 2)


if __name__ == "__main__":
    unittest.main()
