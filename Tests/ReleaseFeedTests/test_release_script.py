# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "release.sh"
SIGNING = REPO / "scripts" / "release-signing.sh"
REQUIREMENT = REPO / "Resources" / "Signing" / "Published.requirement"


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
            ("--notes", notes, "--notarize", "--upload", "--isolation-receipt", notes),
            ("--notes", notes, "--notarize", "--upload", "--isolation-receipt", notes, "--real-window-run", "7",
             "--allow-unsigned-update"),
            ("--notes", notes, "--real-window-run"),
            ("--notes", notes, "--real-window-run", "latest"),
            ("--notes", notes, "--real-window-run", "7", "--real-window-run", "7"),
            ("--check-only",),
            ("--check-only", "--check-only", "--real-window-run", "7"),
            ("--notes", notes, "--real-window-run", "7", "--check-only"),
        )
        for args in cases:
            with self.subTest(args=args):
                result = self._run(*args)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertNotIn("unexpected", result.stderr)

    def test_help_names_every_option(self):
        result = self._run("--help")

        self.assertEqual(result.returncode, 0, result.stderr)
        for option in re.findall(r"^    (--[a-z-]+)\)$", SCRIPT.read_text(), re.MULTILINE):
            if option != "--help":
                self.assertIn(f"\n  {option} ", result.stdout)

    def test_check_only_asks_github_and_does_nothing_else(self):
        result = self._run("--real-window-run", "7", "--check-only")

        self.assertEqual(result.returncode, 1)
        self.assertIn("the real-window tests do not allow this release", result.stderr)
        self.assertEqual(re.findall(r"unexpected \S+/(\w+)", result.stderr), ["gh"])
        self.assertNotIn("Building", result.stdout)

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
        self.assertIn(
            "grep -Eq '^CodeDirectory .*\\bflags=0x[0-9a-f]+\\([^)]*\\bruntime\\b[^)]*\\)'",
            signing,
        )
        self.assertIn("((unsigned == 0))", signing)

    def test_only_ad_hoc_proof_bundles_turn_off_library_validation(self):
        signing = SIGNING.read_text()
        helper = signing[signing.index("allow_adhoc_libraries() {"):signing.index("loads_cdm() {")]

        self.assertIn("[[ $sign_identity == - ]] || return 0", helper)
        self.assertIn("com.apple.security.cs.disable-library-validation", helper)
        self.assertNotIn("disable-library-validation", SCRIPT.read_text())

    def test_the_signed_app_is_compared_with_the_published_release_before_anything_is_sent(self):
        source = SCRIPT.read_text()
        check = source.index('assert_replaces_release "$app" "$published_requirement" || {')

        self.assertLess(source.index('sign --entitlements "$app_entitlements" "$app"'), check)
        self.assertLess(check, source.index("  notarize_and_staple "))
        self.assertLess(check, source.index("gh release create"))
        self.assertIn(f"published_requirement={REQUIREMENT.relative_to(REPO)}\n", source)

    def test_upload_checks_the_isolation_receipt_before_building(self):
        source = SCRIPT.read_text()
        check = 'scripts/shipping_isolation.py check --receipt "$isolation_receipt"'

        self.assertIn(check, source)
        self.assertLess(source.index(check), source.index("echo '==> Building engine bundle"))
        self.assertIn('if $upload && [[ -z "$isolation_receipt" ]]; then', source)

    def test_upload_needs_a_real_window_run_that_is_checked_before_building_and_signing(self):
        source = SCRIPT.read_text()
        checked = source.rindex("  check_real_window_run\n")
        compared = source.index("release_gate.py compare")

        self.assertIn('if $upload && [[ -z "$real_window_run" ]]; then', source)
        self.assertLess(checked, source.index('rm -rf "$out"'))
        self.assertLess(checked, source.index("echo '==> Building engine bundle"))
        self.assertLess(source.index('mv build/Shaar.app "$app"'), compared)
        self.assertLess(compared, source.index("echo '==> Signing nested code"))

    def test_the_known_failures_are_shown_before_the_draft_is_created(self):
        source = SCRIPT.read_text()
        self.assertIn('release_gate.py summary --result "$real_window_result"\n  echo "==> Creating draft release', source)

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

    def test_loads_cdm_matches_shaar_and_legacy_utility_helpers(self):
        for name in (
            "Shaar Helper.app",
            "Shaar Helper (Aperitif).app",
            "Chromium Helper.app",
            "Chromium Helper (Aperitif).app",
        ):
            with self.subTest(helper=name):
                result = subprocess.run(
                    ["bash", "-c", f'source "{SIGNING}"; loads_cdm "$1"', "_", name],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual(result.returncode, 0)
        for name in (
            "Shaar Helper (GPU).app",
            "Shaar Helper (Renderer).app",
            "Shaar Helper (Alerts).app",
            "Chromium Helper (Renderer).app",
        ):
            with self.subTest(non_cdm_helper=name):
                result = subprocess.run(
                    ["bash", "-c", f'source "{SIGNING}"; loads_cdm "$1"', "_", name],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertNotEqual(result.returncode, 0)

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

            # Bundles without Contents/MacOS/shaar skip CLI signing.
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

            # The isolation proof signs the verification app ad hoc. A Developer ID never signs it.
            info_plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.arcusis.browser.verification"}))
            for signing, accepted in ((adhoc_script, True), (script, False)):
                log.unlink()
                proof = subprocess.run(
                    ["bash", "-c", signing, "sign-nested-proof", str(entitlements_dir), str(upstream), str(app)],
                    cwd=REPO,
                    env=env,
                    capture_output=True,
                    text=True,
                )
                with self.subTest(verification_accepted=accepted):
                    self.assertEqual(proof.returncode == 0, accepted, proof.stderr)
                    signed = f"--identifier com.arcusis.browser.verification.cli {cli}" in log.read_text()
                    self.assertEqual(signed, accepted)

            # Disallowed CFBundleIdentifier or symlinked Info.plist must be rejected before CLI signing.
            info_plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.evil.browser"}))
            bad_id_sign = subprocess.run(
                ["bash", "-c", script, "sign-nested-bad-id", str(entitlements_dir), str(upstream), str(app)],
                cwd=REPO,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(bad_id_sign.returncode, 0)
            self.assertIn("CFBundleIdentifier", bad_id_sign.stderr)

            outside_plist = root / "outside-info.plist"
            outside_plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.arcusis.browser"}))
            info_plist.unlink()
            info_plist.symlink_to(outside_plist)
            symlink_plist_sign = subprocess.run(
                ["bash", "-c", script, "sign-nested-link-plist", str(entitlements_dir), str(upstream), str(app)],
                cwd=REPO,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(symlink_plist_sign.returncode, 0)
            self.assertIn("CFBundleIdentifier", symlink_plist_sign.stderr)
            info_plist.unlink()
            info_plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.arcusis.browser"}))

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

    def test_release_contains_the_tool_exactly_when_the_setting_says_so(self):
        source = SCRIPT.read_text()
        check = 'check_bundled_tool "$app" "$SHAAR_BUNDLE_TOOL"'
        self.assertLess(source.index('mv build/Shaar.app "$app"'), source.index(check))
        self.assertLess(source.index(check), source.index('sign_release_nested_code "$app"'))

        with tempfile.TemporaryDirectory(prefix="bundled-tool-") as temp:
            app = Path(temp) / "Shaar.app"
            tool = app / "Contents/MacOS/shaar"
            tool.parent.mkdir(parents=True)

            def passes(expected):
                return subprocess.run(
                    ["bash", "-c", 'source "$1"; check_bundled_tool "$2" "$3"', "check", str(SIGNING), str(app), expected],
                    capture_output=True,
                ).returncode == 0

            self.assertEqual((passes("true"), passes("false")), (False, True))
            tool.write_text("tool")
            self.assertEqual((passes("true"), passes("false")), (True, False))
            tool.unlink()
            tool.symlink_to("missing")
            self.assertEqual((passes("true"), passes("false")), (False, False))

    def test_a_helper_may_not_carry_a_right_that_needs_a_profile(self):
        allowed = ["com.apple.security.cs.allow-jit", "com.apple.security.app-sandbox"]
        refused = ["com.apple.security.application-groups", "keychain-access-groups",
                   "com.apple.developer.team-identifier"]
        with tempfile.TemporaryDirectory(prefix="helper-rights-") as temp:
            codesign = Path(temp) / "codesign"
            codesign.write_text("#!/bin/bash\n[[ $TEST_RIGHTS != unreadable ]] || exit 1\nprintf '%s' \"$TEST_RIGHTS\"\n")
            codesign.chmod(0o755)

            def rights(entitlements):
                return subprocess.run(
                    ["bash", "-c", "set -euo pipefail; source scripts/release-signing.sh; rights_that_need_a_profile helper"],
                    cwd=REPO, capture_output=True, text=True,
                    env=os.environ | {"PATH": f"{temp}:{os.environ['PATH']}", "TEST_RIGHTS": entitlements})

            xml = plistlib.dumps(dict.fromkeys(allowed + refused, True)).decode()
            self.assertEqual(sorted(rights(xml).stdout.split()), sorted(refused))
            for fine in (plistlib.dumps(dict.fromkeys(allowed, True)).decode(), ""):
                self.assertEqual((rights(fine).returncode, rights(fine).stdout), (0, ""))
            self.assertNotEqual(rights("unreadable").returncode, 0)

    def test_assert_release_signed_enforces_cli_identifier_zero_entitlements_and_regular_file(self):
        with tempfile.TemporaryDirectory(prefix="assert-release-signed-cli-") as temp:
            root = Path(temp)
            stub_bin = root / "bin"
            stub_bin.mkdir()
            verify_log = root / "verify.log"
            app = root / "Shaar.app"
            nested_dylib = app / "Contents/Frameworks/libnested.dylib"
            nested_dylib.parent.mkdir(parents=True)
            nested_dylib.write_text("stub dylib")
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
                "  printf '%s\\n' \"$*\" >> \"$TEST_VERIFY_LOG\"\n"
                "  target=\"${@: -1}\"\n"
                "  if [[ $target == */Contents/MacOS/shaar ]]; then\n"
                "    exit \"${TEST_CLI_VERIFY_STATUS:-0}\"\n"
                "  fi\n"
                "  if [[ $target == */libnested.dylib ]]; then\n"
                "    exit \"${TEST_NESTED_VERIFY_STATUS:-0}\"\n"
                "  fi\n"
                "  exit \"${TEST_APP_VERIFY_STATUS:-0}\"\n"
                "fi\n"
                "if [[ $1 == -dvv ]]; then\n"
                "  target=$2\n"
                "  if [[ $target == */Contents/MacOS/shaar ]]; then\n"
                "    if [[ -n ${TEST_CLI_RAW_DVV:-} ]]; then\n"
                "      printf '%s\\n' \"$TEST_CLI_RAW_DVV\"\n"
                "      exit 0\n"
                "    fi\n"
                "    printf 'Identifier=%s\\n' \"$TEST_CLI_ID\"\n"
                "    printf 'Format=%s\\n' \"$TEST_CLI_FORMAT\"\n"
                "  elif [[ $target == */libnested.dylib ]]; then\n"
                "    printf 'Identifier=com.arcusis.browser.nested\\n'\n"
                "    printf 'Format=Mach-O thin (arm64)\\n'\n"
                "  else\n"
                "    printf 'Identifier=%s\\n' \"$TEST_APP_ID\"\n"
                "    printf 'Format=app bundle with Mach-O thin (arm64)\\n'\n"
                "  fi\n"
                "  printf '%s\\n' \"$TEST_IDENTITY_LINE\"\n"
                "  if [[ -n ${TEST_EXTRA_LINES:-} ]]; then\n"
                "    printf '%s\\n' \"$TEST_EXTRA_LINES\"\n"
                "  fi\n"
                "  if [[ -n ${TEST_TIMESTAMP_LINE:-} ]]; then\n"
                "    printf '%s\\n' \"$TEST_TIMESTAMP_LINE\"\n"
                "  fi\n"
                "  printf '%s\\n' \"$TEST_CODEDIR_LINE\"\n"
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
                plist_id=None,
                cli_id=None,
                entitlements="",
                timestamp=None,
                cli_verify_status=0,
                nested_verify_status=0,
                app_verify_status=0,
                cli_format="Mach-O thin (arm64)",
                codedir_line="CodeDirectory v=20500 size=248 flags=0x10000(runtime) hashes=2+2",
                extra_lines="",
                cli_raw_dvv="",
                write_plist=True,
            ):
                verify_log.unlink(missing_ok=True)
                if write_plist:
                    plist_value = app_id if plist_id is None else plist_id
                    if info_plist.is_symlink():
                        info_plist.unlink()
                    info_plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": plist_value}))
                identity_line = "Signature=adhoc" if team == "-" else f"TeamIdentifier={team}"
                if cli_id is None:
                    cli_id = f"{app_id}.cli"
                if timestamp is None:
                    timestamp = "" if team == "-" else "Timestamp=Dec 19, 2026 at 12:00:00 PM"
                env = os.environ | {
                    "PATH": f"{stub_bin}:{os.environ['PATH']}",
                    "PYTHON": sys.executable,
                    "TEST_VERIFY_LOG": str(verify_log),
                    "TEST_APP_ID": app_id,
                    "TEST_CLI_ID": cli_id,
                    "TEST_CLI_FORMAT": cli_format,
                    "TEST_IDENTITY_LINE": identity_line,
                    "TEST_CLI_ENTITLEMENTS": entitlements,
                    "TEST_TIMESTAMP_LINE": timestamp,
                    "TEST_CLI_VERIFY_STATUS": str(cli_verify_status),
                    "TEST_NESTED_VERIFY_STATUS": str(nested_verify_status),
                    "TEST_APP_VERIFY_STATUS": str(app_verify_status),
                    "TEST_CODEDIR_LINE": codedir_line,
                    "TEST_EXTRA_LINES": extra_lines,
                    "TEST_CLI_RAW_DVV": cli_raw_dvv,
                }
                return subprocess.run(
                    ["bash", "-c", run_check, "assert-signed", str(app), team],
                    cwd=REPO, env=env, capture_output=True, text=True,
                )

            expected_req = (
                "=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] "
                "and certificate leaf[field.1.2.840.113635.100.6.1.13] "
                'and certificate leaf[subject.OU] = "F9Z784RA6D"'
            )
            ok = invoke("F9Z784RA6D")
            self.assertEqual(ok.returncode, 0, ok.stderr)
            logged = verify_log.read_text().splitlines()
            self.assertIn(f"--verify --strict -R {expected_req} {app}", logged)
            self.assertIn(f"--verify --strict -R {expected_req} {nested_dylib}", logged)
            self.assertIn(f"--verify --strict -R {expected_req} {cli}", logged)

            self.assertEqual(invoke("-").returncode, 0)
            self.assertEqual(invoke("F9Z784RA6D", app_id="com.arcusis.browser.engine-preview").returncode, 0)
            # The verification app carries the tool too. It never ships, so only its ad hoc signature counts.
            proof = invoke("-", app_id="com.arcusis.browser.verification")
            self.assertEqual(proof.returncode, 0, proof.stderr)
            self.assertNotEqual(invoke("F9Z784RA6D", app_id="com.arcusis.browser.verification").returncode, 0)

            missing_timestamp = invoke("F9Z784RA6D", timestamp="")
            self.assertNotEqual(missing_timestamp.returncode, 0)
            self.assertIn("secure timestamp", missing_timestamp.stderr)

            whitespace_timestamp = invoke("F9Z784RA6D", timestamp="Timestamp=   ")
            self.assertNotEqual(whitespace_timestamp.returncode, 0)
            self.assertIn("secure timestamp", whitespace_timestamp.stderr)

            failed_strict_verify = invoke("F9Z784RA6D", cli_verify_status=1)
            self.assertNotEqual(failed_strict_verify.returncode, 0)
            self.assertIn("codesign --verify --strict", failed_strict_verify.stderr)

            # Ad-hoc or non-Developer-ID nested binary must fail -R verification.
            failed_nested_req = invoke("F9Z784RA6D", nested_verify_status=1)
            self.assertNotEqual(failed_nested_req.returncode, 0)
            self.assertIn("Developer ID requirement", failed_nested_req.stderr)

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

            # Info.plist mismatch against the signed .app Identifier must be rejected.
            app_id_mismatch = invoke(
                "F9Z784RA6D",
                app_id="com.arcusis.browser",
                plist_id="com.arcusis.browser.engine-preview",
                cli_id="com.arcusis.browser.engine-preview.cli",
            )
            self.assertNotEqual(app_id_mismatch.returncode, 0)
            self.assertIn("Shaar.app lacks Identifier=com.arcusis.browser.engine-preview", app_id_mismatch.stderr)

            # Disallowed, non-string, newline-injected, and symlinked Info.plist values must fail.
            for bad_plist_id in (
                "com.evil.browser",
                "com.arcusis.browser.verification",
                "com.arcusis.browser\nTeamIdentifier=F9Z784RA6D",
                ["com.arcusis.browser"],
                12345,
            ):
                with self.subTest(bad_plist_id=bad_plist_id):
                    rejected = invoke("F9Z784RA6D", plist_id=bad_plist_id)
                    self.assertNotEqual(rejected.returncode, 0)
                    self.assertIn("CFBundleIdentifier", rejected.stderr)

            outside_plist = root / "outside-info.plist"
            outside_plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.arcusis.browser"}))
            info_plist.unlink()
            info_plist.symlink_to(outside_plist)
            symlink_plist = invoke("F9Z784RA6D", write_plist=False)
            self.assertNotEqual(symlink_plist.returncode, 0)
            self.assertIn("CFBundleIdentifier", symlink_plist.stderr)
            info_plist.unlink()

            # Newline-injection & ad-hoc bypasses in codesign -dvv must be rejected even if -R passes.
            injected_adhoc_dvv = "\n".join(
                [
                    "Identifier=evil",
                    "TeamIdentifier=F9Z784RA6D",
                    "Timestamp=Dec 19, 2026 at 12:00:00 PM",
                    "CodeDirectory v=20500 size=248 flags=0x10000(runtime) hashes=2+2",
                    "Identifier=com.arcusis.browser.cli",
                    "Format=Mach-O thin (arm64)",
                    "CodeDirectory v=20400 size=248 flags=0x2(adhoc) hashes=2+2",
                    "Signature=adhoc",
                    "TeamIdentifier=not set",
                ]
            )
            self.assertNotEqual(invoke("F9Z784RA6D", cli_raw_dvv=injected_adhoc_dvv).returncode, 0)

            # Explicit Signature=adhoc must be rejected when team != - even without duplicate keys.
            self.assertNotEqual(invoke("F9Z784RA6D", extra_lines="Signature=adhoc").returncode, 0)

            # Duplicate Identifier= or TeamIdentifier= lines must be rejected.
            self.assertNotEqual(
                invoke("F9Z784RA6D", extra_lines="Identifier=com.evil.spoof").returncode, 0
            )
            self.assertNotEqual(
                invoke("F9Z784RA6D", extra_lines="TeamIdentifier=not set").returncode, 0
            )

            # Unanchored flags or non-word-boundary runtime flag must be rejected.
            self.assertNotEqual(
                invoke(
                    "F9Z784RA6D",
                    codedir_line="Executable=/tmp/flags=0x10000(runtime)",
                ).returncode,
                0,
            )
            self.assertNotEqual(
                invoke(
                    "F9Z784RA6D",
                    codedir_line="CodeDirectory v=20500 size=248 flags=0x10000(notruntime) hashes=2+2",
                ).returncode,
                0,
            )

            # Non-Mach-O CLI format must be rejected.
            self.assertNotEqual(invoke("F9Z784RA6D", cli_format="generic").returncode, 0)

            entitled = invoke("F9Z784RA6D", entitlements="<plist><dict/></plist>")
            self.assertNotEqual(entitled.returncode, 0)
            self.assertIn("zero entitlements", entitled.stderr)

            # Verification bundles without Contents/MacOS/shaar keep passing ad-hoc checks.
            cli.unlink()
            verification = invoke("-", app_id="com.arcusis.browser.verification")
            self.assertEqual(verification.returncode, 0, verification.stderr)

            cli.symlink_to(root / "outside-cli")
            symlinked = invoke("F9Z784RA6D")
            self.assertNotEqual(symlinked.returncode, 0)
            self.assertIn("not a regular file", symlinked.stderr)

    def test_missing_signing_identity_stops_before_build(self):
        result = self._run("--notes", str(self.notes))

        self.assertEqual(result.returncode, 1)
        self.assertIn("signing identity not found", result.stderr)
        self.assertNotIn("Building engine bundle", result.stdout)


class PublishedRequirementTests(unittest.TestCase):
    """macOS keeps permissions only for an app that meets the requirement of the published one."""

    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="published-requirement-tests-")
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.app = self.directory / "Shaar.app"
        executable = self.app / "Contents" / "MacOS" / "Shaar"
        executable.parent.mkdir(parents=True)
        shutil.copy("/usr/bin/true", executable)
        with (self.app / "Contents" / "Info.plist").open("wb") as file:
            plistlib.dump({"CFBundleIdentifier": "com.arcusis.browser", "CFBundleExecutable": "Shaar"}, file)
        subprocess.run(["codesign", "--force", "--sign", "-", self.app], check=True, capture_output=True)

    def replaces_release(self, requirement):
        return subprocess.run(
            ["bash", "-c", f'set -euo pipefail; source "{SIGNING}"; assert_replaces_release "$1" "$2"', "_",
             self.app, requirement],
            capture_output=True, text=True, check=False,
        )

    def test_an_ad_hoc_app_does_not_replace_the_release(self):
        result = self.replaces_release(REQUIREMENT)

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("failed to satisfy specified code requirement", result.stderr)

    def test_an_app_that_meets_the_requirement_replaces_the_release(self):
        requirement = self.directory / "identifier.requirement"
        requirement.write_text('identifier "com.arcusis.browser"\n')

        result = self.replaces_release(requirement)

        self.assertEqual(result.returncode, 0, result.stderr)

    def test_a_missing_requirement_is_not_a_pass(self):
        self.assertNotEqual(self.replaces_release(self.directory / "missing").returncode, 0)

    def test_the_recorded_requirement_names_the_app_its_certificate_type_and_team(self):
        recorded = REQUIREMENT.read_text()

        for part in ('identifier "com.arcusis.browser"', "anchor apple generic",
                     "certificate leaf[field.1.2.840.113635.100.6.1.13]",
                     "certificate leaf[subject.OU] = F9Z784RA6D"):
            self.assertIn(part, recorded)


if __name__ == "__main__":
    unittest.main()
