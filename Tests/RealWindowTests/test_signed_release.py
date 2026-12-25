# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The test of the signed files of a draft release: which files it takes, and who gets the token."""

import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts/real_window"
sys.path[:0] = [str(SCRIPTS), str(ROOT / "scripts")]
from browser import BrowserError
import crash_reports
import evidence
import first_start
import release_feed
import releases
from scenarios import public_update, signed_update, update
import signed_release


FILES = {"Shaar.dmg": b"image", "Shaar.zip": b"archive", "appcast.xml": b"feed"}
DIGESTS = {name: hashlib.sha256(data).hexdigest() for name, data in FILES.items()}


def release(tag="v1.2.3", draft=True, names=tuple(FILES)):
    return {"tag_name": tag, "draft": draft, "assets": [{"name": name, "id": number}
                                                        for number, name in enumerate(names)]}


class DraftTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.directory = Path(folder.name) / "release"

    def read(self, pages, digests=DIGESTS, files=FILES):
        def download(_repository, asset, file):
            file.write_bytes(files[list(FILES)[asset]])

        with (mock.patch.object(signed_release, "gh", return_value=json.dumps(pages)) as gh,
              mock.patch.object(signed_release, "download_asset", download),
              contextlib.redirect_stdout(io.StringIO())):
            signed_release.read("owner/repo", "v1.2.3", digests, self.directory)
        return gh

    def test_it_takes_the_three_files_of_the_draft(self):
        self.read([[release("v1.2.2", draft=False)], [release()]])
        self.assertEqual({file.name: file.read_bytes() for file in self.directory.iterdir()}, FILES)

    def test_a_published_release_another_tag_or_two_drafts_are_refused(self):
        for releases in ([], [release(draft=False)], [release("v1.2.4")], [release(), release()]):
            with self.subTest(releases=len(releases)), self.assertRaisesRegex(SystemExit, "expected one"):
                self.read([releases])

    def test_a_missing_or_an_additional_file_is_refused(self):
        for names in (("Shaar.dmg", "Shaar.zip"), (*FILES, "other.zip")):
            with self.subTest(names=names), self.assertRaisesRegex(SystemExit, "expected"):
                self.read([[release(names=names)]])
        self.assertFalse(self.directory.exists())

    def test_each_changed_file_is_refused(self):
        for name in FILES:
            with self.subTest(name=name), tempfile.TemporaryDirectory() as folder:
                self.directory = Path(folder) / "release"
                with self.assertRaisesRegex(SystemExit, f"{name} has SHA-256"):
                    self.read([[release()]], files={**FILES, name: b"changed"})

    def test_a_missing_digest_stops_before_github_is_asked(self):
        for digest in ("", "0" * 63, "G" * 64, "0" * 64 + "\n"):
            with self.subTest(digest=digest), mock.patch.object(signed_release, "find_draft") as find:
                with self.assertRaisesRegex(SystemExit, "No SHA-256 for Shaar.zip"):
                    signed_release.read("owner/repo", "v1.2.3", {**DIGESTS, "Shaar.zip": digest}, self.directory)
                find.assert_not_called()

    def test_the_scripts_refuse_to_run_outside_a_runner(self):
        environment = {key: value for key, value in os.environ.items() if key != "GITHUB_ACTIONS"}
        for arguments in (("signed_release.py", "install"), ("first_start.py",)):
            with self.subTest(script=arguments[0]):
                done = subprocess.run([sys.executable, SCRIPTS / arguments[0], *arguments[1:], "--directory", "."],
                                      env=environment, capture_output=True, text=True)
                self.assertEqual(done.returncode, 2)
                self.assertIn("GitHub Actions only", done.stderr)


class WorkflowTests(unittest.TestCase):
    def setUp(self):
        workflow = (ROOT / ".github/workflows/real-window.yml").read_text(encoding="utf-8")
        self.others, self.job = workflow.split("\n  signed:\n", 1)

    def test_only_the_step_that_reads_the_draft_gets_the_token(self):
        steps = re.split(r"\n      - ", self.job)
        with_token = [step for step in steps if re.search(r"github\.token|secrets\.|GH_TOKEN|GITHUB_TOKEN", step)]
        self.assertEqual(len(with_token), 1)
        self.assertIn("signed_release.py read", with_token[0])
        self.assertIn("persist-credentials: false", self.job)
        self.assertEqual(self.job.count("persist-credentials"), self.job.count("actions/checkout@"))

    def test_only_this_job_may_write_and_only_when_a_person_starts_it(self):
        self.assertNotIn(": write", self.others)
        self.assertEqual(re.findall(r"\w+: write", self.job), ["contents: write"])
        self.assertIn("if: ${{ github.event_name == 'workflow_dispatch' && inputs.draft_tag }}", self.job)

    def test_the_signed_files_are_never_uploaded(self):
        self.assertIn("SIGNED_RELEASE: ${{ github.workspace }}/build/signed-release\n", self.job)
        self.assertEqual(re.findall(r"^          path: (.+)$", self.job, re.MULTILINE), ["build/real-window/"])

    def test_the_other_jobs_do_not_run_with_a_draft(self):
        select = self.others.split("\n  select:\n", 1)[1].split("\n  test:\n", 1)[0]
        self.assertIn("    if: ${{ !inputs.draft_tag }}\n", select)


class FeedTests(unittest.TestCase):
    def appcast(self, signature="c2lnbmF0dXJl"):
        config = release_feed.load_config()
        return release_feed.render_appcast(config, length=7, signature=signature, notes_html="<li>News</li>",
                                           pub_date="Thu, 24 Dec 2026 10:00:00 +0000")

    def offer(self, appcast):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        archive = Path(folder.name) / "Shaar.zip"
        archive.write_bytes(b"archive")
        feed = signed_update.feed_with(Path(folder.name), archive, appcast)
        self.addCleanup(feed.server.server_close)
        self.addCleanup(feed.server.shutdown)
        return feed, (Path(folder.name) / "appcast.xml").read_text(encoding="utf-8")

    def test_only_the_address_of_the_archive_changes(self):
        feed, offered = self.offer(self.appcast())
        local = feed.url.replace("appcast.xml", "Shaar.zip")
        self.assertTrue(local.startswith("http://127.0.0.1:"))
        self.assertEqual(offered, self.appcast().replace(release_feed.load_config().zip_url, local))

    def test_an_appcast_without_a_signature_or_with_a_second_address_is_refused(self):
        twice = self.appcast().replace("News", release_feed.load_config().zip_url)
        for appcast in (self.appcast(signature=None), twice):
            with self.subTest(length=len(appcast)), self.assertRaises(BrowserError):
                self.offer(appcast)

    def test_the_control_has_the_same_length_and_one_other_byte(self):
        with tempfile.TemporaryDirectory() as folder:
            source, target = Path(folder) / "good", Path(folder) / "changed"
            source.write_bytes(bytes(range(200)))
            signed_update.change_one_byte(source, target)
            pairs = list(zip(source.read_bytes(), target.read_bytes(), strict=True))
        self.assertEqual(sum(first != second for first, second in pairs), 1)


class InstalledBuildTests(unittest.TestCase):
    """The new build shows its own notice first, then installs the archive of the draft."""

    def answer(self, comes=True, visible=True, field=True):
        steps, order = mock.Mock(), []
        steps.check.side_effect = lambda name, passed, *_: order.append((name, bool(passed))) or bool(passed)
        steps.browser.desktop.key.side_effect = lambda *keys: order.append(keys)
        steps.browser.element.return_value, steps.browser.windows.return_value = field, []
        shown = [comes]

        def press(_browser, name, *_roles):
            order.append(name)
            shown[0] = False

        with (mock.patch.object(update, "find", lambda *_args, **_more: {} if shown[0] else None),
              mock.patch.object(update, "update_window_is_visible", return_value=visible),
              mock.patch.object(update, "wait_until", lambda condition, *_: condition()),
              mock.patch.object(update, "press", press), mock.patch("time.sleep"),
              mock.patch.object(update, "choose_menu", lambda _browser, *names: order.append(names))):
            update.answer_notice(steps)
        steps.not_tested.assert_not_called()
        return order

    def test_the_notice_is_answered_before_command_t(self):
        rest = [update.LATER, ("Remind Me Later closes the notice", True), ("t", "cmd"),
                ("after the notice, Command-T opens the address field", True)]
        self.assertEqual(self.answer(), [(update.NOTICE, True), *rest])
        self.assertEqual(self.answer(visible=False), [(update.NOTICE, False), ("Window", "Software Update"), *rest])

    def test_a_missing_notice_and_a_dead_command_t_are_red(self):
        self.assertEqual(self.answer(comes=False), [(update.NOTICE, False)])
        self.assertEqual(self.answer(field=None)[-1], ("after the notice, Command-T opens the address field", False))

    def test_each_case_that_opens_a_page_answers_the_notice_first(self):
        for case, then in ((update.update_after_notice, ("open_kept_page", "update_with_kept_page")),
                           (update.accept_after_notice, ("accept_with_unsaved_page",)),
                           (update.postpone_after_notice, ("postpone_with_unsaved_page",))):
            calls, names = mock.Mock(), ("answer_notice", *then)
            with self.subTest(case=case.__name__), \
                    mock.patch.multiple(update, **{name: getattr(calls, name) for name in names}):
                case("steps")
                self.assertEqual(calls.mock_calls, [getattr(mock.call, name)("steps") for name in names])

    def test_a_notice_of_the_old_version_is_answered_only_when_it_comes(self):
        for shown in ({}, None):
            with self.subTest(shown=shown), mock.patch.object(update, "find", return_value=shown), \
                    mock.patch.object(update, "answer_notice") as answer:
                update.answer_notice_if_it_comes(mock.Mock())
                self.assertEqual(answer.call_count, int(shown is not None))

    def test_each_update_of_the_old_version_answers_its_notice_first(self):
        calls = mock.Mock()
        with mock.patch.object(signed_update, "answer_notice_if_it_comes", calls.answer), \
                mock.patch.object(signed_update, "accept_with_unsaved_page", calls.accept):
            signed_update.update_with_an_unsaved_page("steps")
        self.assertEqual(calls.mock_calls, [mock.call.answer("steps"), mock.call.accept("steps")])
        steps = mock.Mock()
        with mock.patch.object(signed_update, "answer_notice_if_it_comes", side_effect=InterruptedError), \
                self.assertRaises(InterruptedError):
            signed_update.update_with_a_page(mock.Mock(), steps)
        steps.browser.open.assert_not_called()

    def test_the_new_build_gets_the_archive_and_the_signature_of_the_draft(self):
        config = release_feed.load_config()
        with tempfile.TemporaryDirectory() as folder:
            release, directory = Path(folder) / "release", Path(folder) / "feed"
            release.mkdir()
            directory.mkdir()
            (release / config.zip_name).write_bytes(b"archive")
            for signature in ("c2lnbmF0dXJl", None):
                appcast = release_feed.render_appcast(config, length=7, signature=signature, notes_html="<li>News</li>",
                                                      pub_date="Thu, 24 Dec 2026 10:00:00 +0000")
                (release / config.appcast_name).write_text(appcast, encoding="utf-8")
                if not signature:
                    with self.assertRaises(BrowserError):
                        signed_update.signed_archive(release, directory)
                    continue
                found = signed_update.signed_archive(release, directory)
                self.assertEqual((found.file.parent, found.file.read_bytes()), (directory, b"archive"))
                self.assertEqual((found.signature, found.version), (signature, config.bundle_version))
                self.assertEqual((release / config.appcast_name).read_text(encoding="utf-8"), appcast)


class PublicUpdateTests(unittest.TestCase):
    def run_with(self, info, build=12):
        browser, found = mock.Mock(info=info), mock.Mock()
        found.check.side_effect = lambda _case, _name, passed, *_: passed
        browser.app.with_name.return_value = "stored"
        with (mock.patch.object(public_update, "published", return_value=mock.Mock(build_version=build)),
              mock.patch.object(update, "clear_feed"), mock.patch.object(update, "replaced_app", mock.MagicMock()),
              mock.patch.object(subprocess, "run"), mock.patch.object(update, "run_case") as case):
            public_update.run(browser, found)
        return found, case

    def test_only_a_release_with_an_older_build_than_the_feed_is_updated(self):
        info = {"SUFeedURL": "https://example.com/appcast.xml", "CFBundleVersion": "11"}
        self.assertEqual(self.run_with(info)[1].call_count, 1)
        found, case = self.run_with(info, build=11)
        case.assert_not_called()
        self.assertFalse(found.check.call_args.args[2])
        found, case = self.run_with({"CFBundleVersion": "11"})
        case.assert_not_called()
        found.not_tested.assert_called_once()


class FirstStartTests(unittest.TestCase):
    def test_the_disk_image_is_found_where_macos_shows_it(self):
        with tempfile.TemporaryDirectory() as folder:
            image, other = Path(folder) / "Shaar.dmg", Path(folder) / "Other.dmg"
            images = {"images": [
                {"image-path": str(other), "system-entities": [{"mount-point": "/Volumes/Other"}]},
                {"image-path": str(image), "system-entities": [{"dev-entry": "/dev/disk9"},
                                                               {"mount-point": "/Volumes/Shaar"}]}]}
            self.assertEqual(first_start.mount_point(images, image), Path("/Volumes/Shaar"))
            self.assertIsNone(first_start.mount_point(images, Path(folder) / "Missing.dmg"))

    def case(self, *buttons, owner="CoreServicesUIAgent"):
        frame = {"x": 1, "y": 2, "width": 30, "height": 10}
        said = {"role": "AXStaticText", "value": "\u201cShaar\u201d is an app downloaded from the Internet."}
        tree = {"role": "AXApplication", "children": [
            said, *({"role": "AXButton", "title": title, "frame": frame} for title in buttons)]}
        case = mock.Mock()
        case.desktop.windows.return_value = [{"owner": owner, "pid": 7, "alpha": 1}]
        case.desktop.tree.return_value = tree
        return case

    def question(self, *buttons, **more):
        return first_start.open_question(self.case(*buttons, **more))

    def test_a_question_that_comes_after_the_process_is_waited_for(self):
        case = self.case("Cancel", "Open")
        question, case.browser.running.return_value, case.browser.window.return_value = (
            case.desktop.windows.return_value, 9, None)
        case.desktop.windows.side_effect = [[], [], *[question] * 9]
        with mock.patch("time.sleep"):
            asking, said, button = first_start.wait_for_question(case)
        self.assertEqual((asking, button["title"]), (7, "Open"))
        self.assertIn("from the Internet", said)

    def test_a_window_without_a_question_ends_the_wait(self):
        case = self.case("Open", owner="Finder")
        case.browser.running.return_value, case.browser.window.return_value = 9, {"id": 1}
        with mock.patch("time.sleep") as sleep:
            self.assertIsNone(first_start.wait_for_question(case))
        self.assertEqual(sleep.call_count, 1)

    def test_a_crash_of_the_first_start_is_red_also_when_the_start_stops(self):
        with tempfile.TemporaryDirectory() as folder:
            found = evidence.Evidence(Path(folder) / "evidence")
            case = mock.Mock(evidence=found)
            case.browser.info = {"CFBundleExecutable": "Program", "CFBundleShortVersionString": "1.2.3"}

            def crashes(_case):
                (Path(folder) / "Program-2026-12-24-010203.ips").write_text("{}\n{}")
                raise RuntimeError("the test tool stopped")

            with (mock.patch.object(crash_reports.reports_about, "__defaults__", ((Path(folder),),)),
                  mock.patch.multiple(crash_reports, SETTLE_SECONDS=0, log_around=mock.Mock(return_value=[]),
                                      memory=mock.Mock(return_value=[])),
                  mock.patch.object(first_start, "APP", Path(folder) / "Shaar.app"),
                  mock.patch.object(first_start, "first_start", crashes), contextlib.redirect_stdout(io.StringIO())):
                with self.assertRaises(RuntimeError):
                    first_start.watched_start(case)
            self.assertEqual([(check.case, check.name, check.status) for check in found.checks],
                             [(first_start.CASE, crash_reports.CHECK, evidence.FAIL)])

    def test_only_a_question_of_macos_with_open_is_answered(self):
        _, said, button = self.question("Cancel", "Open")
        self.assertIn("from the Internet", said)
        self.assertEqual(button["title"], "Open")
        self.assertIsNone(self.question("Move to Trash", "Done"))
        self.assertIsNone(self.question("Open Settings", "Cancel"))
        self.assertIsNone(self.question("Open", owner="Finder"))


if __name__ == "__main__":
    unittest.main()
