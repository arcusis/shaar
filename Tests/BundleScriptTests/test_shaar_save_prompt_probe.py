# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The save-prompt probe only passes after each fixture form reaches its POST handler."""

import http.client
import importlib.util
import json
from pathlib import Path
import sqlite3
import sys
import threading
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "shaar_save_prompt_probe", ROOT / "scripts" / "test-shaar-save-prompt.py"
)
PROBE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PROBE)


class SavePromptFixtureSubmissionTests(unittest.TestCase):
    def setUp(self):
        self.server = PROBE.FixtureServer(("127.0.0.1", 0), PROBE.Fixture)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=2)

    def test_submit_button_stays_in_normal_flow_below_form_fields(self):
        self.assertNotIn("style=", PROBE.BUTTON)

    def test_receipt_tracks_password_card_and_address_posts_by_referer(self):
        for form in ("/password", "/card", "/address"):
            connection = http.client.HTTPConnection(*self.server.server_address)
            connection.request(
                "POST", "/saved", body=b"fixture=1",
                headers={"Referer": f"http://127.0.0.1:{self.server.server_port}{form}"},
            )
            response = connection.getresponse()
            response.read()
            self.assertEqual(response.status, 200, form)
            connection.close()

        self.assertEqual(self.server.submitted_forms(), ["/address", "/card", "/password"])

    def test_unrelated_referer_does_not_count_as_a_fixture_submission(self):
        self.server.record_submission("http://127.0.0.1:8000/other")
        self.assertEqual(self.server.submitted_forms(), [])

    def test_prompt_screenshots_are_copied_out_of_the_temporary_probe_directory(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "probe"
            source.mkdir()
            for name in PROBE.PROMPT_NAMES:
                (source / f"save-prompt-{name}.png").write_bytes(name.encode())

            receipt = root / "receipt.json"
            english_dir = PROBE.screenshot_directory(receipt, "en")
            hebrew_dir = PROBE.screenshot_directory(receipt, "he")
            english = PROBE.copy_prompt_screenshots(source, english_dir)
            hebrew = PROBE.copy_prompt_screenshots(source, hebrew_dir)

            expected = {name: str(english_dir / f"save-prompt-{name}.png")
                        for name in PROBE.PROMPT_NAMES}
            self.assertEqual(english, expected)
            self.assertEqual(
                set(hebrew), set(PROBE.PROMPT_NAMES))
            self.assertNotEqual(english["card-save"], hebrew["card-save"])
            self.assertEqual(
                (english_dir / "save-prompt-address-dismiss.png").read_bytes(),
                b"address-dismiss")
            with self.assertRaises(ValueError):
                PROBE.screenshot_directory(receipt, "fr")

    def test_action_submission_counts_distinguish_each_choice(self):
        for _ in range(2):
            self.server.record_submission("http://127.0.0.1:8000/card")
        self.server.record_submission("http://127.0.0.1:8000/address")
        self.assertEqual(
            self.server.submission_counts(), {"/card": 2, "/address": 1})

    def test_full_run_expects_the_seven_address_strike_submissions(self):
        self.assertEqual(
            PROBE.expected_submission_counts(False, True),
            {"/password": 1, "/card": 2, "/address": 9})
        self.assertEqual(PROBE.expected_address_hooks(False, True), 8)
        self.assertEqual(PROBE.expected_submission_counts(True, False), {"/password": 1})

    def test_engine_without_ignore_skips_only_the_strike_submissions(self):
        self.assertEqual(
            PROBE.expected_submission_counts(False, False),
            {"/password": 1, "/card": 2, "/address": 2})
        self.assertEqual(PROBE.expected_address_hooks(False, False), 2)

    def test_address_hook_count_reads_only_address_hook_stages(self):
        stages = ["hook:address", "offer:entered", "hook:card", "hook:address"]
        self.assertEqual(PROBE.address_hook_count(stages), 2)

    def test_address_strike_scenario_turns_the_setting_off_then_declines_three_times(self):
        source = (
            ROOT / "Sources" / "ShaarVerification" / "ShaarSavePromptStrikeProbe.swift").read_text()
        start = source.index("static func addressStrikes(")
        body = source[start:source.index("static func ignoredAddressRound(", start)]
        self.assertLess(body.index("defaults.set(false, forKey: key)"),
                        body.index("ShaarSavePromptStrikeRounds.ignored"))
        self.assertLess(body.index("defaults.set(true, forKey: key)"),
                        body.index("ShaarSavePromptStrikeRounds.declined"))
        self.assertIn("defer { defaults.removeObject(forKey: key) }", body)

    def test_save_offer_scenarios_keep_the_selected_browser_context(self):
        source = (ROOT / "Sources" / "ShaarVerification" / "ShaarSavePromptProbe.swift").read_text()
        self.assertIn("for scenario in scenarios", source)
        self.assertIn("let caseContext = try freshContext(host: host, from: context)", source)

    def test_receipt_reports_save_preferences_from_uuid_profiles(self):
        with tempfile.TemporaryDirectory() as temporary:
            data_root = Path(temporary) / "Chromium"
            profile = data_root / "Profile c95c57fb-72b2-4a99-b242-745585bbc06b"
            profile.mkdir(parents=True)
            (profile / "Preferences").write_text(json.dumps({
                "credentials_enable_service": True,
                "autofill": {"profile_enabled": True, "credit_card_enabled": True},
            }))

            self.assertEqual(PROBE.profile_autofill_preferences(data_root), [{
                "profile": "Profile c95c57fb-72b2-4a99-b242-745585bbc06b",
                "credentialsEnableService": True,
                "autofillProfileEnabled": True,
                "autofillCreditCardEnabled": True,
            }])

    def write_login_data(self, profile, rows):
        profile.mkdir(parents=True, exist_ok=True)
        database = sqlite3.connect(profile / "Login Data")
        database.execute(
            "CREATE TABLE logins (origin_url TEXT, username_value TEXT, "
            "blacklisted_by_user INTEGER, password_value BLOB)"
        )
        database.executemany("INSERT INTO logins VALUES (?, ?, ?, ?)", rows)
        database.commit()
        database.close()

    def test_declined_password_passes_only_when_no_profile_stored_the_fixture(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "Chromium"
            self.write_login_data(root / "Default", [])
            self.write_login_data(
                root / "Profile c95c57fb-72b2-4a99-b242-745585bbc06b",
                [("http://127.0.0.1:8001/", "parity-user", 0, b"secret")])
            origin = "http://127.0.0.1:8000/"

            evidence = PROBE.profile_password_evidence(root, "parity-user", origin)
            self.assertTrue(PROBE.password_declined_without_saving(evidence))

            self.write_login_data(
                root / "Profile 00000000-0000-0000-0000-000000000001",
                [(origin, "parity-user", 0, b"secret")])
            evidence = PROBE.profile_password_evidence(root, "parity-user", origin)
            self.assertFalse(PROBE.password_declined_without_saving(evidence))
            self.assertNotIn("secret", repr(evidence))

    def test_declined_password_needs_readable_login_stores(self):
        self.assertFalse(PROBE.password_declined_without_saving([]))
        self.assertFalse(PROBE.password_declined_without_saving(
            [{"profile": "Default", "loginTableAvailable": False}]))

    def test_card_and_address_fixtures_include_valid_autocomplete_data(self):
        swift = (ROOT / "Sources" / "ShaarVerification" / "ShaarSavePromptProbe.swift").read_text()
        card_number = "4111111111111111"
        digits = [int(digit) for digit in card_number]
        doubled = [digit * 2 if index % 2 == 1 else digit
                   for index, digit in enumerate(reversed(digits))]
        luhn_total = sum(digit - 9 if digit > 9 else digit for digit in doubled)
        self.assertEqual(luhn_total % 10, 0)
        self.assertIn(f'("card-number", "{card_number}")', swift)
        self.assertIn('("card-exp-month", "12")', swift)
        self.assertIn('("card-exp-year", Self.cardExpiryYear(relativeTo: .now))', swift)
        self.assertIn('"card-name", "Probe ', swift)
        self.assertIn('"address-name", "Probe ', swift)
        self.assertIn('"address-street", "1 ', swift)
        self.assertIn('"address-city", "Mountain View"', swift)
        self.assertIn('"address-postal", "94043"', swift)
        self.assertIn('"address-country", "United States"', swift)
        fixture = (ROOT / "scripts" / "test-shaar-save-prompt.py").read_text()
        self.assertGreaterEqual(fixture.count('method="post" autocomplete="on"'), 3)
        for autocomplete in (
            "cc-name", "cc-number", "cc-exp-month", "cc-exp-year", "name",
            "street-address", "address-level2", "address-level1", "postal-code",
            "country-name",
        ):
            with self.subTest(autocomplete=autocomplete):
                self.assertIn(f'autocomplete="{autocomplete}"', fixture)
        for field_id in (
            "card-name", "card-number", "card-exp-month", "card-exp-year",
            "address-name", "address-street", "address-city", "address-postal",
            "address-country",
        ):
            with self.subTest(field_id=field_id):
                self.assertIn(f'<label for="{field_id}">', fixture)

    def test_receipt_keeps_only_known_trusted_input_failure_stages(self):
        output = (
            "Trusted probe text: trusted input failed at target unavailable before text commit\n"
            "Trusted probe text: trusted input failed at render surface unavailable\n"
            "Trusted probe text: trusted input failed at engine request rejected\n"
            "Trusted probe text: trusted input failed at user supplied secret\n"
        )
        self.assertEqual(
            PROBE.trusted_input_failure_stages(output),
            ["target unavailable before text commit", "render surface unavailable",
             "engine request rejected"],
        )

    def test_receipt_keeps_redacted_trusted_text_field_diagnostics(self):
        diagnostics = PROBE.safe_trusted_text_diagnostics({
            "trustedTextDiagnostics": [{
                "valuesEntered": True,
                "fields": [{
                    "id": "password", "present": True, "valueMatches": False,
                    "valueLength": 13, "focused": True, "value": "secret-value",
                }],
                "activeElementIsInput": True,
                "activeInputType": "password",
                "unexpected": "discarded",
            }],
            "unexpected": "discarded",
        })

        self.assertEqual(diagnostics, [{
            "valuesEntered": True,
            "fields": [{
                "id": "password", "present": True, "valueMatches": False,
                "valueLength": 13, "focused": True,
            }],
            "activeElementIsInput": True,
            "activeInputType": "password",
        }])

    def test_public_progress_never_prints_verification_values(self):
        receipt = {
            "passed": False,
            "rows": [{"detail": "fixture-password-secret"}],
            "storageDiagnostics": ["fixture-password-secret"],
        }
        self.assertEqual(PROBE.public_progress(receipt), "Save-prompt proof: FAIL; rows=1")

    def test_profile_receipt_keeps_only_save_offer_preference_booleans(self):
        with tempfile.TemporaryDirectory() as temporary:
            profile = Path(temporary) / "Chromium" / "Default"
            profile.mkdir(parents=True)
            (profile / "Preferences").write_text(
                '{"credentials_enable_service":true,"autofill":'
                '{"profile_enabled":false,"credit_card_enabled":true},'
                '"homepage":"https://example.invalid"}'
            )

            self.assertEqual(PROBE.profile_autofill_preferences(profile.parent), [{
                "profile": "Default",
                "credentialsEnableService": True,
                "autofillProfileEnabled": False,
                "autofillCreditCardEnabled": True,
            }])

    def test_profile_receipt_detects_only_the_matching_fixture_login(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "Chromium"
            self.write_login_data(root / "Default", [
                ("http://127.0.0.1:8000/password", "parity-user", 0, b"secret"),
                ("http://127.0.0.1:8001/", "parity-user", 0, b"secret"),
                ("http://127.0.0.1:8000/", "blocked-user", 1, b"secret"),
            ])

            evidence = PROBE.profile_password_evidence(
                root, "parity-user", "http://127.0.0.1:8000/")

            self.assertEqual(len(evidence), 1)
            self.assertTrue(evidence[0]["fixtureCredentialStored"])
            self.assertEqual(evidence[0]["fixtureOriginLoginCount"], 2)
            self.assertNotIn("secret", repr(evidence))



class SavePromptEngineLoggingTests(unittest.TestCase):
    def test_engine_logging_switches_travel_in_the_engine_test_switch_variable(self):
        environment = PROBE.probe_environment(Path("/tmp/probe-home"))

        self.assertEqual(environment["SHAAR_ENGINE_TESTING"], "1")
        self.assertEqual(environment["HOME"], "/tmp/probe-home")
        self.assertEqual(environment["SHAAR_ENGINE_TEST_SWITCHES"],
                         "--enable-logging=stderr --log-level=0")

    def test_app_command_line_does_not_carry_chromium_logging_switches(self):
        source = (ROOT / "scripts" / "test-shaar-save-prompt.py").read_text()
        command = source[source.index("command = ["):]
        command = command[:command.index("]")]
        self.assertNotIn("--enable-logging", command)


class SavePromptTimeoutEvidenceTests(unittest.TestCase):
    def test_timed_out_run_keeps_output_written_before_the_kill(self):
        script = (
            "import sys, time\n"
            "print('SHAAR_SAVE_PROMPT_DIAGNOSTIC hook:password', flush=True)\n"
            "print('Trusted probe text: trusted input failed at capture timed out', "
            "file=sys.stderr, flush=True)\n"
            "time.sleep(30)\n"
        )
        run = PROBE.run_probe([sys.executable, "-c", script], None, timeout=2)

        self.assertTrue(run.timed_out)
        self.assertIsNone(run.returncode)
        self.assertEqual(PROBE.diagnostic_stages(run.output), ["hook:password"])
        self.assertEqual(PROBE.trusted_input_failure_stages(run.output), ["capture timed out"])

    def test_completed_run_reports_its_exit_code(self):
        run = PROBE.run_probe([sys.executable, "-c", "raise SystemExit(3)"], None)

        self.assertFalse(run.timed_out)
        self.assertEqual(run.returncode, 3)

    def test_partial_report_is_read_and_copied_next_to_the_receipt(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            report = root / "probe" / "report.json"
            report.parent.mkdir()
            report.write_text(json.dumps({
                "passed": False, "partial": True, "rows": [{"name": "password-dismiss"}],
                "progress": {"scenario": "save:password", "stage": "wait-prompt password"},
            }))
            receipt = root / "out" / "save-prompt.receipt.json"

            copied = PROBE.copy_probe_report(report, receipt)

            self.assertEqual(copied, str(root / "out" / "save-prompt.receipt.report.json"))
            self.assertEqual(PROBE.read_report(Path(copied))["progress"]["stage"],
                             "wait-prompt password")

    def test_report_copy_refuses_a_symlinked_destination(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            report = root / "report.json"
            report.write_text("{}")
            outside = root / "outside.json"
            outside.write_text("preserve this")
            receipt = root / "save-prompt.receipt.json"
            PROBE.report_copy_path(receipt).symlink_to(outside)

            self.assertIsNone(PROBE.copy_probe_report(report, receipt))
            self.assertEqual(outside.read_text(), "preserve this")

    def test_output_tail_masks_fixture_secrets_and_keeps_the_last_lines(self):
        output = "\n".join(f"line {index}" for index in range(10))
        output += "\nfilled parity-secret and 4111111111111111\n"
        tail = PROBE.output_tail(output, lines=3)
        self.assertEqual(
            tail, "line 8\nline 9\nfilled <fixture-secret> and <fixture-card>\n")

    def test_unreadable_or_missing_report_reads_as_empty(self):
        with tempfile.TemporaryDirectory() as temporary:
            report = Path(temporary) / "report.json"
            self.assertEqual(PROBE.read_report(report), {})
            report.write_text('{"passed": false, "rows": [')
            self.assertEqual(PROBE.read_report(report), {})


if __name__ == "__main__":
    unittest.main()
