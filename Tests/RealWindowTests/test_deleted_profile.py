# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the scenario says about a deleted profile that leaves something behind. The app itself runs only in CI."""

import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
import evidence
from saved_data import files_with
from scenarios import profiles as scenario

COPY, ENGINE = "/data/workspace-backups/workspace-1-1w-3t.json", "/data/Chromium/History"


class FilesWithTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)

    def write(self, name, contents, age=0):
        path = self.folder / name
        path.parent.mkdir(exist_ok=True)
        path.write_bytes(contents)
        os.utime(path, (time.time() - age,) * 2)
        return path

    def test_contents_in_both_forms_and_names_are_found(self):
        found = [self.write("a/eight", b"\0/?name=tern-one\0"), self.write("a/sixteen", "tern".encode("utf-16-le")),
                 self.write("b/tern.html", b"")]
        self.write("b/other", b"heron")
        (self.folder / "link").symlink_to(found[0])
        self.assertEqual(files_with("tern", self.folder, 0), found)

    def test_a_file_from_before_does_not_count(self):
        self.write("old", b"tern")
        self.assertEqual(files_with("tern", self.folder, time.time() + 60), [])

    def test_a_missing_folder_has_no_files(self):
        self.assertEqual(files_with("tern", self.folder / "none", 0), [])


class AccountWindowTests(unittest.TestCase):
    def run_case(self, closes=("account",)):
        """The checks that fail when one of the two shortcuts closes these windows."""
        found = evidence.Evidence(Path("unused"))
        case = mock.Mock(check=lambda name, passed, detail="": found.check("case", name, bool(passed), detail))
        shown = {"browser"}
        browser = case.browser
        browser.window.return_value = {"id": "browser"}
        browser.large_windows.side_effect = lambda: [{"id": name} for name in shown]
        browser.keyboard_window.return_value = {"title": "Apple sign-in"}
        case.desktop.key.side_effect = lambda *_: shown.difference_update(closes)
        with mock.patch.multiple(
                scenario, open_tabs=mock.DEFAULT, titles=mock.Mock(return_value=["Lake", "Mill"]),
                open_settings=lambda *_: shown.add("settings"), close_settings=lambda _: shown.discard("settings"),
                press_in_settings=lambda *_: shown.add("account"), wait_until=lambda probe, *_: probe()):
            scenario.account_window(case)
        return [check.name for check in found.checks if check.status == evidence.FAIL], len(found.checks)

    def test_both_shortcuts_are_checked(self):
        self.assertEqual(self.run_case(), ([], 6))

    def test_a_window_that_stays_or_takes_the_browser_window_along_is_seen(self):
        self.assertEqual(self.run_case(closes=())[0], ["Command-W closes the window for the account"])
        self.assertEqual(self.run_case(closes=("account", "browser"))[0][0],
                         "Command-W there leaves the browser window and its tabs")


class DeletedProfileTests(unittest.TestCase):
    def run_case(self, *, texts=(set(),), files=([COPY, ENGINE], [], []), names=("Personal",), mini=False,
                 open_mini=()):
        """The checks that fail, and those that ran, for what the app shows and what is on the disk each time."""
        found = evidence.Evidence(Path("unused"))
        case = mock.Mock(check=lambda name, passed, detail="": found.check("case", name, bool(passed), detail))
        shown = iter(texts)
        last = texts[-1]
        clock = iter(range(10_000))
        with mock.patch.multiple(
                scenario, create_profile=mock.DEFAULT, create_space=mock.DEFAULT, fill_profile=mock.DEFAULT,
                open_settings=mock.DEFAULT, close_settings=mock.DEFAULT, press=mock.DEFAULT, quit_app=mock.DEFAULT,
                delete_in_settings=mock.DEFAULT, files_of_pages=mock.Mock(side_effect=files),
                profile_names=mock.Mock(return_value=list(names)), mini_windows=mock.Mock(return_value=list(open_mini)),
                page_texts=lambda _: next(shown, last)), \
                mock.patch("time.sleep"), mock.patch("time.monotonic", lambda: next(clock)):
            scenario.deleted_profile(mini)(case)
        return ([check.name for check in found.checks if check.status == evidence.FAIL],
                [check.name for check in found.checks])

    def test_a_profile_that_is_gone_passes(self):
        failed, ran = self.run_case(texts=({"Deleting\u2026"}, set()), mini=True)
        self.assertEqual(failed, [])
        self.assertEqual(len(ran), 5)

    def test_a_question_is_seen_during_the_deletion_and_after_it(self):
        for texts in (({"Deleting\u2026", scenario.QUESTION}, set()), (set(), {scenario.QUESTION})):
            self.assertEqual(self.run_case(texts=texts)[0], ["no page asks whether to leave"])

    def test_a_file_that_stays_or_comes_back_at_quit_is_seen(self):
        for files in (([COPY, ENGINE], [COPY], [COPY]), ([COPY, ENGINE], [], [ENGINE])):
            self.assertEqual(self.run_case(files=files)[0], ["no file has anything of its pages"])

    def test_a_profile_that_stays_says_nothing_about_the_disk(self):
        failed, ran = self.run_case(texts=({"Delete"},), names=("Personal", scenario.SECOND_PROFILE))
        self.assertEqual(failed, ["the profile is gone"])
        self.assertNotIn("no file has anything of its pages", ran)

    def test_a_mini_window_that_stays_is_seen(self):
        self.assertEqual(self.run_case(mini=True, open_mini=({"id": 3},))[0], ["its Mini window closes"])

    def test_another_profile_is_not_deleted(self):
        for name, deletes in ((scenario.SECOND_PROFILE, True), ("Personal", False)):
            with mock.patch.multiple(scenario, press=mock.DEFAULT, press_in_settings=mock.DEFAULT,
                                     page_texts=mock.Mock(return_value={f"Delete {name}?"})) as given:
                try:
                    scenario.delete_in_settings(mock.Mock(), scenario.SECOND_PROFILE)
                except scenario.BrowserError:
                    pass
                pressed = [call.args[1] for call in given["press"].call_args_list]
            self.assertEqual("Delete" in pressed, deletes)

    def test_without_an_older_copy_nothing_is_deleted(self):
        failed, ran = self.run_case(files=([ENGINE],))
        self.assertEqual(failed, ran)


if __name__ == "__main__":
    unittest.main()
