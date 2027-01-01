# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The release gate: every reason to stop a release, without a release, a build or GitHub."""

import contextlib
import copy
import datetime
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
import evidence
from evidence import FAIL, KNOWN_FAILURE, NOT_TESTED, PASS, Check
import release_gate as gate
from scenarios import loop_restart, public_sites
import verify_shards


COMMIT, OTHER = "a" * 40, "b" * 40
RUN, SOURCE = 7, 5
TODAY = datetime.date(2027, 1, 10)
PACKAGE = b"the tested package"
CAMERA, DISPLAY = "camera / the page gets a picture", "display / the video moves"
VIDEO = "site Vimeo page / fullscreen"
TOOLCHAIN = {"minos": "26.0", "sdk": "26.0", "linker": "27200.0", "libs": {"AppKit": "2775.30.113"},
             "dt_xcode_build": "27C47", "dt_sdk_build": "26C57",
             "engine": "engine-1.2.3-shaar.70", "engine_uuid": "4C4C4490-5555-3144-A1D1-2F2B2B1A0001"}
RESULT = {
    "commit": COMMIT, "run": RUN, "attempt": 1, "full_run": True, "release": True, "test_jobs": "success",
    "builds": {
        "baseline": {"package": {"release": "v0.3.4"}, "toolchain": {}, "counts": {}, "not_tested": {}, "problems": []},
        "candidate": {"package": {"run": SOURCE, "headSha": COMMIT, "sha256": hashlib.sha256(PACKAGE).hexdigest()},
                      "toolchain": TOOLCHAIN, "counts": {"pass": 2, "not tested": 1},
                      "not_tested": {CAMERA: "no camera"}, "known_failures": {},
                      "proven_sites": ["DW news", "TED", "Vimeo"],
                      "problems": []}},
    "missing_from_candidate": []}
ENTRY = {"reason": "No camera.", "issue": "#1", "person": "maintainer", "until": "2027-01-10", "checks": [CAMERA]}


def github_run(number, path, event, **changes):
    return {"id": number, "run_attempt": 1, "path": path, "event": event, "head_branch": "production",
            "head_sha": COMMIT, "status": "completed", "conclusion": "success", **changes}


class GateTests(unittest.TestCase):
    def setUp(self):
        self.result = copy.deepcopy(RESULT)
        self.candidate = self.result["builds"]["candidate"]
        self.allowed = [copy.deepcopy(ENTRY)]
        self.runs = {RUN: github_run(RUN, gate.REAL_WINDOW, "workflow_dispatch"),
                     SOURCE: github_run(SOURCE, gate.SOURCE_CHECKS, "push")}
        self.package = PACKAGE

    def gh(self, *arguments):
        """GitHub as the gate sees it. A missing result file fails like the real command."""
        if arguments[0] == "api":
            return json.dumps(self.runs[int(arguments[1].rsplit("/", 1)[1])])
        name, directory = arguments[arguments.index("--name") + 1], Path(arguments[-1])
        if self.result is None or name != f"verified-real-window-{RUN}-1":
            raise subprocess.CalledProcessError(1, "gh", stderr="no artifact matches any of the names")
        (directory / "real-window-result.json").write_text(json.dumps(self.result))
        return ""

    def download(self, _repository, _run, directory):
        archive = directory / "candidate.zip"
        archive.write_bytes(self.package)
        return archive

    def run_gate(self, *arguments):
        out, errors = io.StringIO(), io.StringIO()
        with tempfile.TemporaryDirectory() as directory:
            listed = Path(directory) / "not_tested.json"
            listed.write_text(json.dumps(self.allowed))
            clock = mock.Mock(wraps=datetime.datetime)
            clock.now.return_value = datetime.datetime.combine(TODAY, datetime.time())
            with mock.patch.object(gate, "gh", self.gh), mock.patch.object(gate, "NOT_TESTED", listed), \
                    mock.patch.object(gate, "download_candidate", self.download), \
                    mock.patch.object(gate.datetime, "datetime", clock), \
                    contextlib.redirect_stdout(out), contextlib.redirect_stderr(errors):
                status = gate.main(["check", "--repository", "owner/repo", "--commit", COMMIT, "--run", str(RUN),
                                    *arguments])
        return status, out.getvalue() + errors.getvalue()

    def assert_stops(self, reason):
        status, output = self.run_gate()
        self.assertEqual(status, 1, output)
        self.assertIn(reason, output)
        self.assertNotIn("allows the release", output)

    def test_a_complete_run_of_this_commit_allows_the_release(self):
        with tempfile.TemporaryDirectory() as directory:
            saved = Path(directory) / "new/result.json"
            status, output = self.run_gate("--save", str(saved))
            self.assertEqual(status, 0, output)
            self.assertEqual(json.loads(saved.read_text()), self.result)
        self.assertIn("2 pass, 1 not tested", output)

    def test_a_run_that_is_not_a_successful_manual_run_on_production_stops(self):
        for key, value in {"event": "pull_request", "head_branch": "topic", "head_sha": OTHER, "status": "in_progress",
                           "conclusion": "failure", "path": ".github/workflows/other.yml"}.items():
            with self.subTest(key=key), mock.patch.dict(self.runs[RUN], {key: value}):
                self.assert_stops(f"real-window run {RUN}: {key} is {value}")

    def test_a_result_of_something_else_stops(self):
        for key, value, reason in (("commit", OTHER, "commit: "), ("run", 8, "run: 8"), ("attempt", 2, "attempt: 2"),
                                   ("full_run", False, "all scenarios: False"),
                                   ("release", False, "release run: False")):
            with self.subTest(key=key), mock.patch.dict(self.result, {key: value}):
                self.assert_stops(reason)

    def test_an_app_with_an_unknown_engine_stops(self):
        for tag in (gate.UNKNOWN, "", "engine-1.2.3"):
            with self.subTest(tag=tag):
                self.candidate["toolchain"]["engine"] = tag
                self.assert_stops("nobody knows which engine the tested app has")
        del self.candidate["toolchain"]["engine"]
        self.assert_stops("nobody knows which engine the tested app has")

    def test_the_summary_names_every_known_failure_that_stays(self):
        self.assertIn("Known failures that stay in this release: none", self.run_gate()[1])
        self.candidate["known_failures"] = {"pane / press": "#4127", "link / opens": "#4113"}
        status, checked = self.run_gate()
        self.assertEqual(status, 0, checked)
        self.assertIn("stay in this release: 2\n  - link / opens (#4113)\n  - pane / press (#4127)\n", checked)
        with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(io.StringIO()) as shown:
            saved = Path(directory) / "result.json"
            saved.write_text(json.dumps(self.result))
            self.assertEqual(gate.main(["summary", "--result", str(saved)]), 0)
        self.assertEqual(shown.getvalue(), checked)

    def test_a_missing_result_file_stops(self):
        self.result = None
        self.assert_stops("no artifact matches")

    def test_the_result_of_an_earlier_attempt_does_not_count(self):
        self.runs[RUN]["run_attempt"] = 2
        self.assert_stops("no artifact matches")

    def test_a_result_that_lacks_a_part_stops(self):
        for part in RESULT:
            with self.subTest(part=part):
                self.result = {key: value for key, value in RESULT.items() if key != part}
                self.assert_stops("the result cannot be read")

    def test_a_run_of_one_build_stops(self):
        for build in ("baseline", "candidate"):
            with self.subTest(build=build):
                self.result = copy.deepcopy(RESULT)
                del self.result["builds"][build]
                self.assert_stops("builds: ")

    def test_failed_missing_or_cancelled_jobs_stop(self):
        for ending in ("failure", "cancelled", "skipped", ""):
            with self.subTest(ending=ending), mock.patch.dict(self.result, {"test_jobs": ending}):
                self.assert_stops(f"test jobs: {ending}")
        for build in ("baseline", "candidate"):
            with self.subTest(build=build):
                self.result = copy.deepcopy(RESULT)
                self.result["builds"][build]["problems"] = ["shard core: missing results.json"]
                self.assert_stops(f"{build}: shard core: missing results.json")

    def test_a_package_of_another_commit_stops(self):
        self.candidate["package"]["headSha"] = OTHER
        self.assert_stops("commit of the tested package")

    def test_a_package_without_a_digest_stops(self):
        del self.candidate["package"]["sha256"]
        self.assert_stops("SHA-256 of the tested package is not recorded")

    def test_another_package_than_source_checks_built_stops(self):
        self.package = b"another package"
        self.assert_stops("Source checks built " + hashlib.sha256(self.package).hexdigest())

    def test_a_package_that_no_successful_production_push_built_stops(self):
        for key, value in {"event": "workflow_dispatch", "head_branch": "topic", "head_sha": OTHER,
                           "conclusion": "failure", "path": gate.REAL_WINDOW}.items():
            with self.subTest(key=key), mock.patch.dict(self.runs[SOURCE], {key: value}):
                self.assert_stops(f"Source checks {SOURCE}: {key} is {value}")

    def test_a_check_that_was_not_tested_stops_until_the_list_names_it(self):
        self.candidate["not_tested"][DISPLAY] = "one display"
        self.assert_stops(f"{DISPLAY}: not tested (one display)")
        self.allowed.append({**ENTRY, "checks": [DISPLAY]})
        self.assertEqual(self.run_gate()[0], 0)

    def test_a_check_that_only_the_last_release_has_stops_until_the_list_names_it(self):
        self.result["missing_from_candidate"] = [DISPLAY]
        self.assert_stops(f"{DISPLAY}: checked for the last release, not for the candidate")
        self.allowed.append({**ENTRY, "checks": [DISPLAY]})
        self.assertEqual(self.run_gate()[0], 0)

    def miss(self, case, *rounds):
        check = f"{case} / {loop_restart.RESTARTS}"
        self.candidate["not_tested"] |= {f"{check} (round {number})": "{}" for number in rounds}
        return f"{check} (round n)"

    def test_two_missed_rounds_of_a_case_are_named_and_allowed(self):
        self.assertIn("rounds that missed the moment and say nothing: none", self.run_gate()[1])
        first, second = self.miss("to an app", 3, 17), self.miss("to a Space", 1)
        status, output = self.run_gate()
        self.assertEqual(status, 0, output)
        self.assertIn(f"say nothing: 2\n  - {second}: 1 of 20\n  - {first}: 2 of 20\n", output)

    def test_three_missed_rounds_of_a_case_stop(self):
        case = self.miss("to an app", 3, 4, 17)
        self.assert_stops(f"{case}: 3 of 20 rounds missed the moment, expected at most 2")

    def test_a_round_that_was_not_tested_for_another_reason_stops(self):
        self.candidate["not_tested"]["to an app / the video floats (round 3)"] = "no window"
        self.assert_stops("to an app / the video floats (round n): not tested (no window)")

    def test_an_entry_past_its_date_stops(self):
        self.allowed[0]["until"] = "2027-01-09"
        self.assert_stops("allowed until 2027-01-09 only; ask the maintainer (#1)")

    def test_an_entry_that_is_no_longer_needed_stops(self):
        self.candidate["not_tested"] = {}
        self.assert_stops(f"{CAMERA}: no longer needed")

    def test_an_entry_for_a_public_site_may_be_needed_or_not(self):
        self.allowed.append({**ENTRY, "public_site": "Vimeo page", "checks": [VIDEO]})
        self.assertEqual(self.run_gate()[0], 0)
        self.candidate["not_tested"][VIDEO] = "the site plays no video"
        self.assertEqual(self.run_gate()[0], 0)
        self.candidate["not_tested"].pop(VIDEO)
        self.result["missing_from_candidate"] = [VIDEO]
        self.assertEqual(self.run_gate()[0], 0)

    def test_the_mark_for_a_public_site_covers_nothing_else(self):
        for site, check in (("Vimeo page", CAMERA), ("Vimeo page", "site Vimeo player / fullscreen"),
                            ("Vimeo", VIDEO), ("", VIDEO), (True, VIDEO), (None, VIDEO)):
            with self.subTest(site=site, check=check):
                self.allowed = [ENTRY, {**ENTRY, "public_site": site, "checks": [check]}]
                self.assert_stops(f"{check}: not a check of the public site {site}")

    def mark_every_site(self):
        self.allowed += [{**ENTRY, "public_site": site.name, "checks": [f"site {site.name} / fullscreen"]}
                         for site in public_sites.SITES]

    def test_the_entry_for_the_second_swipe_may_be_needed_or_not(self):
        swipes = "own window, two quick swipes / the page stays fullscreen"
        self.allowed.append({**ENTRY, "needed": "sometimes", "checks": [swipes]})
        self.assertEqual(self.run_gate()[0], 0)
        self.candidate["not_tested"][swipes] = "the page is back in its window"
        self.assertEqual(self.run_gate()[0], 0)
        self.allowed[1]["until"] = "2027-01-09"
        self.assert_stops("allowed until 2027-01-09 only")

    def alert_result(self, case):
        names = [key for key in gate.ALERT_CHECKS if key.startswith(case + " / ")]
        self.allowed.append({**ENTRY, "needed": "sometimes", "issue": "#4627", "checks": names})
        self.candidate["toolchain"]["signing"] = "adhoc"
        self.candidate["tested"] = [case + " / the site is told that the notification is shown",
                                    case + " / " + gate.ALERT_APPEARANCE[case]]
        proof = {
            "case": case, "origin": "http://127.0.0.1:4567", "shown": 1, "signing": "adhoc",
            "start": "2027-01-01 12:00:00.000", "end": "2027-01-01 12:00:15.000",
            "lines": [
                "2027-01-01 12:00:08.001 E usernoted[1:a] Failed to find or validate client of identifier "
                "com.arcusis.shaar.helper.aperitif.alerts with audit token <PID: 42;>",
                "2027-01-01 12:00:08.002 Df Shaar Helper (Aperitif Alerts)[42:b] "
                "[com.arcusis.shaar.helper.aperitif.alerts] Requested authorization [ didGrant: 0 hasError: 1 ]",
                '2027-01-01 12:00:08.003 I usernoted[1:a] Added request <NotificationRecord '
                'app:"com.arcusis.browser" req:"r|Profile 4|n#http://127.0.0.1:4567#ABC">',
            ],
        }
        return names, proof

    def test_accepted_alert_needs_no_exception_and_failed_alert_still_stops(self):
        names, _ = self.alert_result("persistent alert stays after 60s")
        self.assertEqual(len(names), 4)
        self.candidate["tested"].extend(names)
        self.assertEqual(self.run_gate()[0], 0)
        self.candidate["problems"].append(names[0] + ": fail")
        self.assert_stops(names[0])

    def test_both_alert_cases_require_their_own_proof(self):
        for case in ("persistent alert stays after 60s", "second persistent alert"):
            names, proof = self.alert_result(case)
            self.assertTrue(names)
            for key in names:
                self.candidate["not_tested"][key] = json.dumps(proof)
            self.assertEqual(self.run_gate()[0], 0)
            for change in ({"signing": "unknown"}, {"shown": 0}, {"shown": 2}, {"shown": True},
                           {"case": "earlier request"}, {"origin": "http://127.0.0.1:9999"},
                           {"end": proof["start"]}, {"lines": [None]}, {"lines": []},
                           *({"lines": proof["lines"][:i] + proof["lines"][i + 1:]} for i in range(3))):
                with self.subTest(case=case, change=change):
                    self.candidate["not_tested"][names[0]] = json.dumps({**proof, **change})
                    self.assert_stops("missing alert proof")
            self.candidate["not_tested"][names[0]] = "helper refused"
            self.assert_stops("missing alert proof")
            self.candidate["not_tested"][names[0]] = json.dumps(proof)
            self.candidate["toolchain"]["signing"] = "Developer ID Application"
            self.assert_stops("missing alert proof")
            self.candidate["toolchain"]["signing"] = "adhoc"
            self.candidate["tested"] = []
            self.assert_stops("missing alert proof")
            self.candidate["not_tested"].clear()
            self.candidate["not_tested"][CAMERA] = "no camera"

    def test_a_missing_alert_cannot_borrow_an_exception(self):
        names, _ = self.alert_result("second persistent alert")
        self.result["missing_from_candidate"] = names
        self.assert_stops("missing alert proof")
        self.result["missing_from_candidate"] = []
        self.allowed[-1]["checks"].append("second persistent alert / another check")
        self.assert_stops("may not be marked")

    def test_no_other_entry_may_be_needed_only_sometimes(self):
        swipes = "own window, two quick swipes / the page stays fullscreen"
        for needed, check in (("sometimes", CAMERA), ("sometimes", f"{swipes} (round n)"), ("sometimes", VIDEO),
                              ("always", swipes), (True, swipes), (None, swipes)):
            with self.subTest(needed=needed, check=check):
                self.allowed = [ENTRY, {**ENTRY, "needed": needed, "checks": [check]}]
                self.assert_stops(f"{check}: may not be marked as needed {needed}")

    def test_a_day_when_no_site_plays_stops(self):
        self.mark_every_site()
        self.candidate["not_tested"] |= {f"site {site.name} / fullscreen": "no video" for site in public_sites.SITES}
        self.candidate["proven_sites"] = []
        self.assert_stops("fullscreen held on 0 public sites (none), expected at least 3")

    def test_three_different_sites_must_prove_fullscreen(self):
        self.mark_every_site()
        self.assertEqual(self.run_gate()[0], 0)
        for sites in (["TED", "Vimeo"], ["TED", "Vimeo", "Vimeo"]):
            with self.subTest(sites=sites):
                self.candidate["proven_sites"] = sites
                self.assert_stops("fullscreen held on 2 public sites")

    def test_a_failure_on_a_marked_site_stops(self):
        self.mark_every_site()
        for site in public_sites.SITES:
            with self.subTest(site=site.name):
                self.candidate["problems"] = [f"site {site.name} / {public_sites.HOLDS}: fail"]
                self.assert_stops(f"candidate: site {site.name} / {public_sites.HOLDS}: fail")

    def test_a_marked_entry_still_ends_and_needs_every_field(self):
        marked = {**ENTRY, "public_site": "Vimeo page", "checks": [VIDEO]}
        self.allowed.append({**marked, "until": "2027-01-09"})
        self.assert_stops("allowed until 2027-01-09 only")
        self.allowed[1] = {key: value for key, value in marked.items() if key != "issue"}
        self.assert_stops("needs checks, reason, issue, person, until")

    def test_an_incomplete_entry_stops(self):
        for field in (*gate.FIELDS, "checks"):
            with self.subTest(field=field):
                self.allowed = [{key: value for key, value in ENTRY.items() if key != field}]
                self.assert_stops("needs checks, reason, issue, person, until")

    def test_the_list_in_the_repository_is_complete(self):
        entries = json.loads(gate.NOT_TESTED.read_text())
        checks = [check for entry in entries for check in entry["checks"]]
        self.assertEqual([gate.entry_problems(entry, datetime.date.min) for entry in entries], [[]] * len(entries))
        self.assertEqual(len(checks), len(set(checks)))
        self.assertEqual({check for entry in entries if "needed" in entry for check in entry["checks"]},
                         gate.NEEDED_SOMETIMES)
        self.assertEqual([problem for entry in entries for problem in gate.sometimes_problems(entry)], [])
        self.assertEqual([problem for entry in entries for problem in gate.runner_problems(entry)], [])

    def test_the_list_in_the_repository_marks_every_site_that_the_scenario_visits(self):
        marked = [entry for entry in json.loads(gate.NOT_TESTED.read_text()) if "public_site" in entry]
        self.assertEqual([problem for entry in marked for problem in gate.site_problems(entry)], [])
        self.assertEqual([entry["public_site"] for entry in marked], [site.name for site in public_sites.SITES])
        for entry in marked:
            names = {check.split(" / ", 1)[1] for check in entry["checks"]}
            self.assertLessEqual({"fullscreen", public_sites.ENTERS, public_sites.HOLDS}, names)
            self.assertEqual(len(names), 6)


class CoverageCommandTests(unittest.TestCase):
    """The coverage subcommand that nightly runs on its merged result file."""

    MACOS_27_WEBKIT_CHECKS = [
        "failed pages with secure connections required / control: the page before is in the macOS web engine",
        "failed pages with secure connections required / Back returns to the page before a server without TLS",
        "failed pages with secure connections required / Back returns to the page before an unknown name",
        "failed pages with secure connections required / a good address loads after the message",
        "text in both engines / the text of a page is drawn in webkit",
    ]

    def setUp(self):
        self.result = copy.deepcopy(RESULT)
        del self.result["builds"]["baseline"]
        self.result["release"] = False
        self.candidate = self.result["builds"]["candidate"]
        self.allowed = [
            copy.deepcopy(ENTRY),
            {**ENTRY, "checks": ["update the installed build / About shows the new version"]},
        ]

    def run_coverage(self, today=TODAY, runner=None, use_repo_list=False):
        out, errors = io.StringIO(), io.StringIO()
        with tempfile.TemporaryDirectory() as directory:
            result_path = Path(directory) / "real-window-result.json"
            result_path.write_text(json.dumps(self.result), encoding="utf-8")
            listed = gate.NOT_TESTED if use_repo_list else Path(directory) / "not_tested.json"
            if not use_repo_list:
                listed.write_text(json.dumps(self.allowed), encoding="utf-8")
            clock = mock.Mock(wraps=datetime.datetime)
            clock.now.return_value = datetime.datetime.combine(today, datetime.time())
            arguments = ["coverage", "--result", str(result_path)]
            if runner is not None:
                arguments += ["--runner", runner]
            with mock.patch.object(gate, "NOT_TESTED", listed), \
                    mock.patch.object(gate.datetime, "datetime", clock), \
                    contextlib.redirect_stdout(out), contextlib.redirect_stderr(errors):
                status = gate.main(arguments)
        return status, out.getvalue() + errors.getvalue()

    def test_allowlisted_not_tested_passes_for_candidate_only_run(self):
        """Baseline-only entries in not_tested.json do not falsely fail a candidate-only nightly run."""
        status, output = self.run_coverage()
        self.assertEqual(status, 0, output)
        self.assertIn("Every untested check is listed", output)

    def test_unallowlisted_not_tested_fails_nightly_coverage(self):
        self.candidate["not_tested"][DISPLAY] = "one display"
        status, output = self.run_coverage()
        self.assertEqual(status, 1, output)
        self.assertIn("coverage check failed", output)
        self.assertIn(f"{DISPLAY}: not tested (one display)", output)

    def test_expired_allowlist_entry_fails_nightly_coverage(self):
        self.allowed[0]["until"] = "2027-01-09"
        status, output = self.run_coverage()
        self.assertEqual(status, 1, output)
        self.assertIn("allowed until 2027-01-09 only; ask the maintainer (#1)", output)

    def test_fewer_than_three_proven_sites_fails_nightly_coverage(self):
        self.candidate["proven_sites"] = ["TED", "Vimeo"]
        status, output = self.run_coverage()
        self.assertEqual(status, 1, output)
        self.assertIn("fullscreen held on 2 public sites", output)

    def test_both_builds_still_flags_baseline_only_gaps_and_unneeded_entries(self):
        self.result["builds"]["baseline"] = copy.deepcopy(RESULT["builds"]["baseline"])
        self.result["missing_from_candidate"] = [DISPLAY]
        status, output = self.run_coverage()
        self.assertEqual(status, 1, output)
        self.assertIn(f"{DISPLAY}: checked for the last release, not for the candidate", output)
        self.assertIn("update the installed build / About shows the new version: no longer needed", output)

    def test_macos_27_allowlists_the_five_webkit_checks(self):
        self.candidate["not_tested"] = {
            check: "a plain WebKit window shows no text on this Mac either"
            for check in self.MACOS_27_WEBKIT_CHECKS
        }
        status, output = self.run_coverage(runner="xcode-27", use_repo_list=True)
        self.assertEqual(status, 0, output)
        # Also works when the runner comes from result metadata rather than --runner.
        self.result["runner"] = "xcode-27"
        status, output = self.run_coverage(use_repo_list=True)
        self.assertEqual(status, 0, output)

    def test_macos_26_still_rejects_the_five_webkit_checks_when_not_tested(self):
        self.candidate["not_tested"] = {
            check: "a plain WebKit window shows no text on this Mac either"
            for check in self.MACOS_27_WEBKIT_CHECKS
        }
        status, output = self.run_coverage(runner="macos-26", use_repo_list=True)
        self.assertEqual(status, 1, output)
        for check in self.MACOS_27_WEBKIT_CHECKS:
            self.assertIn(f"{check}: not tested", output)

    def test_macos_26_passes_when_the_five_webkit_checks_run(self):
        self.candidate["not_tested"] = {}
        self.candidate["tested"] = list(self.MACOS_27_WEBKIT_CHECKS)
        status, output = self.run_coverage(runner="macos-26", use_repo_list=True)
        self.assertEqual(status, 0, output)

    def test_stale_scoped_entry_fails_when_check_runs_on_its_runner(self):
        ran_check = self.MACOS_27_WEBKIT_CHECKS[-1]
        self.candidate["not_tested"] = {
            check: "a plain WebKit window shows no text on this Mac either"
            for check in self.MACOS_27_WEBKIT_CHECKS[:-1]
        }
        self.candidate["tested"] = [ran_check]
        status, output = self.run_coverage(runner="xcode-27", use_repo_list=True)
        self.assertEqual(status, 1, output)
        self.assertIn(f"not_tested.json, {ran_check}: no longer needed, remove it", output)

    def test_stale_global_entry_fails_when_check_runs_in_candidate_only_run(self):
        self.candidate["not_tested"] = {}
        self.candidate["tested"] = [CAMERA]
        status, output = self.run_coverage(runner="macos-26")
        self.assertEqual(status, 1, output)
        self.assertIn(f"not_tested.json, {CAMERA}: no longer needed, remove it", output)

    def test_invalid_runners_field_fails_validation(self):
        for bad in ([], "xcode-27", ["macos-99"]):
            with self.subTest(bad=bad):
                self.allowed = [{**ENTRY, "runners": bad}]
                status, output = self.run_coverage(runner="xcode-27")
                self.assertEqual(status, 1, output)
                self.assertIn("invalid runners", output)


class CompareTests(unittest.TestCase):
    def compare(self, built, tested=TOOLCHAIN):
        errors = io.StringIO()
        with tempfile.TemporaryDirectory() as directory:
            result = Path(directory) / "result.json"
            result.write_text(json.dumps({"builds": {"candidate": {"toolchain": tested}}}))
            with mock.patch.object(gate, "inspect_bundle", return_value=built), \
                    contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(errors):
                status = gate.main(["compare", "--result", str(result), "--app", "Shaar.app"])
        return status, errors.getvalue()

    def test_the_signature_and_the_mac_may_differ(self):
        self.assertEqual(self.compare({**TOOLCHAIN, "signing": "Developer ID", "runner_macos": "27.2.1"})[0], 0)

    def test_another_engine_or_toolchain_stops(self):
        for key in TOOLCHAIN:
            with self.subTest(key=key):
                status, errors = self.compare({**TOOLCHAIN, key: "other"})
                self.assertEqual(status, 1)
                self.assertIn(f"{key}: tested {TOOLCHAIN[key]}, built other", errors)

    def test_a_value_that_nobody_knows_stops(self):
        for key in gate.COMPARED:
            unknown = {**TOOLCHAIN, key: gate.UNKNOWN}
            without = {name: value for name, value in TOOLCHAIN.items() if name != key}
            with self.subTest(key=key):
                self.assertEqual(self.compare(unknown, unknown)[0], 1)
                self.assertEqual(self.compare(without, without)[0], 1)

    def test_a_bundle_says_everything_that_is_compared(self):
        with tempfile.TemporaryDirectory() as directory:
            self.assertLessEqual(set(gate.COMPARED), set(gate.inspect_bundle(Path(directory))))


class ResultFileTests(unittest.TestCase):
    """What the verify job writes for the gate."""

    new = [Check("a", "works (round 9)", PASS), Check("a", "camera", NOT_TESTED, "no camera")]
    released = {"known_failures": {"a / gone": "#2", "a / the case runs to its end": "#2"}}
    record = {"known_failures": {}}
    release = "true"
    test_jobs = "success"

    def shard(self, root, build, name, checks, digest):
        directory = root / f"real-window-{build}-{name}-{RUN}-1"
        directory.mkdir()
        info = {"toolchain": TOOLCHAIN, "install": {"run": SOURCE, "headSha": COMMIT, "sha256": digest}}
        (directory / "results.json").write_text(json.dumps({"build": info, "checks": [vars(item) for item in checks]}))

    def verify(self, candidate_digests=("1", "1"), without_results="", runner=""):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            old = [Check("a", "works (round 1)", PASS), Check("a", "gone", KNOWN_FAILURE),
                   Check("a", "note", NOT_TESTED), Check("a", "the case runs to its end", KNOWN_FAILURE)]
            for shard, digest in zip(("core", "files"), candidate_digests):
                self.shard(root, "baseline", shard, old, "0")
                self.shard(root, "candidate", shard, self.new, digest)
            if without_results:
                (root / f"real-window-{without_results}-files-{RUN}-1/results.json").unlink()
            records = root / "builds.json"
            records.write_text(json.dumps({"baseline": self.released, "candidate": self.record}))
            pin = root / "pin.json"
            pin.write_text(json.dumps({"releaseTag": TOOLCHAIN["engine"]}))
            output = root / "out/result.json"
            arguments = ["verify_shards.py", "--artifacts", str(root), "--builds", '["baseline", "candidate"]',
                         "--shards", '[{"name": "core", "scenarios": "a"}, {"name": "files", "scenarios": "b"}]', "--full-run", "true",
                         "--release", self.release, "--test-jobs", self.test_jobs, "--output", str(output)]
            if runner:
                arguments += ["--runner", runner]
            environment = {"GITHUB_SHA": COMMIT, "GITHUB_RUN_ID": str(RUN), "GITHUB_RUN_ATTEMPT": "1",
                           "GITHUB_STEP_SUMMARY": ""}
            with mock.patch.object(sys, "argv", arguments), mock.patch.dict(os.environ, environment), \
                    mock.patch.object(verify_shards, "BUILDS", records), \
                    mock.patch.object(verify_shards, "ENGINE_PIN", pin), contextlib.redirect_stdout(io.StringIO()):
                status = verify_shards.main()
            return status, json.loads(output.read_text())

    def test_it_holds_what_the_gate_reads(self):
        status, result = self.verify(runner="xcode-27")
        candidate = result["builds"]["candidate"]
        self.assertEqual(status, 0)
        self.assertEqual({key: result[key] for key in RESULT if key not in ("builds", "missing_from_candidate")},
                         {key: RESULT[key] for key in RESULT if key not in ("builds", "missing_from_candidate")})
        self.assertEqual(result["runner"], "xcode-27")
        self.assertEqual(candidate["package"], {"run": SOURCE, "headSha": COMMIT, "sha256": "1"})
        self.assertEqual(candidate["counts"], {PASS: 2, NOT_TESTED: 2})
        self.assertEqual(candidate["not_tested"], {"a / camera": "no camera"})
        self.assertEqual(candidate["tested"], ["a / works (round n)"])
        self.assertEqual(result["missing_from_candidate"], ["a / gone"])
        self.assertEqual(gate.result_problems(result, {"id": RUN, "run_attempt": 1}, COMMIT), [])

    def test_a_job_that_was_cut_off_never_counts_as_passed(self):
        """It leaves its pictures without results, or the results of what it had finished, which can all be fine."""
        run, lost = {"id": RUN, "run_attempt": 1}, "shard files: missing results.json"
        for build in ("baseline", "candidate"):
            with self.subTest(build=build):
                status, result = self.verify(without_results=build)
                self.assertEqual((status, result["builds"][build]["problems"][0]), (1, lost))
                self.assertIn(f"{build}: {lost}", gate.result_problems(result, run, COMMIT))
        for self.test_jobs in ("failure", "cancelled"):
            with self.subTest(test_jobs=self.test_jobs):
                self.assertEqual(gate.result_problems(self.verify()[1], run, COMMIT),
                                 [f"test jobs: {self.test_jobs}, expected success"])

    def test_the_workflow_says_how_the_jobs_ended(self):
        workflow = (gate.ROOT / gate.REAL_WINDOW).read_text(encoding="utf-8")
        test, verify = workflow.split("\n  test:\n", 1)[1].split("\n  verify:\n", 1)
        self.assertNotIn("continue-on-error", test)
        self.assertIn("needs: [select, test]\n    if: ${{ !cancelled() && ", verify)
        self.assertIn("TEST_JOBS: ${{ needs.test.result }}\n", verify)
        self.assertIn('--test-jobs "$TEST_JOBS"\n', verify)

    def test_a_release_run_excuses_nothing_that_waits_for_a_newer_engine(self):
        """Also when a shard did excuse it, because it was not told that this is a release run."""
        later, popup = "link / opens", "popup / drawn (round n)"
        self.record = {"known_failures": {"pane / press": "#4127"}, "before_engine": {"71": {
            "known_failures": {later: "#4113"}, "intermittent_failures": {popup: "#4093"}}}}
        self.new = [Check("pane", "press", KNOWN_FAILURE), Check("link", "opens", KNOWN_FAILURE),
                    Check("popup", "drawn (round 3)", KNOWN_FAILURE)]
        for self.release in ("false", ""):
            status, result = self.verify()
            self.assertEqual((status, result["release"]), (0, False))
            self.assertEqual(result["builds"]["candidate"]["known_failures"],
                             {"pane / press": "#4127", later: "#4113", popup: "#4093"})
        self.release = "true"
        status, result = self.verify()
        self.assertEqual((status, result["release"]), (1, True))
        self.assertEqual(result["builds"]["candidate"]["problems"],
                         [f"{key}: excused without an entry for this run" for key in (later, popup)])

    def test_a_site_is_proven_when_fullscreen_was_entered_and_held(self):
        def visit(name, entered, held):
            return [Check(f"site {name}", public_sites.ENTERS, entered), Check(f"site {name}", public_sites.HOLDS, held)]

        checks = [*visit("TED", PASS, PASS), *visit("DW news", PASS, FAIL), *visit("Dailymotion", FAIL, PASS),
                  *visit("Vimeo page", PASS, PASS), *visit("Vimeo player", PASS, PASS), *visit("unknown", PASS, PASS),
                  Check("site YouTube", "fullscreen", NOT_TESTED)]
        self.assertEqual(verify_shards.build_result([], checks, {}, [])["proven_sites"], ["TED", "Vimeo"])

    def test_a_failure_on_a_site_becomes_a_problem(self):
        self.new = [Check("site TED", public_sites.ENTERS, PASS), Check("site TED", public_sites.HOLDS, FAIL)]
        status, result = self.verify()
        self.assertEqual(status, 1)
        self.assertIn(f"site TED / {public_sites.HOLDS}: fail", result["builds"]["candidate"]["problems"])

    def test_two_packages_in_one_run_are_a_problem(self):
        status, result = self.verify(candidate_digests=("1", "2"))
        self.assertEqual(status, 1)
        self.assertEqual(result["builds"]["candidate"]["problems"], ["the shards did not test the same package"])

    def test_only_checks_that_do_not_depend_on_chance_can_be_missing(self):
        def click(scenario):
            return Check(scenario, evidence.FIRST_CLICK, PASS)

        released = [click("update"), Check("fullscreen", f"{evidence.FAILED_FULLSCREEN} (escape)", PASS),
                    Check("update", "the scenario runs to its end", KNOWN_FAILURE), Check("update", "opens", PASS)]
        self.assertEqual(verify_shards.missing_checks(released, [click("windows")]), ["update / opens"])
        self.assertEqual(verify_shards.missing_checks(released, []), [evidence.FIRST_CLICK, "update / opens"])

    def test_a_failure_is_written_as_a_problem(self):
        self.assertEqual(verify_shards.build_result([], [Check("a", "b", FAIL)], {}, ["a / b: fail"])["problems"],
                         ["a / b: fail"])

    def test_a_failing_baseline_check_blocks_the_gate_unless_listed_as_intermittent(self):
        run = {"id": RUN, "run_attempt": 1}
        key = "300 open pages / the window is gone in 500 ms"
        failing_check = Check("300 open pages", "the window is gone in 500 ms", FAIL)
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            old = [Check("a", "works (round 1)", PASS), Check("a", "gone", KNOWN_FAILURE),
                   Check("a", "note", NOT_TESTED), Check("a", "the case runs to its end", KNOWN_FAILURE),
                   failing_check]
            for shard in ("core", "files"):
                self.shard(root, "baseline", shard, old, "0")
                self.shard(root, "candidate", shard, self.new, "1")
            records = root / "builds.json"
            records.write_text(json.dumps({"baseline": self.released, "candidate": self.record}))
            pin = root / "pin.json"
            pin.write_text(json.dumps({"releaseTag": TOOLCHAIN["engine"]}))
            output = root / "out/result.json"
            arguments = ["verify_shards.py", "--artifacts", str(root), "--builds", '["baseline", "candidate"]',
                         "--shards", '[{"name": "core", "scenarios": "a"}, {"name": "files", "scenarios": "b"}]',
                         "--full-run", "true", "--release", "true", "--test-jobs", "success", "--output", str(output)]
            environment = {"GITHUB_SHA": COMMIT, "GITHUB_RUN_ID": str(RUN), "GITHUB_RUN_ATTEMPT": "1",
                           "GITHUB_STEP_SUMMARY": ""}
            with mock.patch.object(sys, "argv", arguments), mock.patch.dict(os.environ, environment), \
                    mock.patch.object(verify_shards, "BUILDS", records), \
                    mock.patch.object(verify_shards, "ENGINE_PIN", pin), contextlib.redirect_stdout(io.StringIO()):
                status = verify_shards.main()
            result = json.loads(output.read_text())
            self.assertEqual(status, 1)
            self.assertIn(f"{key}: fail", result["builds"]["baseline"]["problems"])
            self.assertIn(f"baseline: {key}: fail", gate.result_problems(result, run, COMMIT))

            baseline_with_intermittent = {**self.released, "intermittent_failures": {key: "v0.3.7"}}
            records.write_text(json.dumps({"baseline": baseline_with_intermittent, "candidate": self.record}))
            known, intermittent = evidence.expected_failures(baseline_with_intermittent, None, release=True)
            for check_status in (FAIL, PASS):
                with self.subTest(check_status=check_status):
                    judged = evidence.apply_known_failures(
                        [*old[:-1], Check("300 open pages", "the window is gone in 500 ms", check_status)],
                        known, intermittent)
                    for shard in ("core", "files"):
                        shard_dir = root / f"real-window-baseline-{shard}-{RUN}-1"
                        info = {"toolchain": TOOLCHAIN, "install": {"run": SOURCE, "headSha": COMMIT, "sha256": "0"}}
                        (shard_dir / "results.json").write_text(
                            json.dumps({"build": info, "checks": [vars(item) for item in judged]}))
                    with mock.patch.object(sys, "argv", arguments), mock.patch.dict(os.environ, environment), \
                            mock.patch.object(verify_shards, "BUILDS", records), \
                            mock.patch.object(verify_shards, "ENGINE_PIN", pin), \
                            contextlib.redirect_stdout(io.StringIO()):
                        status = verify_shards.main()
                    result = json.loads(output.read_text())
                    self.assertEqual(status, 0)
                    self.assertEqual(result["builds"]["baseline"]["problems"], [])
                    self.assertEqual(gate.result_problems(result, run, COMMIT), [])


if __name__ == "__main__":
    unittest.main()
