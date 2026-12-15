# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A Mac App Store profile and the sandbox entitlements are checked before anything is signed."""

import importlib.util
import plistlib
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
SCRIPTS = REPO / "scripts"
sys.path.insert(0, str(SCRIPTS))
SPEC = importlib.util.spec_from_file_location("appstore_signing", SCRIPTS / "appstore_signing.py")
appstore_signing = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = appstore_signing
SPEC.loader.exec_module(appstore_signing)

APP_ENTITLEMENTS = REPO / "Resources/Signing/AppStore.entitlements"
INHERIT_ENTITLEMENTS = REPO / "Resources/Signing/AppStoreInherit.entitlements"
JIT = "com.apple.security.cs.allow-jit"


def valid_profile():
    return {
        "TeamIdentifier": [appstore_signing.TEAM_ID],
        "ApplicationIdentifierPrefix": [appstore_signing.TEAM_ID],
        "Platform": ["OSX"],
        "ExpirationDate": datetime.now(timezone.utc) + timedelta(days=30),
        "Entitlements": {
            "com.apple.application-identifier": appstore_signing.APPLICATION_IDENTIFIER,
            "com.apple.developer.team-identifier": appstore_signing.TEAM_ID,
        },
    }


class ProfileCheckTests(unittest.TestCase):
    def test_mac_app_store_profile_passes(self):
        self.assertEqual(appstore_signing.profile_problems(valid_profile()), [])

    def test_wrong_team_bundle_or_wildcard_is_refused(self):
        cases = {
            "team": ("TeamIdentifier", ["ABCDE12345"], "team"),
            "prefix": ("ApplicationIdentifierPrefix", ["ABCDE12345"], "prefix"),
        }
        for name, (key, value, expected) in cases.items():
            with self.subTest(name):
                profile = valid_profile() | {key: value}
                self.assertTrue(any(expected in p for p in appstore_signing.profile_problems(profile)))
        for identifier in ("F9Z784RA6D.com.example.other", "F9Z784RA6D.*", None):
            with self.subTest(identifier=identifier):
                profile = valid_profile()
                profile["Entitlements"]["com.apple.application-identifier"] = identifier
                self.assertTrue(
                    any("application identifier" in p for p in appstore_signing.profile_problems(profile)))

    def test_developer_id_development_and_ad_hoc_profiles_are_refused(self):
        developer_id = valid_profile() | {"ProvisionsAllDevices": True}
        development = valid_profile() | {"ProvisionedDevices": ["00000000-0000000000000000"]}
        self.assertIn(
            "profile is a Developer ID profile, not a Mac App Store profile",
            appstore_signing.profile_problems(developer_id),
        )
        self.assertTrue(any("development or ad hoc" in p for p in appstore_signing.profile_problems(development)))

    def test_expired_or_missing_expiration_is_refused(self):
        expired = valid_profile() | {"ExpirationDate": datetime.now(timezone.utc) - timedelta(days=1)}
        missing = {key: value for key, value in valid_profile().items() if key != "ExpirationDate"}
        for profile in (expired, missing):
            self.assertIn("profile is expired", appstore_signing.profile_problems(profile))

    def test_naive_expiration_counts_as_utc(self):
        profile = valid_profile() | {"ExpirationDate": datetime.now() + timedelta(days=30)}
        self.assertEqual(appstore_signing.profile_problems(profile), [])

    def test_non_macos_profile_is_refused(self):
        for platform in (["iOS"], "OSX", None):
            with self.subTest(platform=platform):
                profile = valid_profile() | {"Platform": platform}
                self.assertIn("profile is not a macOS profile", appstore_signing.profile_problems(profile))

    def test_debugger_entitlement_is_refused(self):
        profile = valid_profile()
        profile["Entitlements"]["com.apple.security.get-task-allow"] = True
        self.assertIn("profile allows a debugger", appstore_signing.profile_problems(profile))

    def test_profile_without_entitlements_is_refused(self):
        profile = valid_profile() | {"Entitlements": []}
        self.assertEqual(appstore_signing.profile_problems(profile)[-1], "profile has no entitlements")


class EntitlementTests(unittest.TestCase):
    def test_app_entitlements_are_the_sandbox_contract(self):
        entitlements = plistlib.loads(APP_ENTITLEMENTS.read_bytes())
        self.assertEqual(entitlements.pop("com.apple.security.application-groups"),
                         ["F9Z784RA6D.com.arcusis.browser"])
        self.assertEqual(
            set(entitlements),
            {
                "com.apple.security.app-sandbox",
                JIT,
                "com.apple.security.device.audio-input",
                "com.apple.security.device.bluetooth",
                "com.apple.security.device.camera",
                "com.apple.security.files.bookmarks.app-scope",
                "com.apple.security.files.downloads.read-write",
                "com.apple.security.files.user-selected.read-write",
                "com.apple.security.network.client",
                "com.apple.security.personal-information.location",
                "com.apple.security.print",
            },
        )
        self.assertTrue(all(value is True for value in entitlements.values()))

    def test_inherit_entitlements_hold_only_sandbox_and_inherit(self):
        self.assertEqual(
            plistlib.loads(INHERIT_ENTITLEMENTS.read_bytes()),
            {"com.apple.security.app-sandbox": True, "com.apple.security.inherit": True},
        )

    def test_app_entitlements_take_identifiers_from_the_profile(self):
        base = plistlib.loads(APP_ENTITLEMENTS.read_bytes())
        merged = appstore_signing.app_entitlements(base, valid_profile())
        self.assertEqual(merged["com.apple.application-identifier"], "F9Z784RA6D.com.arcusis.browser")
        self.assertEqual(merged["com.apple.developer.team-identifier"], "F9Z784RA6D")
        self.assertEqual({key: merged[key] for key in base}, base)

    def test_app_entitlements_refuse_a_base_that_is_not_sandboxed_or_inherits(self):
        profile = valid_profile()
        bad_bases = (
            {},
            {"com.apple.security.app-sandbox": True, "com.apple.security.inherit": True},
            {"com.apple.security.app-sandbox": True, "com.apple.application-identifier": "x"},
        )
        for base in bad_bases:
            with self.subTest(base=base), self.assertRaises(ValueError):
                appstore_signing.app_entitlements(base, profile)

    def test_inherited_entitlements_carry_only_upstream_jit(self):
        base = plistlib.loads(INHERIT_ENTITLEMENTS.read_bytes())
        upstream = {JIT: True, "com.apple.security.cs.disable-library-validation": True}

        entitlements, dropped = appstore_signing.inherited_entitlements(base, upstream)

        self.assertEqual(entitlements, base | {JIT: True})
        self.assertEqual(dropped, ["com.apple.security.cs.disable-library-validation"])

    def test_helpers_without_upstream_jit_stay_minimal(self):
        base = plistlib.loads(INHERIT_ENTITLEMENTS.read_bytes())
        for upstream in ({}, {JIT: False}):
            with self.subTest(upstream=upstream):
                entitlements, _ = appstore_signing.inherited_entitlements(base, upstream)
                self.assertEqual(entitlements, base)

    def test_inherit_requires_sandbox_and_inherit_in_base(self):
        with self.assertRaises(ValueError):
            appstore_signing.inherited_entitlements({"com.apple.security.app-sandbox": True}, {})


class CommandLineTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="appstore-signing-tests-")
        self.dir = Path(self.temp.name)

    def tearDown(self):
        self.temp.cleanup()

    def _run(self, *args):
        return subprocess.run(
            [sys.executable, str(SCRIPTS / "appstore_signing.py"), *args],
            capture_output=True, text=True,
        )

    def _profile_plist(self, profile):
        path = self.dir / "profile.plist"
        path.write_bytes(plistlib.dumps(profile))
        return str(path)

    def test_check_accepts_a_valid_profile_and_names_every_problem(self):
        ok = self._run("check", "--profile-plist", self._profile_plist(valid_profile()))
        self.assertEqual(ok.returncode, 0, ok.stderr)

        bad = valid_profile() | {"ProvisionsAllDevices": True, "TeamIdentifier": ["ABCDE12345"]}
        result = self._run("check", "--profile-plist", self._profile_plist(bad))
        self.assertEqual(result.returncode, 1)
        self.assertIn("Developer ID profile", result.stderr)
        self.assertIn("profile team is not F9Z784RA6D", result.stderr)

    def test_check_needs_exactly_one_profile_source(self):
        result = self._run("check")
        self.assertEqual(result.returncode, 1)
        self.assertIn("exactly one of --profile and --profile-plist", result.stderr)

    def test_app_entitlements_write_the_signed_contract(self):
        output = self.dir / "app.plist"
        result = self._run(
            "app-entitlements", "--base", str(APP_ENTITLEMENTS), "--output", str(output),
            "--profile-plist", self._profile_plist(valid_profile()),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        written = plistlib.loads(output.read_bytes())
        self.assertTrue(written["com.apple.security.app-sandbox"])
        self.assertEqual(written["com.apple.developer.team-identifier"], "F9Z784RA6D")

    def test_app_entitlements_write_nothing_for_a_bad_profile(self):
        output = self.dir / "app.plist"
        bad = valid_profile() | {"ExpirationDate": datetime.now(timezone.utc) - timedelta(days=1)}
        result = self._run(
            "app-entitlements", "--base", str(APP_ENTITLEMENTS), "--output", str(output),
            "--profile-plist", self._profile_plist(bad),
        )
        self.assertEqual(result.returncode, 1)
        self.assertFalse(output.exists())

    def test_inherit_entitlements_treat_empty_or_missing_upstream_as_none(self):
        empty = self.dir / "empty.plist"
        empty.write_bytes(b"")
        for index, upstream in enumerate((empty, self.dir / "missing.plist")):
            with self.subTest(upstream=upstream.name):
                output = self.dir / f"out{index}.plist"
                result = self._run(
                    "inherit-entitlements", "--base", str(INHERIT_ENTITLEMENTS),
                    "--upstream", str(upstream), "--output", str(output),
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(plistlib.loads(output.read_bytes()), plistlib.loads(INHERIT_ENTITLEMENTS.read_bytes()))

    def test_inherit_entitlements_keep_upstream_jit_and_report_the_rest(self):
        upstream = self.dir / "upstream.plist"
        upstream.write_bytes(plistlib.dumps({JIT: True, "com.apple.security.cs.allow-dyld-environment-variables": True}))
        output = self.dir / "out.plist"
        result = self._run(
            "inherit-entitlements", "--base", str(INHERIT_ENTITLEMENTS),
            "--upstream", str(upstream), "--output", str(output),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(plistlib.loads(output.read_bytes())[JIT])
        self.assertIn("allow-dyld-environment-variables", result.stderr)


if __name__ == "__main__":
    unittest.main()
