# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the scenarios of the real-window tests decide without the app. The app itself runs only in CI."""

import ast
import contextlib
import io
import itertools
import json
import os
from pathlib import Path
import plistlib
import sys
import tempfile
import time
import unittest
from unittest import mock
from unittest.mock import patch
from urllib.request import HTTPRedirectHandler, Request, build_opener, urlopen

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts/real_window"
sys.path.insert(0, str(SCRIPTS))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import desktop
from desktop import REFUSALS, DesktopError
import evidence
from fake_desktop import fake_desktop
import install_build
import run as runner
import select_runs
import site_server
from scenarios import (clear_site_data, departures, dialogs, location_answers, multiple_windows,
                       permissions, pip_return_cases, private_windows, public_sites, save_and_open,
                       space_that_closes, upgrade_retention)

WAITING = {"clear_history": 71, "clear_site_data": 71}


def case_names(tree):
    """The texts that a scenario builds its case names from: keys of a dictionary, and what a Case is made with."""
    for node in ast.walk(tree):
        named = []
        if isinstance(node, ast.Dict):
            named = [key for key in node.keys if key]
        elif isinstance(node, ast.DictComp):
            named = [node.key]
        elif isinstance(node, ast.Call) and getattr(node.func, "id", "").endswith("Case"):
            named = node.args
        for part in (part for item in named for part in ast.walk(item)):
            if isinstance(part, ast.Constant) and isinstance(part.value, str):
                yield part.value


class ScenarioListTests(unittest.TestCase):
    def test_every_scenario_file_has_a_run_function(self):
        for name in runner.available_scenarios():
            with self.subTest(scenario=name):
                text = (runner.SCENARIOS / f"{name}.py").read_text(encoding="utf-8")
                self.assertIn("def run(browser: Browser, evidence: Evidence) -> None:", text)

    def test_no_case_has_a_name_that_an_artifact_path_refuses(self):
        """Every case has a folder of its own, and one such name keeps all pictures of its job from being uploaded."""
        refused = set('":<>|*?\r\n')
        checked = 0
        for name in runner.available_scenarios():
            tree = ast.parse((runner.SCENARIOS / f"{name}.py").read_text(encoding="utf-8"))
            for text in case_names(tree):
                checked += 1
                with self.subTest(scenario=name, case=text):
                    self.assertFalse(refused & set(text))
        self.assertGreater(checked, 200)

    def test_full_run_splits_into_ordered_shards(self):
        available = set(runner.available_scenarios())
        shards = select_runs.shards_for([], available)
        names = [item["name"] for item in shards]
        self.assertLessEqual(set(select_runs.MINUTES), {name for name, _ in select_runs.SHARDS})
        minutes = [select_runs.MINUTES.get(name, 0) for name in names]
        self.assertEqual(minutes, sorted(minutes, reverse=True))  # The longest start first.
        prompts = next(item["scenarios"].split(",") for item in shards if item["name"] == "prompts")
        self.assertLess(prompts.index("notifications"), prompts.index("permissions"))
        self.assertEqual(prompts[-1], "screen_sharing")
        documents = next(item["scenarios"].split(",") for item in shards if item["name"] == "documents")
        self.assertLess(documents.index("pdf_viewer"), documents.index("printing"))
        covered = [name for item in shards for name in item["scenarios"].split(",")]
        self.assertEqual(sorted(covered), sorted(available))  # Every scenario in one job only.

    def test_nothing_waits_for_an_engine_that_is_older_than_the_pinned_one(self):
        pinned = select_runs.engine_number(select_runs.engine_tag(select_runs.ENGINE_PIN))
        candidate = json.loads(select_runs.BUILDS.read_text(encoding="utf-8"))["candidate"]
        waiting = {**select_runs.NEEDS_ENGINE, **{f"before_engine {key}": int(key)
                                                  for key in candidate.get("before_engine", {})}}
        self.assertEqual({name: engine for name, engine in waiting.items() if engine < pinned}, {})
        self.assertLessEqual(set(select_runs.NEEDS_ENGINE), set(runner.available_scenarios()))

    @mock.patch.dict(select_runs.NEEDS_ENGINE, WAITING, clear=True)
    def test_scenarios_for_a_newer_engine_wait_until_it_is_pinned(self):
        available = set(runner.available_scenarios()) - select_runs.ONLY_BY_NAME
        waiting = set(WAITING)
        for engine, left_out in ((None, waiting), (70, waiting), (71, set()), (72, set())):
            with self.subTest(engine=engine):
                chosen = select_runs.default_scenarios(available, engine)
                self.assertEqual(available - set(chosen), left_out)

    def outputs(self, tag, *arguments):
        """What the workflow gets from select_runs.py while this engine is pinned and run 199 is the newest."""
        with tempfile.TemporaryDirectory() as directory:
            pin, output = Path(directory) / "pin.json", Path(directory) / "output"
            pin.write_text(json.dumps({"releaseTag": tag}), encoding="utf-8")
            with (mock.patch.object(select_runs, "ENGINE_PIN", pin), mock.patch("builtins.print"),
                  mock.patch.dict("os.environ", GITHUB_OUTPUT=str(output), GITHUB_REPOSITORY="owner/repo"),
                  mock.patch.object(install_build, "newest_production_run", return_value=199),
                  mock.patch("sys.argv", ["select_runs.py", *arguments])):
                select_runs.main()
            return dict(line.split("=", 1) for line in output.read_text(encoding="utf-8").splitlines())

    def selection(self, tag, *arguments):
        result = self.outputs(tag, *arguments)
        names = {name for item in json.loads(result["shards"]) for name in item["scenarios"].split(",")}
        return names, result["full_run"]

    @mock.patch.dict(select_runs.NEEDS_ENGINE, WAITING, clear=True)
    def test_a_full_run_follows_the_pinned_engine_and_a_named_scenario_always_runs(self):
        available = set(runner.available_scenarios()) - select_runs.ONLY_BY_NAME
        waiting = set(WAITING)
        self.assertEqual(self.selection("engine-1.2.3-shaar.70"), (available - waiting, "true"))
        self.assertEqual(self.selection("engine-1.2.3-shaar.72"), (available, "true"))
        self.assertEqual(self.selection("engine-1.2.3-shaar.70", "--scenarios", "clear_history"),
                         ({"clear_history"}, "false"))

    def test_only_a_pull_request_is_compared_with_production(self):
        changed = ["scripts/real_window/scenarios/clear_history.py"]
        with mock.patch.object(select_runs, "changed_paths", return_value=changed) as changes:
            for by_hand in ((), ("--pull-request", "false")):
                self.assertEqual(self.outputs("engine-1.2.3-shaar.72", *by_hand)["full_run"], "true")
            changes.assert_not_called()
            names, full_run = self.selection("engine-1.2.3-shaar.72", "--pull-request", "true")
        self.assertEqual((names, full_run), ({"clear_history"}, "false"))
        workflow = (select_runs.ROOT / ".github/workflows/real-window.yml").read_text(encoding="utf-8")
        select = workflow.split("\n  select:\n", 1)[1].split("\n  test:\n", 1)[0]
        self.assertNotIn("--pull-request", select)
        self.assertIn('--scenarios "$SCENARIOS"', select)

    def test_a_pull_request_that_changes_the_app_is_told_that_another_app_is_tested(self):
        harness, app = "scripts/real_window/steps.py", "Sources/ArcusisBrowser/MacPermissions.swift"
        for changed, arguments, told in (([harness, app], (), True), ([harness], (), False),
                                         ([harness, app], ("--build", "baseline"), False)):
            with (self.subTest(changed=changed, arguments=arguments), tempfile.TemporaryDirectory() as directory,
                  mock.patch.object(select_runs, "changed_paths", return_value=changed),
                  mock.patch.object(select_runs, "candidate_metadata",
                                    return_value={"headBranch": "production", "headSha": "c5a75407ec747a0c"})):
                summary = Path(directory) / "summary"
                summary.touch()
                with mock.patch.dict("os.environ", GITHUB_STEP_SUMMARY=str(summary)):
                    self.outputs("engine-1.2.3-shaar.72", "--pull-request", "true", *arguments)
                text = summary.read_text(encoding="utf-8")
                self.assertEqual("App: production c5a75407e, not this pull request." in text, told)
                self.assertEqual("candidate_run" in text, told)

    def test_a_measurement_runs_only_when_it_is_named(self):
        self.assertLessEqual(select_runs.ONLY_BY_NAME, set(runner.available_scenarios()))
        for name in select_runs.ONLY_BY_NAME:
            for engine in (None, 71, 99):
                self.assertNotIn(name, select_runs.default_scenarios(set(runner.available_scenarios()), engine))
            self.assertEqual(self.selection("engine-1.2.3-shaar.71", "--scenarios", name), ({name}, "false"))

    @mock.patch.dict(select_runs.NEEDS_ENGINE, WAITING, clear=True)
    def test_a_release_run_leaves_out_no_other_scenario(self):
        for tag in ("engine-1.2.3-shaar.70", "unknown"):
            with self.subTest(tag=tag):
                self.assertEqual(self.selection(tag, "--release", "true", "--build", "both"),
                                 (set(runner.available_scenarios()) - select_runs.ONLY_BY_NAME, "true"))
        for arguments in (("--scenarios", "clear_history"), ("--build", "candidate")):
            with self.subTest(arguments=arguments), contextlib.redirect_stderr(io.StringIO()):
                self.assertRaises(SystemExit, self.selection, "engine-1.2.3-shaar.70", "--release", "true", *arguments)

    def test_the_candidate_is_chosen_once_for_all_jobs(self):
        tag = "engine-1.2.3-shaar.71"
        for arguments, run in (((), "199"), (("--candidate-run", "7"), "7"), (("--build", "candidate"), "199"),
                               (("--build", "baseline"), "")):
            with self.subTest(arguments=arguments):
                self.assertEqual(self.outputs(tag, *arguments)["candidate_run"], run)
        workflow = (select_runs.ROOT / ".github/workflows/real-window.yml").read_text(encoding="utf-8")
        select, rest = workflow.split("\n  select:\n", 1)[1].split("\n  test:\n", 1)
        test, verify = rest.split("\n  verify:\n", 1)
        self.assertIn("candidate_run: ${{ steps.select.outputs.candidate_run }}", select)
        self.assertIn('--candidate-run "$CANDIDATE_RUN"', select)
        self.assertIn("CANDIDATE_RUN: ${{ needs.select.outputs.candidate_run }}", test)
        self.assertNotIn("inputs.candidate_run", test)
        # verify asks whether a person chose the candidate, so it gets what that person typed.
        self.assertIn("CANDIDATE_RUN: ${{ inputs.candidate_run }}", verify)

    def test_every_step_that_judges_knows_that_it_is_a_release_run(self):
        workflow = (select_runs.ROOT / ".github/workflows/real-window.yml").read_text(encoding="utf-8")
        for script in ("select_runs.py", "run.py", "verify_shards.py"):
            step = workflow[:workflow.index(f"python3 scripts/real_window/{script}")].rsplit("- ", 1)[1]
            command = workflow[workflow.index(f"python3 scripts/real_window/{script}"):].split("\n      - ", 1)[0]
            self.assertIn("RELEASE: ${{ inputs.release }}", step, script)
            self.assertIn('--release "$RELEASE"', command, script)

    def test_a_change_of_a_split_scenario_runs_all_its_files(self):
        available = set(runner.available_scenarios())
        changed = ["scripts/real_window/scenarios/own_fullscreen_window.py"]
        self.assertEqual(select_runs.scenarios_for(changed, available),
                         ["own_fullscreen_window", "own_window_departures", "own_window_rounds"])
        self.assertLessEqual({part for parts in select_runs.SPLIT.values() for part in parts}, available)

    def test_subset_selects_only_needed_shards(self):
        available = set(runner.available_scenarios())
        shards = select_runs.shards_for(["downloads", "launch"], available)
        self.assertEqual(shards, [
            {"name": "core", "scenarios": "launch"},
            {"name": "files", "scenarios": "downloads"},
        ])


class OpenPanelChromeTests(unittest.TestCase):
    def panel_tree(self, title="Open File", ok_title="Open", prompt=None):
        children = [
            {
                "role": "AXBrowser",
                "children": [{"role": "AXTextField", "value": "Shaar upload files"}],
            },
            {
                "role": "AXOutline",
                "children": [{"role": "AXStaticText", "value": "Upload folder"}],
            },
            {"role": "AXButton", "identifier": "CancelButton", "title": "Cancel"},
            {"role": "AXButton", "identifier": "OKButton", "title": ok_title},
        ]
        if prompt is not None:
            children.insert(0, {"role": "AXStaticText", "value": prompt})
        return {
            "role": "AXApplication",
            "children": [
                {
                    "role": "AXWindow",
                    "subrole": "AXDialog",
                    "identifier": "open-panel",
                    "title": title,
                    "children": [{"role": "AXSplitGroup", "children": children}],
                },
                {
                    "role": "AXWindow",
                    "subrole": "AXStandardWindow",
                    "title": "Upload",
                    "children": [],
                },
            ],
        }

    def test_ignores_file_browser_and_sidebar_entries(self):
        buttons, upload = save_and_open.open_panel_chrome(self.panel_tree())
        self.assertEqual(buttons, ["Cancel", "Open"])
        self.assertEqual(upload, [])

    def test_catches_upload_in_button_title_or_prompt(self):
        buttons, upload = save_and_open.open_panel_chrome(self.panel_tree(ok_title="Upload"))
        self.assertEqual(buttons, ["Cancel", "Upload"])
        self.assertEqual(upload, ["Upload"])

        _, title_upload = save_and_open.open_panel_chrome(self.panel_tree(title="Upload File"))
        self.assertEqual(title_upload, ["Upload File"])

        _, prompt_upload = save_and_open.open_panel_chrome(
            self.panel_tree(prompt="Choose files to upload"))
        self.assertEqual(prompt_upload, ["Choose files to upload"])


class PipReturnCasesTests(unittest.TestCase):
    def test_two_displays_records_not_tested_on_single_display_runner(self):
        with tempfile.TemporaryDirectory() as directory:
            ev = evidence.Evidence(Path(directory))
            desktop = fake_desktop()
            desktop.session.return_value = {
                "screens": [{"frame": {"x": 0, "y": 0, "width": 1024, "height": 768}, "scale": 1}],
            }
            app = mock.Mock(desktop=desktop)
            pip_return_cases.two_displays(app, ev)
            self.assertEqual(len(ev.checks), 1)
            check = ev.checks[0]
            self.assertEqual((check.case, check.name, check.status),
                             ("two displays", "multi-display automatic picture-in-picture", evidence.NOT_TESTED))
            self.assertEqual(check.detail, "runner has only 1 display")

    def finder_departure(self, frontmost="Finder"):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        app = mock.Mock(info={"CFBundleName": "Shaar"}, desktop=fake_desktop(mock.MagicMock))
        app.desktop.session.return_value = {"frontmostPID": 3, "frontmost": frontmost}
        app.floating_windows.return_value = []
        ev = evidence.Evidence(Path(directory.name))
        return pip_return_cases.Departure(app, ev, "Finder", pip_return_cases.VIDEO, False), ev

    def test_shaar_must_not_become_active_once_its_page_is_visible_again(self):
        def status(*activated, visible=100, finder_first=True, closed=True, frontmost="Finder"):
            departure, ev = self.finder_departure(frontmost)
            apps = [{"ms": 0, "app": "Finder", "event": "active"}, {"ms": 5, "app": "desktop", "event": "ended"},
                    *({"ms": ms, "app": "Shaar", "event": "active"} for ms in activated)]
            pip_return_cases.check_not_activated(departure, "round 1", finder_first, closed,
                                                 {"apps": apps, "page visible": visible})
            return ev.checks[0].status

        self.assertEqual(status(), evidence.PASS)
        self.assertEqual(status(frontmost="Shaar"), evidence.FAIL)
        self.assertEqual(status(400), evidence.FAIL)
        self.assertEqual(status(6, 400), evidence.FAIL)
        self.assertEqual(status(6), evidence.NOT_TESTED)
        self.assertEqual(status(6, visible=None), evidence.NOT_TESTED)
        self.assertEqual(status(finder_first=False), evidence.NOT_TESTED)
        self.assertEqual(status(closed=False), evidence.NOT_TESTED)

    def test_finder_is_active_before_the_other_app_ends(self):
        departure, ev = self.finder_departure()
        now = time.time()
        log = [{"time": now - 5, "event": "NSWorkspaceDidActivateApplicationNotification", "app": "desktop"},
               {"time": now + 5, "event": "NSWorkspaceDidActivateApplicationNotification", "app": "Finder"},
               {"time": now + 5, "event": "Spaces", "spaces": []},
               {"time": now + 6, "event": "NSWorkspaceDidTerminateApplicationNotification", "app": "desktop"}]
        departure.log = departure.view.path("round 1-macos.jsonl")
        departure.log.parent.mkdir(parents=True)
        departure.log.write_text("".join(json.dumps(item) + "\n" for item in log))
        site = departure.browser.site
        site.state.return_value = {"pictureInPicture": False}
        site.events.return_value = [
            {"at": now + at, "received": 0, "event": "visibilitychange", "data": {}, "state": {"hidden": hidden}}
            for at, hidden in ((6, True), (7, False))]
        departure.browser.keyboard_window.return_value = None
        order = mock.Mock()
        order.attach_mock(departure.browser.desktop.activate, "activate")
        with mock.patch.object(pip_return_cases.time, "sleep"), mock.patch.object(departure.view, "shoot"):
            pip_return_cases.return_to_finder(departure, "round 1", order.other, 3)
        self.assertEqual(order.mock_calls[:2], [mock.call.activate(3), mock.call.other.terminate()])
        self.assertEqual([check.status for check in ev.checks], [evidence.PASS, evidence.PASS])
        found = json.loads(departure.view.path("round 1-return.json").read_text())
        self.assertEqual([(item["app"], item["event"]) for item in found["apps"]],
                         [("Finder", "active"), ("desktop", "ended")])
        self.assertAlmostEqual(found["apps"][0]["ms"], 5000, delta=500)
        self.assertAlmostEqual(found["page visible"], 7000, delta=500)

    def test_a_video_that_stays_open_says_nothing_about_closing_it(self):
        departure, ev = self.finder_departure()
        departure.browser.site.state.return_value = {"pictureInPicture": True}
        departure.browser.floating_windows.return_value = [{"frame": {}}]
        departure.browser.keyboard_window.return_value = None
        with mock.patch.object(pip_return_cases, "wait_until", lambda condition, _timeout: condition()), \
                mock.patch.object(pip_return_cases, "record_return", return_value={"apps": [], "page visible": 100}), \
                mock.patch.object(pip_return_cases.time, "sleep"), mock.patch.object(departure.view, "shoot"):
            pip_return_cases.return_to_finder(departure, "round 1", mock.Mock(), 3)
        self.assertEqual([check.status for check in ev.checks], [evidence.FAIL, evidence.NOT_TESTED])

    def test_mini_window_space_return_uses_place_video_page_name(self):
        with tempfile.TemporaryDirectory() as directory:
            ev = evidence.Evidence(Path(directory))
            app = mock.Mock()
            created = []

            def fake_departure(b, e, name, player, fullscreen):
                created.append(player)
                inst = mock.Mock()
                inst.view.start_video.return_value = True
                return inst

            with mock.patch.object(pip_return_cases, "open_player"), \
                    mock.patch.object(pip_return_cases, "Departure", side_effect=fake_departure):
                pip_return_cases.mini_window_space_return(app, ev)

            self.assertEqual(len(created), 1)
            self.assertEqual(created[0].page, "Mini-window")


class FloatingVideoTests(unittest.TestCase):
    """The colours are from pictures of hosted runs."""

    FRAME = {"x": 728, "y": 536, "width": 284, "height": 160}

    def status(self, pixel, titles, covered=None, dock_from=None):
        with tempfile.TemporaryDirectory() as directory:
            ev = evidence.Evidence(Path(directory))
            desktop = fake_desktop()
            def pixels(_, points):
                behind_the_dock = dock_from is not None and points[0][1] >= dock_from
                return [[108, 86, 72]] * 3 if behind_the_dock else [covered or pixel, pixel, pixel]

            desktop.pixels.side_effect = pixels
            app = mock.Mock(desktop=desktop)
            app.floating_windows.return_value = [{"title": title, "layer": 3, "frame": self.FRAME} for title in titles]
            with mock.patch.object(departures, "FOLLOW_UP_SECONDS", 0):
                departures.Departure(app, ev, "x", departures.VIDEO, False).check_drawn("round 1", Path("away.png"))
            return ev.checks[0].status

    def test_only_the_037_baseline_samples_below_the_moving_square(self):
        for baseline, expected in ((None, (0.28, 0.34)), ("0.3.7", (0.68, 0.95)), ("0.3.8", (0.28, 0.34))):
            with self.subTest(baseline=baseline):
                ev = evidence.Evidence(Path("."), baseline_version=baseline)
                player = departures.Departure(mock.Mock(), ev, "x", departures.VIDEO, False)
                self.assertEqual(player.clip_rows, expected)

    def test_setup_checks_the_selected_space_even_when_no_click_is_needed(self):
        from scenarios import last_window_tabs as windows
        for initial in ("Personal", "Work"):
            steps = mock.Mock()
            with patch.object(windows, "header", return_value=initial), patch.object(windows, "switch_space") as switch:
                windows.select_for_setup(steps, "Work")
                if initial == "Work":
                    switch.assert_not_called()
                    steps.check.assert_called_once_with("Work is selected for setup", True, "Work")
                else:
                    switch.assert_called_once_with(steps, "Work", check_name="Work is selected for setup")

    def test_playback_bar_does_not_hide_the_sampled_video(self):
        with tempfile.TemporaryDirectory() as directory:
            ev = evidence.Evidence(Path(directory))
            desktop = fake_desktop()

            def pixels(_, points):
                # In the 284 x 160 capture, buttons end at 36 and the fade starts at 60.
                y = points[0][1] - self.FRAME["y"]
                return [[228, 106, 14] if 36 < y < 60 else [79, 37, 5]] * len(points)

            desktop.pixels.side_effect = pixels
            app = mock.Mock(desktop=desktop)
            app.floating_windows.return_value = [{"title": "", "layer": 3, "frame": self.FRAME}]
            with mock.patch.object(departures, "FOLLOW_UP_SECONDS", 0):
                departures.Departure(app, ev, "x", departures.VIDEO, False).check_drawn("round 1", Path("away.png"))
            self.assertEqual(ev.checks[0].status, evidence.PASS)

    def test_controls_must_appear_and_leave_the_video_uncovered(self):
        orange, shade = [228, 106, 14], [79, 37, 5]
        for inside, outside, expected in (
            (shade, orange, True), (orange, orange, False), (shade, shade, False),
            ([0, 0, 0], orange, False), (shade, [0, 195, 208], False),
        ):
            with self.subTest(inside=inside, outside=outside):
                self.assertEqual(departures.controls_faded([inside] * 3, [outside] * 3), expected)

    def test_the_video_counts_with_and_without_the_shade(self):
        for pixel in ([214, 91, 15], [213, 91, 15], [149, 63, 11], [139, 59, 10]):
            self.assertEqual(self.status(pixel, ["", "Picture in Picture"]), evidence.PASS, pixel)

    def test_a_listed_window_without_the_video_fails(self):
        for pixel in ([0, 195, 208], [32, 36, 44], [0, 0, 0], [255, 255, 255], [128, 128, 128]):
            self.assertEqual(self.status(pixel, [""]), evidence.FAIL, pixel)

    def test_a_label_of_the_dock_over_one_point_changes_nothing(self):
        self.assertEqual(self.status([214, 91, 15], [""], covered=[50, 47, 44]), evidence.PASS)
        self.assertEqual(self.status([0, 195, 208], [""], covered=[214, 91, 15]), evidence.FAIL)

    def test_the_dock_over_the_lower_edge_changes_nothing(self):
        self.assertEqual(self.status([168, 71, 12], [""], dock_from=680), evidence.PASS)
        self.assertEqual(self.status([0, 195, 208], [""], dock_from=680), evidence.FAIL)

    def test_no_window_fails(self):
        self.assertEqual(self.status([214, 91, 15], []), evidence.FAIL)

    def test_draw_pass_has_no_followup_overhead(self):
        with tempfile.TemporaryDirectory() as directory:
            ev, desktop = evidence.Evidence(Path(directory)), fake_desktop()
            desktop.pixels.side_effect = lambda _, points: [[214, 91, 15]] * len(points)
            app = mock.Mock(desktop=desktop)
            app.floating_windows.return_value = [{"title": "Picture in Picture", "layer": 3, "frame": self.FRAME}]
            with (
                mock.patch.object(departures, "crop_window") as crop,
                mock.patch.object(departures.time, "sleep") as sleep,
            ):
                departures.Departure(app, ev, "x", departures.VIDEO, False).check_drawn("round 1", Path("away.png"))
            self.assertEqual(ev.checks[0].status, evidence.PASS)
            desktop.screenshot.assert_not_called()
            crop.assert_not_called()
            sleep.assert_not_called()
            self.assertFalse(list(Path(directory).rglob("*followup.json")))

    def test_draw_failure_captures_ten_cropped_followups_and_stays_red(self):
        with tempfile.TemporaryDirectory() as directory:
            ev, desktop = evidence.Evidence(Path(directory)), fake_desktop()
            desktop.pixels.side_effect = lambda _, points: [[25, 25, 25]] * len(points)
            app = mock.Mock(desktop=desktop)
            app.floating_windows.return_value = [{"title": "Picture in Picture", "layer": 3, "frame": self.FRAME}]
            cropped_names = []

            def fake_crop(frame, path):
                cropped_names.append(path.name)
                return True

            with (
                mock.patch.object(departures, "FOLLOW_UP_INTERVAL", 0),
                mock.patch.object(departures, "crop_window", side_effect=fake_crop),
            ):
                departures.Departure(app, ev, "x", departures.VIDEO, False).check_drawn("round 1", Path("away.png"))

            self.assertEqual(ev.checks[0].status, evidence.FAIL)
            self.assertEqual(desktop.screenshot.call_count, 10)
            self.assertEqual(cropped_names, [f"round 1-draw-fail-+{second:02d}s.png" for second in range(1, 11)])
            desktop.move.assert_not_called()
            desktop.click.assert_not_called()
            followup_files = list(Path(directory).rglob("round 1-draw-fail-followup.json"))
            self.assertEqual(len(followup_files), 1)
            samples = json.loads(followup_files[0].read_text(encoding="utf-8"))
            self.assertEqual([item["second"] for item in samples], list(range(1, 11)))
            self.assertTrue(all(item["center"] == [25, 25, 25] and item["frame"] == self.FRAME for item in samples))
            self.assertTrue(all(item["drawn"] is False for item in samples))

    def test_draw_failure_without_window_skips_followup(self):
        with tempfile.TemporaryDirectory() as directory:
            ev, desktop = evidence.Evidence(Path(directory)), fake_desktop()
            app = mock.Mock(desktop=desktop)
            app.floating_windows.return_value = []
            with mock.patch.object(departures, "crop_window") as crop:
                departures.Departure(app, ev, "x", departures.VIDEO, False).check_drawn("round 1", Path("away.png"))
            self.assertEqual(ev.checks[0].status, evidence.FAIL)
            desktop.screenshot.assert_not_called()
            crop.assert_not_called()

    def test_draw_failure_followup_errors_do_not_abort_round(self):
        with tempfile.TemporaryDirectory() as directory:
            ev, desktop = evidence.Evidence(Path(directory)), fake_desktop()
            desktop.pixels.side_effect = lambda _, points: [[25, 25, 25]] * len(points)
            desktop.screenshot.side_effect = RuntimeError("screencapture failed")
            app = mock.Mock(desktop=desktop)
            app.floating_windows.return_value = [{"title": "Picture in Picture", "layer": 3, "frame": self.FRAME}]
            with mock.patch.object(departures, "FOLLOW_UP_INTERVAL", 0):
                departures.Departure(app, ev, "x", departures.VIDEO, False).check_drawn("round 1", Path("away.png"))
            self.assertEqual([(c.name, c.status) for c in ev.checks],
                             [(f"{departures.DRAWN} (round 1)", evidence.FAIL)])
            followup_files = list(Path(directory).rglob("round 1-draw-fail-followup.json"))
            self.assertEqual(len(followup_files), 1)
            samples = json.loads(followup_files[0].read_text(encoding="utf-8"))
            self.assertEqual([item["second"] for item in samples], list(range(1, 11)))
            self.assertTrue(all("screencapture failed" in item.get("error", "") for item in samples))

    def above_dock(self, *tops):
        """The results for a video at this place, on the screen of a hosted runner."""
        with tempfile.TemporaryDirectory() as directory:
            ev, app = evidence.Evidence(Path(directory)), mock.Mock(desktop=fake_desktop())
            app.desktop.visible_area.return_value = {"x": 0, "y": 31, "width": 1024, "height": 674}
            app.floating_windows.return_value = [{"frame": {**self.FRAME, "y": top}} for top in tops]
            departures.Departure(app, ev, "x", departures.VIDEO, False).check_above_dock("round 1")
            return [item.status for item in ev.checks]

    def test_a_video_behind_the_dock_fails(self):
        self.assertEqual(self.above_dock(536), [evidence.PASS])
        self.assertEqual(self.above_dock(545), [evidence.PASS])
        self.assertEqual(self.above_dock(546), [evidence.FAIL])
        self.assertEqual(self.above_dock(595), [evidence.FAIL])

    def test_without_a_window_nothing_is_said_about_the_dock(self):
        self.assertEqual(self.above_dock(), [])

    def restarts(self, failed_check):
        """How often the repeated departure starts again when this check fails in both rounds."""
        with tempfile.TemporaryDirectory() as directory:
            ev, app = evidence.Evidence(Path(directory)), mock.Mock(desktop=fake_desktop())
            departure = mock.Mock()
            departure.round.side_effect = lambda number, _: ev.check("x", f"{failed_check} (round {number})", False)
            with mock.patch.multiple(space_that_closes, ROUNDS=2, Departure=mock.Mock(return_value=departure)):
                space_that_closes.run(app, ev)
            return app.start_clean.call_count

    def test_only_a_failure_that_disturbs_the_next_round_starts_again(self):
        self.assertEqual(self.restarts(departures.DRAWN), 0)
        self.assertEqual(self.restarts(departures.ABOVE_DOCK), 0)
        self.assertEqual(self.restarts(departures.STAYS_OPEN), 0)
        self.assertEqual(self.restarts("returning closes it"), 2)


class MultipleWindowsTests(unittest.TestCase):
    LEFT = {"x": 0, "y": 30, "width": 600, "height": 600}
    SCREEN = {"x": 0, "y": 30, "width": 1024, "height": 660}

    def place(self, frame, cover):
        windows = {"front": {"frame": cover}, "behind": {"frame": frame}}
        case = mock.Mock()
        case.desktop.visible_area.return_value = self.SCREEN
        with mock.patch.object(multiple_windows, "window_of_tab", side_effect=lambda _, tab: windows[tab]):
            return multiple_windows.uncovered_place(case, "behind", "front")

    def test_a_click_only_goes_where_the_other_window_does_not_cover(self):
        x, y = self.place({**self.LEFT, "x": 140}, self.LEFT)
        self.assertGreater(x, 600)
        self.assertLess(x, 740)
        self.assertGreaterEqual(y, 110)
        self.assertIsNone(self.place(self.LEFT, self.LEFT))

    def test_a_part_outside_the_screen_does_not_count(self):
        self.assertIsNone(self.place({**self.LEFT, "x": 1010}, self.LEFT))

    def sets(self, first, second):
        shown = {"WinA Tab1": first, "WinB Tab1": second}
        return multiple_windows.has_both_sets(mock.Mock(tabs=shown.get))

    def test_a_tab_in_the_wrong_window_is_noticed(self):
        a, b = ["WinA Tab1", "WinA Tab2"], ["WinB Tab1", "WinB Tab2"]
        self.assertTrue(self.sets(["New Tab", *a], b))
        self.assertFalse(self.sets([*a, "WinB Tab2"], b))
        self.assertFalse(self.sets(a, b[:1]))
        self.assertFalse(self.sets([], b))


class LatePromptTests(unittest.TestCase):
    def answer(self, asks, directory):
        case = dialogs.PromptCase(mock.MagicMock(), evidence.Evidence(Path(directory)), "permission")
        case.browser.keyboard_state.return_value = {"active": False}
        with mock.patch.object(permissions, "system_prompts", return_value=[{}] if asks else []), \
                mock.patch.object(permissions, "wait_until", side_effect=lambda ready, *_: ready()), \
                mock.patch.object(permissions, "answer_system_prompt", return_value="May it?") as answer, \
                mock.patch.object(permissions.time, "sleep"), \
                mock.patch.object(permissions.time, "monotonic", side_effect=itertools.count(step=0.25)):
            return permissions.answer_late_prompt(case, "Allow"), answer.called

    def test_the_active_app_is_noted_before_and_after_the_answer(self):
        with tempfile.TemporaryDirectory() as directory:
            self.assertEqual(self.answer(True, directory), ("May it?", True))
            for moment in ("question", "answered"):
                noted = json.loads((Path(directory) / f"permission/Allow-{moment}-keyboard.json").read_text())
                self.assertFalse(noted[0]["active"])

    def test_without_a_question_nothing_is_answered(self):
        with tempfile.TemporaryDirectory() as directory:
            self.assertEqual(self.answer(False, directory), (None, False))

    def test_a_refusal_clicks_its_own_button(self):
        def button(title, x):
            return {"role": "AXButton", "title": title, "frame": {"x": x, "y": 0, "width": 10, "height": 10}}

        case = mock.MagicMock()
        case.desktop.tree.side_effect = [{"children": [button("Allow", 0), button("Don\u2019t Allow", 100)]}] * 2 + [{}]
        with mock.patch.object(permissions, "system_prompts", return_value=[{"pid": 7}]), \
                mock.patch.object(permissions, "wait_until", side_effect=lambda ready, *_: ready()), \
                mock.patch.object(permissions.time, "sleep"):
            self.assertEqual(permissions.answer_system_prompt(case, "refused", REFUSALS), "")
        case.desktop.click.assert_called_once_with(105, 5)

    def test_location_answers_are_only_forgotten_on_a_runner(self):
        with mock.patch.dict(os.environ, {"GITHUB_ACTIONS": ""}), \
                mock.patch.object(location_answers.subprocess, "run") as command:
            with self.assertRaises(DesktopError):
                location_answers.forget_location_answers()
        command.assert_not_called()


class ScenarioHelperTests(unittest.TestCase):
    def test_missing_add_menu_is_reported_before_extension_loading(self):
        from scenarios import extension_stays_open as extensions

        steps = mock.Mock()
        with patch.multiple(extensions, open_settings=mock.Mock(), bring_settings_front=mock.Mock(),
                            close_settings=mock.Mock(), enable_developer_mode=mock.Mock(
                                side_effect=extensions.BrowserError("Add Extensions menu button not found"))):
            self.assertEqual(extensions.load_unpacked_extensions(steps, []), {})
        steps.check.assert_called_once_with("Settings offers Add Extensions", False)

    def test_localhost_popup_waits_for_an_element_from_the_agent_page(self):
        from scenarios import agent_reopen_and_popup as popup

        html = (Path(__file__).parent / "pages/agent.html").read_text()
        self.assertIn(f'id="{popup.AGENT_PAGE_MARKER}"', html)

    def test_public_page_text_is_measured_only_inside_the_screen(self):
        from scenarios import webkit_failed_pages as pages
        screen = dict(x=0, y=0, width=1024, height=768)
        frame = dict(x=20, y=740, width=90, height=270)
        self.assertEqual(pages.visible_sample(frame, screen), dict(x=20, y=740, width=90, height=28))
        self.assertIsNone(pages.visible_sample({**frame, "y": 987}, screen))

    def test_case_and_scenario_completion_are_explicit(self):
        import steps
        app = mock.Mock(desktop=fake_desktop(), ignored_clicks=[])
        app.desktop.windows.return_value = []
        app.running.return_value = False
        with tempfile.TemporaryDirectory() as directory:
            ev = evidence.Evidence(Path(directory))
            steps.run_cases(app, ev, {"sample": lambda case: case.check("ready", True)})
            with patch.object(runner.importlib, "import_module", return_value=mock.Mock()):
                runner.run_scenario("sample", app, ev)
            self.assertIn("the case runs to its end", [c.name for c in ev.checks if c.status == evidence.PASS])
            self.assertIn("the scenario runs to its end", [c.name for c in ev.checks if c.status == evidence.PASS])

    def test_clear_site_data_handler_keeps_a_cookie_and_numbers_its_file(self):
        site = site_server.Site()
        self.addCleanup(site.server_close)
        self.addCleanup(site.shutdown)
        site.RequestHandlerClass = clear_site_data.KeptHandler
        with urlopen(site.origin + "/keep?value=heron") as response:
            cookie = response.headers["Set-Cookie"]
        self.assertTrue(cookie.startswith("real_window_kept=heron; Max-Age=604800;"), cookie)
        for headers, expected in (({}, None), ({"Cookie": "other=1; real_window_kept=heron"}, "heron")):
            with urlopen(Request(site.origin + "/kept-cookie", headers=headers)) as response:
                self.assertEqual(json.loads(response.read()), {"cookie": expected})
        numbers = []
        for _ in range(2):
            with urlopen(site.origin + "/numbered-file") as response:
                self.assertEqual(response.headers.get_all("Cache-Control"), ["max-age=604800"])
                numbers.append(int(response.read()))
        self.assertLess(numbers[0], numbers[1])

    def test_clear_site_data_waits_for_the_answer_to_its_own_button(self):
        def said(*texts):
            frame = {"x": 0, "y": 0, "width": 100, "height": 20}
            case = mock.MagicMock()
            case.browser.desktop.tree.return_value = {"role": "AXApplication", "children": [
                {"role": "AXStaticText", "value": text, "frame": frame} for text in texts]}
            return clear_site_data.answer(case, "Clear Cache")

        self.assertIsNone(said("Clear Cache…", "Clearing cache…", "Site data cleared."))
        self.assertEqual(said("Site data cleared.", "Cache cleared."), "Cache cleared.")
        for failure in ("Could not clear this profile's data. Try again.",
                        "Shaar could not confirm that the data was cleared. It may still be clearing."):
            self.assertEqual(said(failure), failure)

    def test_classify_unexpected_prompts_catches_bluetooth_and_microphone(self):
        self.assertEqual(permissions.classify_unexpected_prompts([]),
                         {"bluetooth": [], "microphone": [], "all": []})
        found = permissions.classify_unexpected_prompts([
            "“Shaar” would like to use Bluetooth.",
            "“Shaar” would like to access the microphone.",
        ])
        self.assertEqual(len(found["bluetooth"]), 1)
        self.assertEqual(len(found["microphone"]), 1)
        self.assertEqual(len(found["all"]), 2)

    def test_the_sign_in_before_the_upgrade_clicks_in_the_page(self):
        """The tab in the sidebar has the name of the button."""
        for value, stored in ((upgrade_retention.COOKIE_VALUE, True), (None, False)):
            case = mock.Mock()
            case.site.wait.return_value = {"data": {"cookie": value}}
            case.check.side_effect = lambda _name, passed, *_: passed
            with self.subTest(value=value), mock.patch("time.sleep"):
                self.assertEqual(upgrade_retention.sign_in_to_old_version(case), stored)
            self.assertEqual([call.args[1] for call in case.browser.click_page.call_args_list],
                             ["username", "password", "submit"])

    def test_upgrade_retention_login_handler_redirects_without_error(self):
        class NoRedirect(HTTPRedirectHandler):
            def redirect_request(self, req, fp, code, msg, headers, newurl):
                return None

        site = site_server.Site()
        self.addCleanup(site.server_close)
        self.addCleanup(site.shutdown)
        site.RequestHandlerClass = upgrade_retention.LoginHandler
        opener = build_opener(NoRedirect())
        request = Request(site.origin + "/sign-in", data=b"username=upgrade-user&password=upgrade-test-1")
        with self.assertRaises(Exception) as raised:
            opener.open(request)
        try:
            self.assertEqual(raised.exception.code, 303)
            self.assertEqual(raised.exception.headers["Location"], "/login.html?name=upgrade-login&signed=1")
            self.assertIn(f"{upgrade_retention.COOKIE_NAME}={upgrade_retention.COOKIE_VALUE}",
                          raised.exception.headers["Set-Cookie"])
        finally:
            raised.exception.close()

        who_req = Request(site.origin + "/who-upgrade",
                          headers={"Cookie": f"{upgrade_retention.COOKIE_NAME}={upgrade_retention.COOKIE_VALUE}"})
        with urlopen(who_req) as response:
            self.assertEqual(json.loads(response.read()), {"cookie": upgrade_retention.COOKIE_VALUE})

    def test_upgrade_retention_keychain_and_ncprefs_parsers(self):
        sample = (
            'keychain: "/Users/runner/Library/Keychains/login.keychain-db"\n'
            'attributes:\n'
            '    "acct"<blob>="Shaar"\n'
            '    "labl"<blob>="Shaar Safe Storage"\n'
            '    "svce"<blob>="Shaar Safe Storage"\n'
        )
        parsed = upgrade_retention.parse_keychain_metadata(sample)
        self.assertEqual(parsed["found"], True)
        self.assertEqual(parsed["svce"], "Shaar Safe Storage")
        self.assertNotIn("password", parsed)
        self.assertEqual(upgrade_retention.parse_keychain_metadata(""), {"found": False})

        with tempfile.TemporaryDirectory() as directory:
            missing = Path(directory) / "missing.plist"
            self.assertFalse(upgrade_retention.inspect_ncprefs(missing)["readable"])
            plist = Path(directory) / "com.apple.ncprefs.plist"
            plist.write_bytes(plistlib.dumps({
                "apps": [
                    {"bundle-id": "com.example.other", "path": "/Applications/Other.app", "flags": 1},
                    {"bundle-id": "com.arcusis.shaar.helper.alerts",
                     "path": "/Applications/Shaar.app/Contents/Frameworks/Shaar Helper (Alerts).app", "flags": 2},
                ],
            }))
            result = upgrade_retention.inspect_ncprefs(plist)
            self.assertTrue(result["readable"])
            self.assertEqual(len(result["entries"]), 1)
            self.assertEqual(result["entries"][0]["bundle-id"], "com.arcusis.shaar.helper.alerts")

    def test_every_desktop_key_call_uses_defined_key(self):
        self.assertIn("backspace", desktop.KEYS)
        for path in sorted(SCRIPTS.rglob("*.py")):
            tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
            for node in ast.walk(tree):
                if (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
                        and node.func.attr == "key" and node.args
                        and isinstance(node.args[0], ast.Constant) and isinstance(node.args[0].value, str)):
                    with self.subTest(file=path.name, key=node.args[0].value):
                        self.assertIn(node.args[0].value, desktop.KEYS)

    def test_the_fake_desktop_refuses_an_unknown_key(self):
        """A scenario can take its key from a variable, which the test above does not see."""
        place = (1, 2)
        for method, arguments in (("key", ("nokey", "cmd")), ("keys", (("left", "nokey"), "cmd", 0)),
                                  ("hold_control", ("tab", "nokey")), ("hold_command", ("nokey",)),
                                  ("click_and_key", (*place, "nokey", "cmd")),
                                  ("drag_then_key", (place, place, "nokey", "cmd"))):
            with self.subTest(method=method), self.assertRaisesRegex(KeyError, "nokey"):
                getattr(fake_desktop(), method)(*arguments)

    def test_permissions_expected_after_choice_and_cross_signature_helper(self):
        self.assertEqual(permissions.expected_after_choice("Not now", ["Not now", "Block", "Allow"]), ("prompt", True))
        self.assertEqual(permissions.expected_after_choice("Block", ["Not now", "Block", "Allow"]), ("denied", False))
        self.assertEqual(permissions.expected_after_choice("Allow", ["Not now", "Block", "Allow"]), ("granted", False))
        self.assertEqual(permissions.expected_after_choice("Not now", ["Not now", "Allow"]), ("denied", False))
        self.assertTrue(upgrade_retention.is_cross_signature_adhoc(
            "Developer ID Application: Arcusis LTD (F9Z784RA6D)", "adhoc"))
        self.assertFalse(upgrade_retention.is_cross_signature_adhoc("adhoc", "adhoc"))
        self.assertFalse(upgrade_retention.is_cross_signature_adhoc(
            "Developer ID Application: Arcusis LTD (F9Z784RA6D)",
            "Developer ID Application: Arcusis LTD (F9Z784RA6D)"))

    def after_the_upgrade(self, shared, shared_before=True, **signatures):
        """The verdicts about the screen, by the name of the check."""
        with tempfile.TemporaryDirectory() as directory:
            noted = evidence.Evidence(Path(directory))
            case = dialogs.PromptCase(mock.MagicMock(), noted, "upgrade")
            case.press = mock.Mock()
            with mock.patch.object(upgrade_retention, "share_screen", return_value=shared) as share, \
                    mock.patch.object(upgrade_retention, "open_share_sheet") as sheet:
                upgrade_retention.verify_screen_recording_after_upgrade(case, shared_before, signatures)
                self.tried_to_share, self.only_opened = share.called, sheet.called and case.press.call_args.args
        return {item.name: item.status for item in noted.checks}

    def test_the_first_question_about_the_screen_is_not_blamed_on_the_upgrade(self):
        shared, name = ("May it?", {"state": "live"}), upgrade_retention.SCREEN_NOT_ASKED
        self.assertEqual(self.after_the_upgrade(shared, shared_before=False)[name], "not tested")
        self.assertEqual(self.after_the_upgrade(shared, shared_before=True)[name], "fail")

    def test_a_lost_screen_is_excused_only_for_an_ad_hoc_app(self):
        names = (upgrade_retention.SCREEN_LISTED, upgrade_retention.SCREEN_NOT_ASKED, upgrade_retention.SCREEN_LIVE)
        release = "Developer ID Application: Arcusis LTD (F9Z784RA6D)"
        self.assertEqual(self.after_the_upgrade(None, old=release, candidate="adhoc"),
                         dict.fromkeys(names, "not tested"))
        # Also when it could share: then the list of what is not tested would not hold for every run.
        self.assertEqual(self.after_the_upgrade((None, {"state": "live"}), old=release, candidate="adhoc"),
                         dict.fromkeys(names, "not tested"))
        self.assertEqual((self.tried_to_share, self.only_opened), (False, ("Cancel",)))
        self.assertEqual(self.after_the_upgrade((None, {"state": "live"}), old=release, candidate=release),
                         dict.fromkeys(names, "pass"))
        for candidate in (release, "Developer ID Application: Someone else", "unknown"):
            with self.subTest(candidate=candidate):
                self.assertEqual(self.after_the_upgrade(None, old=release, candidate=candidate),
                                 {upgrade_retention.SCREEN_LISTED: "fail"})

    def video_site(self, message):
        """The verdicts for a player with all its buttons, and with this message over it."""
        page = {"x": 0, "y": 0, "width": 1000, "height": 700}
        buttons = [{"role": "AXButton", "title": title, "frame": {"x": 100, "y": 100, "width": 24, "height": 24}}
                   for title in ("Pause", "Fullscreen")]
        tree = {"role": "AXWebArea", "frame": page,
                "children": [*buttons, {"role": "AXStaticText", "value": message}]}
        browser = mock.MagicMock()
        browser.desktop.tree.return_value, browser.window.return_value = tree, {"frame": page}
        browser.desktop.screen.return_value = {**page, "height": 768}
        browser.desktop.dismiss_system_prompt.return_value = None
        with tempfile.TemporaryDirectory() as directory:
            noted = evidence.Evidence(Path(directory))
            case = public_sites.SiteCase(browser, noted, public_sites.VideoSite("Vimeo page", "https://example.com"))
            with mock.patch.object(public_sites, "time"), mock.patch.object(case, "fullscreen") as clicked:
                case.run()
        return clicked.called, [item.status for item in noted.checks]

    def test_a_player_that_refuses_playback_is_not_tested(self):
        self.assertEqual(self.video_site(public_sites.REFUSAL), (False, ["not tested"]))
        self.assertEqual(self.video_site("Rights issue"), (True, []))

    def test_dismiss_http_prompt_cancels_only_when_open(self):
        fake = object()
        state = {"open": False, "pressed": []}

        def fake_nodes(_browser):
            if not state["open"]:
                return []
            return [
                {"role": "AXButton", "label": "Continue with HTTP", "frame": {"x": 10, "y": 10, "width": 20, "height": 20}},
                {"role": "AXButton", "label": "Cancel", "frame": {"x": 10, "y": 40, "width": 20, "height": 20}},
            ]

        def fake_press(_browser, text, *roles, **_kwargs):
            state["pressed"].append((text, roles))
            state["open"] = False
            return {}

        with patch.object(private_windows, "nodes", side_effect=fake_nodes), \
                patch.object(private_windows, "find", side_effect=lambda _b, text, *_r, **_k: next(
                    (node for node in fake_nodes(_b) if node.get("label") == text), None)), \
                patch.object(private_windows, "press", side_effect=fake_press):
            self.assertTrue(private_windows.dismiss_http_prompt(fake))
            self.assertEqual(state["pressed"], [])

            state["open"] = True
            self.assertTrue(private_windows.dismiss_http_prompt(fake))
            self.assertEqual(state["pressed"], [("Cancel", ("AXButton",))])


if __name__ == "__main__":
    unittest.main()
