# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import os
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "release.sh"
SIGNING = REPO / "scripts" / "release-signing.sh"


class ReleaseScriptOptionTests(unittest.TestCase):
    """Unsafe or malformed release requests stop before signing, building or uploading."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="release-script-tests-")
        self.tools = Path(self.temp.name)
        self.notes = self.tools / "notes.html"
        self.notes.write_text("<li>Notes</li>\n")
        for name in ("security", "codesign", "swift", "gh", "xcrun", "curl", "hdiutil"):
            tool = self.tools / name
            tool.write_text("#!/bin/bash\necho \"unexpected $0\" >&2\nexit 97\n")
            tool.chmod(0o755)

    def tearDown(self):
        self.temp.cleanup()

    def _run(self, *args, python=sys.executable, env=None):
        environment = os.environ | {"PATH": f"{self.tools}:{os.environ['PATH']}", "PYTHON": python}
        environment.pop("SHAAR_MOCK_KEYCHAIN", None)
        if env:
            environment.update(env)
        return subprocess.run(
            ["bash", str(SCRIPT), *args], cwd=REPO, env=environment, capture_output=True, text=True
        )

    def test_invalid_or_unsafe_options_fail_before_any_tool_runs(self):
        notes = str(self.notes)
        cases = (
            (),
            ("--notes",),
            ("--unknown", "--notes", notes),
            ("--notes", notes, "--notes", notes),
            ("--notes", notes, "--notarize", "--notarize"),
            ("--notes", notes, "--upload"),
            ("--notes", notes, "--notarize", "--upload"),
            ("--notes", notes, "--notarize", "--upload", "--isolation-receipt"),
            ("--notes", notes, "--isolation-receipt", notes, "--isolation-receipt", notes),
            ("--notes", notes, "--notarize", "--upload", "--isolation-receipt", notes,
             "--allow-unsigned-update"),
        )
        for args in cases:
            with self.subTest(args=args):
                result = self._run(*args)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertNotIn("unexpected", result.stderr)

    def test_missing_notes_file_fails_before_any_tool_runs(self):
        result = self._run("--notes", str(self.tools / "missing.html"))

        self.assertEqual(result.returncode, 1)
        self.assertIn("release notes file is missing", result.stderr)
        self.assertNotIn("unexpected", result.stderr)

    def test_missing_release_python_stops_before_any_tool_runs(self):
        result = self._run("--notes", str(self.notes), python=str(self.tools / "missing-python"))

        self.assertEqual(result.returncode, 1)
        self.assertIn("release-requirements.txt", result.stderr)
        self.assertNotIn("unexpected", result.stderr)

    def test_mock_keychain_is_refused_before_any_tool_runs(self):
        result = self._run("--notes", str(self.notes), env={"SHAAR_MOCK_KEYCHAIN": "1"})

        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("SHAAR_MOCK_KEYCHAIN", result.stderr)
        self.assertIn("login keychain", result.stderr)
        self.assertNotIn("unexpected", result.stderr)
        self.assertNotIn("Building", result.stdout)

    def test_app_store_distribution_is_refused_before_any_tool_runs(self):
        result = self._run("--notes", str(self.notes), env={"SHAAR_DISTRIBUTION": "appstore"})

        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("SHAAR_DISTRIBUTION", result.stderr)
        self.assertNotIn("unexpected", result.stderr)
        self.assertNotIn("Building", result.stdout)

    def test_built_release_plist_guard_precedes_signing(self):
        source = SCRIPT.read_text()
        guard = 'grep -q \'<key>ShaarUseMockKeychain</key>\' "$app/Contents/Info.plist"'
        self.assertIn(guard, source)
        self.assertLess(source.index(guard), source.index('sign_release_nested_code "$app"'))

    def test_every_release_signing_path_enables_and_verifies_hardened_runtime(self):
        source = SCRIPT.read_text()
        signing = SIGNING.read_text()

        self.assertIn(
            'codesign --force --options runtime --timestamp --sign "$sign_identity" "$@"', signing
        )
        self.assertIn(
            "echo '==> Signing nested code inside out (Developer ID + hardened runtime)'", source
        )
        self.assertIn(
            'echo "==> Asserting team $team_id and hardened runtime on all bundled code"', source
        )
        self.assertIn('assert_release_signed "$app" "$team_id" ||', source)
        self.assertIn("grep -Eq 'flags=0x[0-9a-f]+\\([^)]*runtime'", signing)
        self.assertIn("((unsigned == 0))", signing)

    def test_only_ad_hoc_proof_bundles_turn_off_library_validation(self):
        signing = SIGNING.read_text()
        helper = signing[signing.index("allow_adhoc_libraries() {"):signing.index("loads_cdm() {")]

        self.assertIn("[[ $sign_identity == - ]] || return 0", helper)
        self.assertIn("com.apple.security.cs.disable-library-validation", helper)
        self.assertNotIn("disable-library-validation", SCRIPT.read_text())

    def test_upload_checks_the_isolation_receipt_before_building(self):
        source = SCRIPT.read_text()
        check = 'scripts/shipping_isolation.py check --receipt "$isolation_receipt"'

        self.assertIn(check, source)
        self.assertLess(source.index(check), source.index("echo '==> Building engine bundle"))
        self.assertIn('if $upload && [[ -z "$isolation_receipt" ]]; then', source)

    def test_nested_helpers_keep_only_their_upstream_entitlements(self):
        source = SIGNING.read_text()
        helper_signing = source[
            source.index("sign_like_upstream() {") :
            source.index("sign_release_nested_code() {")
        ]

        self.assertIn(
            'codesign -d --entitlements - --xml "$upstream" > "$entitlements"',
            helper_signing,
        )
        self.assertIn('sign --entitlements "$entitlements" "$target"', helper_signing)
        self.assertIn('if [[ -s "$entitlements" ]]', helper_signing)
        self.assertIn('sign "$target"', helper_signing)
        self.assertNotIn("app_entitlements", helper_signing)

    def test_sign_release_nested_code_signs_bundled_cli_without_entitlements(self):
        with tempfile.TemporaryDirectory(prefix="release-signing-cli-") as temp:
            root = Path(temp)
            log = root / "codesign.log"
            stub_bin = root / "bin"
            stub_bin.mkdir()
            codesign = stub_bin / "codesign"
            codesign.write_text(
                "#!/bin/bash\n"
                "set -euo pipefail\n"
                "if [[ ${1:-} == -d ]]; then exit 0; fi\n"
                "printf '%s\\n' \"$*\" >> \"$SIGN_TEST_LOG\"\n"
            )
            codesign.chmod(0o755)

            app = root / "Shaar.app"
            engine = app / "Contents/Frameworks/Chromium Framework.framework"
            (engine / "Versions/Current/Libraries").mkdir(parents=True)
            (engine / "Versions/Current/Libraries/libengine.dylib").write_text("dylib")
            (engine / "Versions/Current/Helpers/Chromium Helper.app").mkdir(parents=True)
            upstream = root / "upstream"
            (upstream / "Versions/Current/Helpers/Chromium Helper.app").mkdir(parents=True)
            sparkle = app / "Contents/Frameworks/Sparkle.framework/Versions/B"
            (sparkle / "XPCServices/Installer.xpc").mkdir(parents=True)
            (sparkle / "XPCServices/Downloader.xpc").mkdir(parents=True)
            (sparkle / "Updater.app").mkdir(parents=True)
            (sparkle / "Autoupdate").write_text("autoupdate")
            cli = app / "Contents/MacOS/shaar"
            cli.parent.mkdir(parents=True)
            cli.write_text("stub cli")
            info_plist = app / "Contents/Info.plist"
            info_plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.arcusis.browser"}))
            entitlements_dir = root / "entitlements"
            entitlements_dir.mkdir()

            script = (
                "set -euo pipefail\n"
                "source scripts/engine-signing.sh\n"
                "source scripts/release-signing.sh\n"
                "sign_identity=TEST_DEVELOPER_ID\n"
                "widevine=false\n"
                "entitlements_dir=$1\n"
                "upstream_engine=$2\n"
                "sign_release_nested_code \"$3\"\n"
            )
            env = os.environ | {
                "PATH": f"{stub_bin}:{os.environ['PATH']}",
                "SIGN_TEST_LOG": str(log),
            }

            result = subprocess.run(
                ["bash", "-c", script, "sign-nested", str(entitlements_dir), str(upstream), str(app)],
                cwd=REPO,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            lines = log.read_text().splitlines()
            expected_cli_line = (
                "--force --options runtime --timestamp --sign TEST_DEVELOPER_ID "
                f"--identifier com.arcusis.browser.cli {cli}"
            )
            self.assertIn(expected_cli_line, lines)
            cli_lines = [line for line in lines if str(cli) in line]
            self.assertEqual(cli_lines, [expected_cli_line])
            self.assertNotIn("--entitlements", cli_lines[0])
            self.assertNotIn("--preserve-metadata", cli_lines[0])

            # Preview bundles derive the preview CLI signing identifier from CFBundleIdentifier.
            info_plist.write_bytes(
                plistlib.dumps({"CFBundleIdentifier": "com.arcusis.browser.engine-preview"})
            )
            log.unlink()
            preview_result = subprocess.run(
                ["bash", "-c", script, "sign-nested-preview", str(entitlements_dir), str(upstream), str(app)],
                cwd=REPO,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(preview_result.returncode, 0, preview_result.stderr)
            preview_cli_line = (
                "--force --options runtime --timestamp --sign TEST_DEVELOPER_ID "
                f"--identifier com.arcusis.browser.engine-preview.cli {cli}"
            )
            preview_lines = log.read_text().splitlines()
            self.assertIn(preview_cli_line, preview_lines)
            self.assertEqual([line for line in preview_lines if str(cli) in line], [preview_cli_line])
            info_plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.arcusis.browser"}))

            # Bundles without Contents/MacOS/shaar (such as the verification harness) skip CLI signing.
            cli.unlink()
            log.unlink()
            without_cli = subprocess.run(
                ["bash", "-c", script, "sign-nested", str(entitlements_dir), str(upstream), str(app)],
                cwd=REPO,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(without_cli.returncode, 0, without_cli.stderr)
            self.assertNotIn("com.arcusis.browser.cli", log.read_text())
            self.assertNotIn("/shaar", log.read_text())

            # Ad-hoc proof mode (sign_identity=-) signs shaar with runtime, --timestamp=none,
            # explicit identifier, and zero entitlements.
            cli.write_text("stub cli")
            log.unlink()
            adhoc_script = script.replace("sign_identity=TEST_DEVELOPER_ID", "sign_identity=-")
            adhoc = subprocess.run(
                ["bash", "-c", adhoc_script, "sign-nested-adhoc", str(entitlements_dir), str(upstream), str(app)],
                cwd=REPO,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(adhoc.returncode, 0, adhoc.stderr)
            adhoc_cli_line = (
                "--force --options runtime --timestamp=none --sign - "
                f"--identifier com.arcusis.browser.cli {cli}"
            )
            adhoc_lines = log.read_text().splitlines()
            self.assertIn(adhoc_cli_line, adhoc_lines)
            adhoc_cli_matches = [line for line in adhoc_lines if str(cli) in line]
            self.assertEqual(adhoc_cli_matches, [adhoc_cli_line])
            self.assertNotIn("--entitlements", adhoc_cli_matches[0])

            # A symlink at Contents/MacOS/shaar must be rejected rather than followed or skipped.
            cli.unlink()
            cli.symlink_to(root / "outside-cli")
            symlinked = subprocess.run(
                ["bash", "-c", script, "sign-nested-link", str(entitlements_dir), str(upstream), str(app)],
                cwd=REPO,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(symlinked.returncode, 0)
            self.assertIn("must be a regular file", symlinked.stderr)

    def test_release_requires_regular_shaar_cli_before_signing(self):
        source = SCRIPT.read_text()
        guard = 'if [[ ! -f "$app/Contents/MacOS/shaar" || -L "$app/Contents/MacOS/shaar" ]]; then'
        self.assertIn(guard, source)
        self.assertLess(source.index('mv build/Shaar.app "$app"'), source.index(guard))
        self.assertLess(source.index(guard), source.index('sign_release_nested_code "$app"'))

    def test_assert_release_signed_enforces_cli_identifier_zero_entitlements_and_regular_file(self):
        with tempfile.TemporaryDirectory(prefix="assert-release-signed-cli-") as temp:
            root = Path(temp)
            stub_bin = root / "bin"
            stub_bin.mkdir()
            app = root / "Shaar.app"
            cli = app / "Contents/MacOS/shaar"
            cli.parent.mkdir(parents=True)
            cli.write_text("stub cli")
            info_plist = app / "Contents/Info.plist"
            info_plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.arcusis.browser"}))

            codesign = stub_bin / "codesign"
            codesign.write_text(
                "#!/bin/bash\n"
                "set -euo pipefail\n"
                "if [[ $1 == --verify && $2 == --strict ]]; then\n"
                "  exit \"${TEST_CLI_VERIFY_STATUS:-0}\"\n"
                "fi\n"
                "if [[ $1 == -dvv ]]; then\n"
                "  target=$2\n"
                "  if [[ $target == */Contents/MacOS/shaar ]]; then\n"
                "    printf 'Identifier=%s\\n' \"$TEST_CLI_ID\"\n"
                "  else\n"
                "    printf 'Identifier=%s\\n' \"$TEST_APP_ID\"\n"
                "  fi\n"
                "  printf '%s\\n' \"$TEST_IDENTITY_LINE\"\n"
                "  if [[ -n ${TEST_TIMESTAMP_LINE:-} ]]; then\n"
                "    printf '%s\\n' \"$TEST_TIMESTAMP_LINE\"\n"
                "  fi\n"
                "  printf 'CodeDirectory v=20500 size=248 flags=0x10000(runtime) hashes=2+2\\n'\n"
                "  exit 0\n"
                "fi\n"
                "if [[ $1 == -d && $2 == --entitlements ]]; then\n"
                "  if [[ -n ${TEST_CLI_ENTITLEMENTS:-} ]]; then\n"
                "    printf '%s\\n' \"$TEST_CLI_ENTITLEMENTS\"\n"
                "  fi\n"
                "  exit 0\n"
                "fi\n"
                "exit 97\n"
            )
            codesign.chmod(0o755)
            file_stub = stub_bin / "file"
            file_stub.write_text("#!/bin/bash\necho 'Mach-O 64-bit executable arm64'\n")
            file_stub.chmod(0o755)

            run_check = (
                "set -euo pipefail\n"
                "source scripts/engine-signing.sh\n"
                "source scripts/release-signing.sh\n"
                "widevine=false\n"
                "assert_release_signed \"$1\" \"$2\"\n"
            )

            def invoke(
                team,
                app_id="com.arcusis.browser",
                cli_id=None,
                entitlements="",
                timestamp=None,
                cli_verify_status=0,
            ):
                info_plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": app_id}))
                identity_line = "Signature=adhoc" if team == "-" else f"TeamIdentifier={team}"
                if cli_id is None:
                    cli_id = f"{app_id}.cli"
                if timestamp is None:
                    timestamp = "" if team == "-" else "Timestamp=Dec 19, 2026 at 12:00:00 PM"
                env = os.environ | {
                    "PATH": f"{stub_bin}:{os.environ['PATH']}",
                    "TEST_APP_ID": app_id,
                    "TEST_CLI_ID": cli_id,
                    "TEST_IDENTITY_LINE": identity_line,
                    "TEST_CLI_ENTITLEMENTS": entitlements,
                    "TEST_TIMESTAMP_LINE": timestamp,
                    "TEST_CLI_VERIFY_STATUS": str(cli_verify_status),
                }
                return subprocess.run(
                    ["bash", "-c", run_check, "assert-signed", str(app), team],
                    cwd=REPO, env=env, capture_output=True, text=True,
                )

            self.assertEqual(invoke("F9Z784RA6D").returncode, 0)
            self.assertEqual(invoke("-").returncode, 0)
            self.assertEqual(invoke("F9Z784RA6D", app_id="com.arcusis.browser.engine-preview").returncode, 0)

            missing_timestamp = invoke("F9Z784RA6D", timestamp="")
            self.assertNotEqual(missing_timestamp.returncode, 0)
            self.assertIn("secure timestamp", missing_timestamp.stderr)

            failed_strict_verify = invoke("F9Z784RA6D", cli_verify_status=1)
            self.assertNotEqual(failed_strict_verify.returncode, 0)
            self.assertIn("codesign --verify --strict", failed_strict_verify.stderr)

            wrong_id = invoke("F9Z784RA6D", cli_id="shaar-deadbeef")
            self.assertNotEqual(wrong_id.returncode, 0)
            self.assertIn("Identifier=com.arcusis.browser.cli", wrong_id.stderr)

            wrong_preview_id = invoke(
                "F9Z784RA6D",
                app_id="com.arcusis.browser.engine-preview",
                cli_id="com.arcusis.browser.cli",
            )
            self.assertNotEqual(wrong_preview_id.returncode, 0)
            self.assertIn("Identifier=com.arcusis.browser.engine-preview.cli", wrong_preview_id.stderr)

            entitled = invoke("F9Z784RA6D", entitlements="<plist><dict/></plist>")
            self.assertNotEqual(entitled.returncode, 0)
            self.assertIn("zero entitlements", entitled.stderr)

            cli.unlink()
            cli.symlink_to(root / "outside-cli")
            symlinked = invoke("F9Z784RA6D")
            self.assertNotEqual(symlinked.returncode, 0)
            self.assertIn("not a regular file", symlinked.stderr)

    def test_missing_signing_identity_stops_before_build(self):
        result = self._run("--notes", str(self.notes))

        self.assertEqual(result.returncode, 1)
        self.assertIn("signing identity not found", result.stderr)
        self.assertNotIn("Building engine bundle", result.stdout)


if __name__ == "__main__":
    unittest.main()
