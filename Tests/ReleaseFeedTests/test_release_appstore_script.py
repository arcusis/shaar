# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import os
import plistlib
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "release-appstore.sh"
STUBBED_TOOLS = (
    "security", "codesign", "swift", "xcrun", "productbuild", "pkgutil", "git", "gh", "curl",
)


class ReleaseAppStoreOptionTests(unittest.TestCase):
    """Unsafe requests stop before signing, building, validating or uploading."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="release-appstore-tests-")
        self.tools = Path(self.temp.name)
        for name in STUBBED_TOOLS:
            tool = self.tools / name
            tool.write_text("#!/bin/bash\necho \"unexpected $0\" >&2\nexit 97\n")
            tool.chmod(0o755)
        self.missing_profile = str(self.tools / "missing.provisionprofile")

    def tearDown(self):
        self.temp.cleanup()

    def _run(self, *args, env=None):
        environment = os.environ | {
            "PATH": f"{self.tools}:{os.environ['PATH']}",
            "PYTHON": sys.executable,
            "SHAAR_APPSTORE_PROVISIONING_PROFILE": self.missing_profile,
        }
        for name in ("SHAAR_MOCK_KEYCHAIN", "SHAAR_DISTRIBUTION", "SHAAR_ASC_KEY_ID",
                     "SHAAR_ASC_ISSUER_ID", "SHAAR_ASC_PRIVATE_KEYS_DIR"):
            environment.pop(name, None)
        if env:
            environment.update(env)
        return subprocess.run(
            ["bash", str(SCRIPT), *args], cwd=REPO, env=environment, capture_output=True, text=True
        )

    def test_invalid_or_unsafe_options_fail_before_any_tool_runs(self):
        cases = (
            ("--unknown",),
            ("positional",),
            ("--validate", "--validate"),
            ("--upload", "--validate", "--upload"),
            ("--diagnostic-no-profile", "--diagnostic-no-profile"),
            ("--diagnostic-shell-bundle", "--diagnostic-shell-bundle"),
            ("--upload",),
            ("--diagnostic-no-profile", "--validate"),
            ("--diagnostic-shell-bundle", "--validate", "--upload"),
        )
        for args in cases:
            with self.subTest(args=args):
                result = self._run(*args)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertNotIn("unexpected", result.stderr)
                self.assertNotIn("==>", result.stdout)

    def test_upload_without_validate_names_the_reason(self):
        result = self._run("--upload")
        self.assertIn("--upload requires --validate", result.stderr)

    def test_other_distribution_is_refused_before_any_tool_runs(self):
        result = self._run(env={"SHAAR_DISTRIBUTION": "developerid"})

        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("SHAAR_DISTRIBUTION", result.stderr)
        self.assertNotIn("unexpected", result.stderr)

    def test_mock_keychain_is_refused_before_any_tool_runs(self):
        result = self._run(env={"SHAAR_MOCK_KEYCHAIN": "1"})

        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("SHAAR_MOCK_KEYCHAIN", result.stderr)
        self.assertNotIn("unexpected", result.stderr)

    def test_missing_python_names_the_bootstrap_command_before_any_tool_runs(self):
        result = self._run(env={"PYTHON": str(self.tools / "missing/bin/python")})

        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("run: bash scripts/bootstrap.sh", result.stderr)
        self.assertNotIn("unexpected", result.stderr)

    def test_missing_profile_stops_before_any_tool_runs(self):
        result = self._run()

        self.assertEqual(result.returncode, 1)
        self.assertIn("provisioning profile is missing", result.stderr)
        self.assertIn("--diagnostic-no-profile", result.stderr)
        self.assertNotIn("unexpected", result.stderr)
        self.assertNotIn("Building", result.stdout)

    def test_validate_without_api_key_stops_before_any_tool_runs(self):
        cases = (
            {},
            {"SHAAR_ASC_KEY_ID": "ABCDE12345"},
            {"SHAAR_ASC_KEY_ID": "short", "SHAAR_ASC_ISSUER_ID": "00000000-0000-0000-0000-000000000000"},
            {"SHAAR_ASC_KEY_ID": "ABCDE12345", "SHAAR_ASC_ISSUER_ID": "not-a-uuid"},
        )
        for env in cases:
            with self.subTest(env=sorted(env)):
                result = self._run("--validate", env=env)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("SHAAR_ASC_KEY_ID", result.stderr)
                self.assertNotIn("unexpected", result.stderr)
                self.assertNotIn("==>", result.stdout)

    def test_validate_with_a_missing_private_key_file_stops_before_any_tool_runs(self):
        result = self._run("--validate", env={
            "SHAAR_ASC_KEY_ID": "ABCDE12345",
            "SHAAR_ASC_ISSUER_ID": "00000000-0000-0000-0000-000000000000",
            "SHAAR_ASC_PRIVATE_KEYS_DIR": str(self.tools),
        })

        self.assertEqual(result.returncode, 1)
        self.assertIn("SHAAR_ASC_PRIVATE_KEYS_DIR", result.stderr)
        self.assertNotIn("unexpected", result.stderr)

    def test_diagnostic_run_without_identities_stops_before_build(self):
        result = self._run("--diagnostic-no-profile", "--diagnostic-shell-bundle")

        self.assertEqual(result.returncode, 1)
        self.assertIn("signing identity not found", result.stderr)
        self.assertIn("without a provisioning profile", result.stderr)
        self.assertNotIn("Building the App Store bundle", result.stdout)

    def test_validation_and_upload_run_only_when_requested(self):
        source = SCRIPT.read_text()
        self.assertIn("if $validate; then\n  echo '==> Validating the package with Apple'", source)
        self.assertIn("if $upload; then\n  echo '==> Uploading the package to App Store Connect'", source)
        self.assertEqual(source.count("xcrun altool"), 2)

    def test_signing_is_sandboxed_hardened_and_uses_app_store_identities(self):
        source = SCRIPT.read_text()

        self.assertIn(
            'sign() { codesign --force --options runtime --timestamp --sign "$sign_identity" "$@"; }',
            source,
        )
        self.assertIn("3rd Party Mac Developer Application: Arcusis LTD (F9Z784RA6D)", source)
        self.assertIn(
            'productbuild --component "$app" /Applications --sign "$installer_identity" "$pkg"', source
        )
        self.assertIn('cp "$provision_profile" "$app/Contents/embedded.provisionprofile"', source)
        self.assertIn("grep -Eq 'flags=0x[0-9a-f]+\\([^)]*runtime'", source)
        self.assertIn("((unsigned == 0)) ||", source)
        self.assertIn('export SHAAR_DISTRIBUTION=appstore', source)
        self.assertNotIn("Sparkle", source.replace("Sparkle keys", ""))

    def test_unsupported_binaries_are_dropped_before_signing(self):
        source = SCRIPT.read_text()

        self.assertIn(
            "unsupported_binaries=(crashpad_handler chrome_crashpad_handler app_mode_loader web_app_shortcut_copier)",
            source,
        )
        self.assertLess(source.index("unsupported_binaries[@]"), source.index("sign() {"))

    def test_appstore_release_rejects_bundle_containing_shaar_cli(self):
        source = SCRIPT.read_text()
        start = source.index("# The Mac App Store build must never ship the standalone shaar CLI binary")
        end = source.index("echo '==> Checking shipped binaries for build-machine paths'")
        self.assertLess(end, source.index("sign() {"))
        guard = source[start:end]

        root = self.tools / "Shaar.app"
        macos = root / "Contents/MacOS"
        macos.mkdir(parents=True)
        app_binary = macos / "ArcusisBrowser"
        app_binary.write_text("stub app")

        def run_guard():
            return subprocess.run(
                ["bash", "-c", "set -euo pipefail\napp=$1\n" + guard, "check-no-shaar", str(root)],
                capture_output=True,
                text=True,
            )

        clean = run_guard()
        self.assertEqual(clean.returncode, 0, clean.stderr)

        cases = (
            ("Contents/MacOS/shaar", lambda path: path.write_text("stub cli")),
            ("Contents/MacOS/Shaar", lambda path: path.write_text("stub cli")),
            ("Contents/Resources/shaar", lambda path: path.write_text("stub cli")),
            ("Contents/Resources/Shaar", lambda path: path.write_text("stub cli")),
            ("Contents/MacOS/shaar", lambda path: path.symlink_to(self.tools / "missing-cli")),
            ("Contents/MacOS/extra-cli", lambda path: path.write_text("extra binary")),
            ("Contents/MacOS/extra-link", lambda path: path.symlink_to(app_binary)),
        )
        for relative, create in cases:
            with self.subTest(relative=relative):
                planted = root / relative
                planted.parent.mkdir(parents=True, exist_ok=True)
                create(planted)
                try:
                    rejected = run_guard()
                    self.assertNotEqual(rejected.returncode, 0)
                finally:
                    planted.unlink()

        # ArcusisBrowser itself must be a regular file, not a symlink.
        target = self.tools / "real-app"
        target.write_text("stub app")
        app_binary.unlink()
        app_binary.symlink_to(target)
        try:
            rejected = run_guard()
            self.assertNotEqual(rejected.returncode, 0)
            self.assertIn("only the regular ArcusisBrowser binary", rejected.stderr)
        finally:
            app_binary.unlink()
            app_binary.write_text("stub app")

    @unittest.skipUnless(Path("/usr/libexec/PlistBuddy").is_file(), "requires macOS PlistBuddy")
    def test_appstore_metadata_declares_exempt_encryption_as_boolean(self):
        source = SCRIPT.read_text()
        start = source.index('/usr/libexec/PlistBuddy -c "Add :LSApplicationCategoryType')
        end = source.index('echo "==> Removing binaries')
        self.assertLess(end, source.index('sign --entitlements "$app_entitlements" "$app"'))
        contents = self.tools / "Shaar.app/Contents"
        contents.mkdir(parents=True)
        info = contents / "Info.plist"
        info.write_bytes(plistlib.dumps({"CFBundleShortVersionString": "0.3.2"}))

        env = os.environ | {"app": str(contents.parent), "app_category": "public.app-category.productivity",
                            "appstore_version": "1.0"}
        result = subprocess.run(["bash", "-eu", "-c", source[start:end]],
                                env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIs(plistlib.loads(info.read_bytes())["ITSAppUsesNonExemptEncryption"], False)

    def test_installer_permissions_allow_non_owner_reads_under_restrictive_umask(self):
        source = SCRIPT.read_text()
        start = source.index("echo '==> Normalizing installer payload permissions'")
        end = source.index("echo '==> Verifying code signature'")
        self.assertLess(source.index('sign --entitlements "$app_entitlements" "$app"'), start)
        self.assertLess(end, source.index('productbuild --component "$app"'))
        root = self.tools / "Shaar.app"
        resources = root / "Contents/Resources"
        resources.mkdir(parents=True)
        for path in (root, root / "Contents", resources):
            path.chmod(0o700)
        data = resources / "payload.dat"
        executable = resources / "helper"
        outside = self.tools / "outside"
        for path, mode in ((data, 0o600), (executable, 0o700), (outside, 0o600)):
            path.write_text("test data")
            path.chmod(mode)
        (resources / "outside-link").symlink_to(outside)

        command = ["bash", "-c", "set -euo pipefail\numask 077\napp=$1\n" + source[start:end],
                   "normalize-payload", str(root)]
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(stat.S_IMODE(data.stat().st_mode), 0o644)
        self.assertEqual(stat.S_IMODE(executable.stat().st_mode), 0o755)
        self.assertEqual(stat.S_IMODE(resources.stat().st_mode), 0o755)
        self.assertEqual(stat.S_IMODE(outside.stat().st_mode), 0o600)

        data.chmod(0o600)
        chmod = self.tools / "chmod"
        chmod.write_text("#!/bin/sh\nexit 0\n")
        chmod.chmod(0o755)
        env = os.environ | {"PATH": f"{self.tools}:{os.environ['PATH']}"}
        result = subprocess.run(command, env=env, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("installer payload file is not world-readable", result.stderr)

    def test_helpers_inherit_the_sandbox_and_the_app_gets_the_profile_identifiers(self):
        source = SCRIPT.read_text()
        helper = source[source.index("sign_sandboxed_helper() {"):source.index("echo '==> Signing nested code")]

        self.assertIn("Resources/Signing/AppStoreInherit.entitlements", helper)
        self.assertIn('codesign -d --entitlements - --xml "$upstream"', helper)
        self.assertIn('sign --entitlements "$entitlements" "$target"', helper)
        self.assertNotIn("app_entitlements", helper)
        self.assertIn("scripts/appstore_signing.py app-entitlements", source)

    def test_credentials_are_never_echoed(self):
        source = SCRIPT.read_text()
        for line in source.splitlines():
            if line.lstrip().startswith(("echo", "printf")):
                self.assertNotIn("$asc_key_id", line)
                self.assertNotIn("$asc_issuer_id", line)
        self.assertNotIn("set -x", source)


if __name__ == "__main__":
    unittest.main()
