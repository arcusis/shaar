# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import importlib.util
import contextlib
import io
import fcntl
import json
import os
from pathlib import Path
import plistlib
import signal
import tempfile
import threading
import unittest
import urllib.request
import uuid
from unittest.mock import Mock, patch


spec = importlib.util.spec_from_file_location('engine_fixture', Path(__file__).resolve().parents[2] / 'scripts/engine_fixture.py')
fixture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixture)


class PrivateSearchEvidenceTests(unittest.TestCase):
    def test_populated_interactive_document_is_rendered(self):
        search = dict(host='search.example', ready='interactive', textLength=101)
        self.assertTrue(fixture.private_search_has_results(search, 'search.example'))
        self.assertFalse(fixture.private_search_has_results(search, 'other.example'))
        self.assertFalse(fixture.private_search_has_results(dict(search, ready='loading'), 'search.example'))
        self.assertFalse(fixture.private_search_has_results(dict(search, textLength=100), 'search.example'))


class PageFocusEventProbeTests(unittest.TestCase):
    def test_authored_account_fixture_counts_window_focus_and_blur(self):
        source = (Path(__file__).resolve().parents[2] / 'scripts/engine_fixture.py').read_text()
        self.assertIn("window.__shaarPageFocusEvents={focus:0,blur:0}", source)
        self.assertIn("window.addEventListener('focus'", source)
        self.assertIn("window.addEventListener('blur'", source)

    def test_native_host_samples_report_focus_and_blur_counts(self):
        source = (Path(__file__).resolve().parents[2] / 'Sources/ShaarVerification/NativeHostProbe.swift').read_text()
        self.assertIn('pageFocusEventCount', source)
        self.assertIn('pageBlurEventCount', source)
        self.assertIn('window.__shaarPageFocusEvents?.focus', source)
        self.assertIn('window.__shaarPageFocusEvents?.blur', source)


class LocalExtensionInstallRunnerTests(unittest.TestCase):
    def test_hebrew_locale_is_applied_to_the_hidden_verification_app_launch(self):
        with patch.dict(os.environ, {"SHAAR_V02_PROOF_LOCALE": "he"}):
            arguments = fixture.build_engine_probe_arguments(
                "/tmp/ShaarVerification", Path("/tmp/probe"),
                "http://127.0.0.1:1234/account", "initial", include_bitwarden=False,
                onboarding_control=False, abrupt=False, saved_tab_capacity=False)
        self.assertEqual(arguments[-2:], ["-AppleLanguages", "(he)"])

    def test_local_install_mode_is_explicit_and_mutually_exclusive(self):
        options = fixture.argument_parser().parse_args(['--local-extension-install'])
        self.assertTrue(options.local_extension_install)
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            fixture.argument_parser().parse_args(['--local-extension-install', '--bitwarden'])

    def test_local_install_mode_runs_one_initial_phase_with_its_probe_flag(self):
        arguments = fixture.build_engine_probe_arguments(
            '/tmp/ShaarVerification', Path('/tmp/probe'), 'http://127.0.0.1:1234/account',
            'initial', include_bitwarden=False, onboarding_control=False, abrupt=False,
            saved_tab_capacity=False, local_extension_install=True)
        self.assertIn('--probe-local-extension-install', arguments)
        self.assertNotIn('--bitwarden', arguments)
        self.assertNotIn('--probe-expect-abrupt-recovery', arguments)

    def test_local_install_report_requires_consent_execution_hidden_and_cleanup_evidence(self):
        checks = sorted(fixture.LOCAL_EXTENSION_INSTALL_CHECKS)
        evidence = dict(phase='initial', passed=True, checks=checks)
        report = dict(phase='initial', probeMode='local-extension-install-only',
                      localExtensionInstallOnly=True, passed=True, localFixturesPassed=True,
                      error=None, checks=checks + ['clean quit closes the normal window and engine client'])
        fixture.validate_local_extension_install_report(report, evidence, 'initial', 0)
        with self.assertRaises(RuntimeError):
            fixture.validate_local_extension_install_report(
                report | dict(checks=checks), evidence, 'initial', 0)
        with self.assertRaises(RuntimeError):
            fixture.validate_local_extension_install_report(
                report, evidence | dict(checks=checks[:-1]), 'initial', 0)


class SavedTabCapacityRunnerTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix='arcusis-engine-probe-')
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.run_id = 'C766672E-AB82-4F84-8ED3-2C6D75AEB1D1'

    def main_report(self, phase, tabs=1440):
        return dict(phase=phase, passed=True, probeMode=fixture.SAVED_TAB_CAPACITY_MODE,
                    savedTabCapacityOnly=True, savedTabCapacityProbe=True,
                    externalAppConsentOnly=False, externalAppConsentProbe=False,
                    savedTabCapacityRunID=self.run_id, scope=fixture.capacity_scope(tabs),
                    localFixturesPassed=False, bitwardenStoreProbe=False,
                    bitwardenOnboardingControl=False,
                    abruptRecoveryProbe=False, error=None)

    def capacity_report(self, phase, tabs=1440):
        profile_count, space_count = {1440: (4, 12), 1000: (5, 10), 10000: (10, 100)}[tabs]
        visits = 2 * profile_count
        profiles = [str(uuid.UUID(int=index)).upper() for index in range(1, 1 + profile_count)]
        spaces = [str(uuid.UUID(int=index)).upper() for index in range(11, 11 + space_count)]
        selected_tabs = [str(uuid.UUID(int=index)).upper() for index in range(201, 201 + space_count)]
        native_ids = list(range(501, 501 + visits))
        visit_timings = [dict(spaceID=spaces[index], profileID=profiles[index % profile_count],
                              nativeTabID=native_ids[index], nativeLiveTabs=index + 1,
                              elapsedMilliseconds=float(index + 1)) for index in range(visits)]
        cleanup = dict(mode=fixture.SAVED_TAB_CAPACITY_MODE, phase=phase,
                       runID=self.run_id, scope=fixture.capacity_scope(tabs),
                       engineClosed=True, primaryWindowClosed=True,
                       routerClientCount=0, passed=True)
        return dict(schema=1, mode=fixture.SAVED_TAB_CAPACITY_MODE, phase=phase,
                    runID=self.run_id, scope=fixture.capacity_scope(tabs),
                    passed=True, profileCount=profile_count, spaceCount=space_count, savedTabs=tabs,
                    visitedSpaces=visits, visitedProfiles=profile_count, initialNativeLiveTabs=1,
                    peakNativeLiveTabs=visits, liveTabsAfterVisits=visits,
                    unvisitedTabsMaterialized=0, checks=['native selected tab loaded'],
                    workspaceSnapshot='saved-tab-capacity-workspace.json',
                    identityCheckpoint='saved-tab-capacity-identities.json',
                    selectedSpaceID=spaces[0], profileIDs=profiles, savedSpaceIDs=spaces,
                    selectedTabIDs=selected_tabs, initialNativeTabID=native_ids[0],
                    visitedNativeTabIDs=native_ids, initialDocumentWaitMilliseconds=7.5,
                    visitDurationMilliseconds=sum(item['elapsedMilliseconds'] for item in visit_timings),
                    visitTimings=visit_timings,
                    cleanup=cleanup)

    def write_phase(self, phase, tabs=1440):
        (self.root / f'{phase}.json').write_text(json.dumps(self.main_report(phase, tabs)))
        (self.root / f'{phase}-saved-tab-capacity.json').write_text(
            json.dumps(self.capacity_report(phase, tabs)))

    def test_capacity_size_is_bound_to_both_phases_and_summary(self):
        for tabs in (1000, 10000):
            with self.subTest(tabs=tabs):
                options = fixture.argument_parser().parse_args(['--saved-tab-capacity', str(tabs)])
                self.assertEqual(options.saved_tab_capacity, tabs)
                for phase in ('initial', 'restart'):
                    arguments = fixture.build_engine_probe_arguments(
                        '/tmp/ShaarVerification', self.root, 'http://127.0.0.1:43123/account', phase,
                        include_bitwarden=False, onboarding_control=False, abrupt=False,
                        saved_tab_capacity=True, capacity_tabs=tabs)
                    self.assertEqual(arguments[arguments.index('--probe-capacity-tabs') + 1], str(tabs))
                    self.write_phase(phase, tabs)
                summary = fixture.record_saved_tab_capacity_summary(self.root, tabs)
                self.assertEqual([item['savedTabs'] for item in summary['phases']], [tabs, tabs])
                self.write_phase('restart')
                with self.assertRaises(RuntimeError):
                    fixture.record_saved_tab_capacity_summary(self.root, tabs)
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            fixture.argument_parser().parse_args(['--saved-tab-capacity', '10001'])

    def test_capacity_flag_is_mutually_exclusive_with_other_runner_modes(self):
        options = fixture.argument_parser().parse_args(['--saved-tab-capacity'])
        self.assertEqual(options.saved_tab_capacity, 1440)
        for other in ('--bitwarden', '--bitwarden-onboarding-control',
                      '--abrupt-restart', '--abrupt-control'):
            with self.subTest(other=other), contextlib.redirect_stderr(io.StringIO()), \
                    self.assertRaises(SystemExit):
                fixture.argument_parser().parse_args(['--saved-tab-capacity', other])

    def test_public_capacity_mode_forwards_to_both_child_phases(self):
        for phase in ('initial', 'restart'):
            arguments = fixture.build_engine_probe_arguments(
                '/tmp/ShaarVerification', self.root, 'http://127.0.0.1:43123/account', phase,
                include_bitwarden=False, onboarding_control=False, abrupt=False,
                saved_tab_capacity=True)
            self.assertEqual(arguments[:2], ['/tmp/ShaarVerification', '--probe-data-dir'])
            self.assertIn('--probe-saved-tab-capacity', arguments)
            self.assertEqual(arguments[arguments.index('--probe-phase') + 1], phase)
            self.assertNotIn('--bitwarden', arguments)
            self.assertNotIn('--probe-await-abrupt-termination', arguments)

    def test_capacity_reports_bind_phase_mode_scope_cleanup_and_shared_run(self):
        for phase in ('initial', 'restart'):
            self.write_phase(phase)
            fixture.validate_saved_tab_capacity_report(
                self.root, phase, self.main_report(phase), 0)
        summary = fixture.record_saved_tab_capacity_summary(self.root)
        self.assertTrue(summary['passed'])
        self.assertEqual(summary['mode'], fixture.SAVED_TAB_CAPACITY_MODE)
        self.assertEqual(summary['runID'], self.run_id)
        self.assertEqual([phase['phase'] for phase in summary['phases']], ['initial', 'restart'])

    def test_capacity_validation_rejects_wrong_phase_scope_or_cleanup_receipt(self):
        cases = (
            ('main phase', lambda main, cap: main.update(phase='restart')),
            ('main mode', lambda main, cap: main.update(probeMode='full-fixture')),
            ('capacity scope', lambda main, cap: cap.update(scope='full fixture')),
            ('cleanup phase', lambda main, cap: cap['cleanup'].update(phase='restart')),
            ('cleanup window', lambda main, cap: cap['cleanup'].update(primaryWindowClosed=False)),
            ('unvisited live count', lambda main, cap: cap.update(unvisitedTabsMaterialized=1)),
            ('visit timing ownership', lambda main, cap: cap['visitTimings'][0].update(nativeTabID=0)),
            ('local fixtures', lambda main, cap: main.update(localFixturesPassed=True)),
        )
        for label, mutate in cases:
            with self.subTest(label=label):
                main = self.main_report('initial')
                capacity = self.capacity_report('initial')
                mutate(main, capacity)
                (self.root / 'initial-saved-tab-capacity.json').write_text(json.dumps(capacity))
                with self.assertRaises(RuntimeError):
                    fixture.validate_saved_tab_capacity_report(self.root, 'initial', main, 0)

    def test_default_full_runner_rejects_capacity_even_with_local_fixture_pass(self):
        report = self.main_report('initial')
        report['localFixturesPassed'] = True
        with self.assertRaises(RuntimeError):
            fixture.validate_full_fixture_report(report, 'initial')

    def test_capacity_summary_rejects_initial_restart_run_id_mismatch(self):
        self.write_phase('initial')
        self.write_phase('restart')
        restart = self.capacity_report('restart')
        restart['runID'] = 'F29A09F3-FAF9-4938-A25B-260F67F42CC3'
        restart['cleanup']['runID'] = restart['runID']
        (self.root / 'restart-saved-tab-capacity.json').write_text(json.dumps(restart))
        main = self.main_report('restart')
        main['savedTabCapacityRunID'] = restart['runID']
        (self.root / 'restart.json').write_text(json.dumps(main))
        with self.assertRaises(RuntimeError):
            fixture.record_saved_tab_capacity_summary(self.root)
        self.assertFalse((self.root / 'saved-tab-capacity-summary.json').exists())


class SplitProbePhaseArgumentTests(unittest.TestCase):
    def test_initial_and_restart_phases_require_a_transferred_root_argument(self):
        for phase in ('initial', 'restart'):
            options = fixture.argument_parser().parse_args([
                '--probe-phase', phase, '--probe-root', '/tmp/arcusis-engine-probe-ci-test'])
            self.assertEqual(options.probe_phase, phase)
            self.assertEqual(options.probe_root, '/tmp/arcusis-engine-probe-ci-test')


class DevelopmentModeRunnerTests(unittest.TestCase):
    def test_private_provisional_navigation_fixture_numbers_reloads(self):
        server = fixture.http.server.ThreadingHTTPServer(('127.0.0.1', 0), fixture.Fixture)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        path = f'/private-window-{uuid.uuid4()}-slow'
        url = f'http://127.0.0.1:{server.server_port}{path}'
        for request in (1, 2):
            with urllib.request.urlopen(url) as response:
                body = response.read()
            self.assertIn(f'data-private-request="{request}"'.encode(), body)
            self.assertIn(b'window.arcusisInstance=crypto.randomUUID()', body)

    def test_account_fixture_counts_page_resize_events(self):
        server = fixture.http.server.ThreadingHTTPServer(('127.0.0.1', 0), fixture.Fixture)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        with urllib.request.urlopen(f'http://127.0.0.1:{server.server_port}/account') as response:
            body = response.read()
        self.assertIn(b'window.__arcusisResizeEvents=0', body)
        self.assertIn(b"window.addEventListener('resize'", body)
        self.assertIn(b'window.__arcusisResizeEvents+=1', body)

    def test_inspector_tools_seeds_storage_and_service_worker_bytes_change(self):
        fixture.SW_GENERATION = 1
        server = fixture.http.server.ThreadingHTTPServer(('127.0.0.1', 0), fixture.Fixture)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        origin = f'http://127.0.0.1:{server.server_port}'
        with urllib.request.urlopen(f'{origin}/inspector-tools') as response:
            body = response.read()
            policy = response.headers['Content-Security-Policy']
            self.assertIn("script-src 'self' 'unsafe-inline'", policy)
            self.assertIn("worker-src 'self'", policy)
            self.assertIn(b"localStorage.setItem('inspector-key','original')", body)
            self.assertIn(b"sessionStorage.setItem('session-key','session-original')", body)
            self.assertIn(b"indexedDB.open('shaar-notes',1)", body)
            self.assertIn(b"caches.open('shaar-app')", body)
            self.assertIn(b'inspector-http-only=original', response.headers['Set-Cookie'].encode())
        with urllib.request.urlopen(f'{origin}/inspector-sw.js') as first:
            first_body = first.read()
            self.assertIn(b'shaar-sw 1', first_body)
            self.assertEqual(first.headers['Cache-Control'], 'no-store')
        with urllib.request.urlopen(f'{origin}/inspector-sw-bump') as bump:
            self.assertEqual(bump.read(), b'2')
        with urllib.request.urlopen(f'{origin}/inspector-sw.js') as second:
            second_body = second.read()
            self.assertIn(b'shaar-sw 2', second_body)
            self.assertNotEqual(first_body, second_body)

    def test_local_framework_resources_are_allowed_by_fixture_csp(self):
        server = fixture.http.server.ThreadingHTTPServer(('127.0.0.1', 0), fixture.Fixture)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        for path, marker in (('/devmode-next', b'/_next/'),
                             ('/devmode-vite', b'/@vite/client')):
            with self.subTest(path=path):
                with urllib.request.urlopen(f'http://127.0.0.1:{server.server_port}{path}') as response:
                    body = response.read()
                    self.assertIn("script-src 'self'", response.headers['Content-Security-Policy'])
                    self.assertIn(marker, body)

    def test_dev_mode_is_an_exclusive_hidden_probe(self):
        options = fixture.argument_parser().parse_args(['--dev-mode'])
        self.assertTrue(options.dev_mode)
        arguments = fixture.build_engine_probe_arguments(
            '/tmp/ShaarVerification', Path('/tmp/probe'),
            'http://127.0.0.1:43123/account', 'initial',
            include_bitwarden=False, onboarding_control=False, abrupt=False,
            saved_tab_capacity=False, dev_mode=True)
        self.assertIn('--probe-dev-mode-only', arguments)
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            fixture.argument_parser().parse_args(['--dev-mode', '--private-window'])

    def test_dev_mode_report_requires_both_native_framework_detections(self):
        report = dict(phase='initial', passed=True, probeMode='dev-mode-only',
                      devModeOnly=True, localFixturesPassed=True, error=None,
                      checks=['Dev Mode detects Next.js', 'Dev Mode detects Vite'])
        detections = [dict(framework=name, path=path, host='127.0.0.1', port=43123,
                           nativeSelected=True,
                           nativeDisplayed=True, windowHidden=True, documentReady=True)
                      for name, path in (('Next.js', '/devmode-next'),
                                         ('Vite', '/devmode-vite'))]
        evidence = dict(phase='initial', mode='dev-mode-only', passed=True,
                        detections=detections, error=None)
        fixture.validate_dev_mode_report(report, evidence, 'initial', 0)
        with self.assertRaises(RuntimeError):
            fixture.validate_dev_mode_report(report, dict(evidence, detections=detections[:1]),
                                             'initial', 0)
        with self.assertRaises(RuntimeError):
            fixture.validate_dev_mode_report(
                report, dict(evidence, detections=[dict(detections[0], nativeDisplayed=False),
                                                   detections[1]]), 'initial', 0)


class VerificationBundleIdentityTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix='verification-bundle-identity-')
        self.addCleanup(directory.cleanup)
        self.app = Path(directory.name) / 'Shaar Verification.app'
        (self.app / 'Contents').mkdir(parents=True)
        self.config = fixture.load_release_config()

    def write_identifier(self, identifier):
        (self.app / 'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': identifier}))

    def test_accepts_the_verification_identifier(self):
        self.write_identifier(self.config.verification_bundle_identifier)
        fixture.require_verification_bundle_identity(self.app)

    def test_refuses_the_shipping_identifier(self):
        self.write_identifier(self.config.bundle_identifier)
        with self.assertRaisesRegex(RuntimeError, 'carries the shipping identifier'):
            fixture.require_verification_bundle_identity(self.app)

    def test_refuses_any_other_identifier_or_missing_plist(self):
        self.write_identifier('com.example.other')
        with self.assertRaisesRegex(RuntimeError, 'is not'):
            fixture.require_verification_bundle_identity(self.app)
        (self.app / 'Contents/Info.plist').unlink()
        with self.assertRaisesRegex(RuntimeError, 'Unreadable'):
            fixture.require_verification_bundle_identity(self.app)


class BitwardenSummaryTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix='arcusis-engine-probe-')
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)

    def reports(self, control=False, passed=True):
        for phase in ('initial', 'restart'):
            host = dict(phase=phase, passed=passed, bitwardenStoreProbe=True,
                        probeMode='full-fixture', savedTabCapacityOnly=False,
                        savedTabCapacityProbe=False,
                      externalAppConsentOnly=False, externalAppConsentProbe=False,
                        bitwardenOnboardingControl=control, localFixturesPassed=True,
                        checks=['authored fixture observed'])
            vendor = dict(phase=phase, passed=passed, controlOnly=control,
                          firstClickAcceptancePassed=passed and not control,
                          checks=['signed-out vendor result observed'])
            (self.root / f'{phase}.json').write_text(json.dumps(host))
            (self.root / f'{phase}-bitwarden.json').write_text(json.dumps(vendor))

    def test_passing_control_can_never_claim_clean_acceptance(self):
        self.reports(control=True)
        summary = fixture.record_bitwarden_summary(self.root, control_only=True)
        self.assertTrue(summary['controlOnly'])
        self.assertFalse(summary['firstClickAcceptancePassed'])
        self.assertTrue(all(p['passed'] for p in summary['phases']))

    def test_clean_success_requires_both_phases_and_local_fixtures(self):
        self.reports()
        self.assertTrue(fixture.record_bitwarden_summary(self.root, False)['firstClickAcceptancePassed'])
        path = self.root / 'restart.json'
        report = json.loads(path.read_text())
        report['localFixturesPassed'] = False
        path.write_text(json.dumps(report))
        self.assertFalse(fixture.record_bitwarden_summary(self.root, False)['firstClickAcceptancePassed'])

    def test_failed_clean_run_stays_failed(self):
        self.reports(passed=False)
        self.assertFalse(fixture.record_bitwarden_summary(self.root, False)['firstClickAcceptancePassed'])

    def test_wrong_or_missing_mode_phase_or_vendor_claim_is_rejected(self):
        for change in (dict(controlOnly=True), dict(controlOnly=0), dict(phase='restart'),
                       dict(firstClickAcceptancePassed=False), dict(passed=1), dict(checks=[]),
                       dict(error='failure')):
            self.reports()
            path = self.root / 'initial-bitwarden.json'
            path.write_text(json.dumps(json.loads(path.read_text()) | change))
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                fixture.record_bitwarden_summary(self.root, False)
        self.reports(control=True)
        with self.assertRaises(RuntimeError):
            fixture.record_bitwarden_summary(self.root, False)

        for change in (dict(probeMode=fixture.SAVED_TAB_CAPACITY_MODE),
                       dict(savedTabCapacityOnly=True)):
            self.reports()
            path = self.root / 'initial.json'
            path.write_text(json.dumps(json.loads(path.read_text()) | change))
            with self.subTest(host_change=change), self.assertRaises(RuntimeError):
                fixture.record_bitwarden_summary(self.root, False)

    def test_missing_report_cannot_produce_acceptance(self):
        self.reports()
        (self.root / 'restart-bitwarden.json').unlink()
        with self.assertRaises(FileNotFoundError):
            fixture.record_bitwarden_summary(self.root, False)
        self.assertFalse((self.root / 'bitwarden-onboarding-summary.json').exists())

    def test_failed_recomputation_removes_prior_passing_summary(self):
        cases = ('missing', 'malformed', 'array', 'mismatched')
        for case in cases:
            with self.subTest(case=case):
                self.reports()
                summary_path = self.root / 'bitwarden-onboarding-summary.json'
                fixture.record_bitwarden_summary(self.root, False)
                self.assertTrue(json.loads(summary_path.read_text())['firstClickAcceptancePassed'])

                report_path = self.root / 'restart-bitwarden.json'
                if case == 'missing':
                    report_path.unlink()
                    expected_error = FileNotFoundError
                elif case == 'malformed':
                    report_path.write_text('{')
                    expected_error = RuntimeError
                elif case == 'array':
                    report_path.write_text('[]')
                    expected_error = RuntimeError
                else:
                    report = json.loads(report_path.read_text())
                    report['phase'] = 'initial'
                    report_path.write_text(json.dumps(report))
                    expected_error = RuntimeError

                with self.assertRaises(expected_error):
                    fixture.record_bitwarden_summary(self.root, False)
                self.assertFalse(summary_path.exists())

    def test_passed_control_vendor_report_must_explicitly_deny_acceptance(self):
        self.reports(control=True)
        path = self.root / 'initial-bitwarden.json'
        report = json.loads(path.read_text())
        report['firstClickAcceptancePassed'] = True
        path.write_text(json.dumps(report))
        with self.assertRaises(RuntimeError):
            fixture.record_bitwarden_summary(self.root, True)
        self.assertFalse((self.root / 'bitwarden-onboarding-summary.json').exists())


class HostLockCheckpointTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix='arcusis-engine-probe-')
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        (self.root / '.arcusis-probe').write_text('arcusis-engine-probe-v1\n')
        (self.root / 'host-workspace').mkdir()
        self.path = self.root / 'host-workspace/workspace.lock'
        self.path.write_text('preserve')
        self.ready = dict(schema=1, phase='initial', pid=os.getpid(),
                          token='AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA',
                          lockFile='host-workspace/workspace.lock')

    def test_foreign_pid_phase_path_or_token_is_rejected(self):
        for change in [dict(pid=True), dict(pid=os.getpid() + 1), dict(phase='restart'),
                       dict(lockFile='../foreign'), dict(token='invalid'), dict(schema=True)]:
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                fixture.validate_host_lock_checkpoint(self.root, self.ready | change, os.getpid(), 'initial')

    def test_symlink_cannot_authorize_a_foreign_lock(self):
        self.path.unlink()
        self.path.symlink_to(self.root / '.arcusis-probe')
        with self.assertRaises(RuntimeError):
            fixture.validate_host_lock_checkpoint(self.root, self.ready, os.getpid(), 'initial')

    def test_unlocked_file_never_produces_a_passing_receipt(self):
        (self.root / 'initial-host-lock-ready.json').write_text(json.dumps(self.ready))
        with self.assertRaises(RuntimeError):
            fixture.verify_host_lock_if_ready(self.root, os.getpid(), 'initial')
        self.assertFalse((self.root / 'initial-host-lock-receipt.json').exists())
        self.assertEqual(self.path.read_text(), 'preserve')

    def test_locked_descriptor_produces_bound_receipt_without_changing_file(self):
        (self.root / 'initial-host-lock-ready.json').write_text(json.dumps(self.ready))
        with self.path.open('r+') as owner:
            fcntl.flock(owner, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fixture.verify_host_lock_if_ready(self.root, os.getpid(), 'initial')
        receipt = json.loads((self.root / 'initial-host-lock-receipt.json').read_text())
        self.assertTrue(receipt['blocked'])
        self.assertEqual(receipt['token'], self.ready['token'])
        self.assertEqual(receipt['parentPID'], os.getpid())
        self.assertEqual(self.path.read_text(), 'preserve')


class AbruptCheckpointTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix='arcusis-engine-probe-')
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        (self.root / '.arcusis-probe').write_text('arcusis-engine-probe-v1\n')
        for name in ['session.json', 'pre-abrupt-session.json']:
            (self.root / name).write_text('{"version":3}\n')
        self.ready = dict(schema=1, ready=True, localFixturesPassed=True, phase='initial',
                          pid=12345, expectedSnapshot='pre-abrupt-session.json',
                          checks=['authored fixture passed'], chromiumVersion='test')

    def test_foreign_or_malformed_checkpoint_never_authorizes_signal(self):
        for change in [dict(pid=54321), dict(pid=True), dict(ready=False), dict(schema=True),
                       dict(localFixturesPassed=False), dict(checks=[]), dict(phase='restart'),
                       dict(expectedSnapshot='../foreign.json')]:
            ready = self.ready | change
            (self.root / 'ready-for-abrupt-termination.json').write_text(json.dumps(ready))
            process = Mock(pid=12345)
            process.poll.return_value = None
            with self.subTest(change=change), patch.object(fixture.os, 'killpg') as kill:
                with self.assertRaises(RuntimeError):
                    fixture.terminate_at_checkpoint(process, self.root, timeout=1)
                kill.assert_not_called()

    def test_changed_snapshot_and_symlink_are_rejected(self):
        (self.root / 'session.json').write_text('{"version":2}')
        with self.assertRaises(RuntimeError):
            fixture.validate_abrupt_checkpoint(self.root, self.ready, 12345)
        (self.root / 'session.json').unlink()
        (self.root / 'session.json').symlink_to(self.root / 'pre-abrupt-session.json')
        with self.assertRaises(RuntimeError):
            fixture.validate_abrupt_checkpoint(self.root, self.ready, 12345)

    def test_signal_requires_owned_group_and_receipt_requires_sigkill_exit(self):
        (self.root / 'ready-for-abrupt-termination.json').write_text(json.dumps(self.ready))
        process = Mock(pid=12345)
        process.poll.return_value = None
        with patch.object(fixture.os, 'getpgid', return_value=54321), patch.object(fixture.os, 'killpg') as kill:
            with self.assertRaises(RuntimeError):
                fixture.terminate_at_checkpoint(process, self.root, timeout=1)
            kill.assert_not_called()
        process.wait.return_value = 0
        with patch.object(fixture.os, 'getpgid', return_value=12345), \
                patch.object(fixture, 'process_group_exists', return_value=True), \
                patch.object(fixture.os, 'killpg') as kill:
            with self.assertRaises(RuntimeError):
                fixture.terminate_at_checkpoint(process, self.root, timeout=1)
            kill.assert_called_once_with(12345, signal.SIGKILL)
        self.assertFalse((self.root / 'abrupt-termination.json').exists())

    def test_success_requires_group_exit_and_preserves_identical_session_bytes(self):
        (self.root / 'ready-for-abrupt-termination.json').write_text(json.dumps(self.ready))
        process = Mock(pid=12345)
        process.poll.return_value = None
        process.wait.return_value = -signal.SIGKILL
        with patch.object(fixture.os, 'getpgid', return_value=12345), \
                patch.object(fixture, 'process_group_exists', side_effect=[True, True, False]), \
                patch.object(fixture.os, 'killpg') as kill:
            fixture.terminate_at_checkpoint(process, self.root, timeout=1)
            self.assertEqual(kill.call_args_list[0].args, (12345, signal.SIGKILL))
        receipt = json.loads((self.root / 'abrupt-termination.json').read_text())
        self.assertEqual(receipt['exitCode'], -signal.SIGKILL)
        self.assertEqual(receipt['sessionSHA256Before'], receipt['sessionSHA256After'])
        self.assertFalse(receipt['controlOnly'])
        self.assertEqual(receipt['idleBeforeKillSeconds'], 0)
        self.assertFalse((self.root / 'restart.json').exists())

    def test_settled_control_cannot_be_reported_as_strict_acceptance(self):
        (self.root / 'ready-for-abrupt-termination.json').write_text(json.dumps(self.ready))
        process = Mock(pid=12345)
        process.poll.return_value = None
        process.wait.return_value = -signal.SIGKILL
        with patch.object(fixture.os, 'getpgid', return_value=12345), \
                patch.object(fixture, 'process_group_exists', side_effect=[True, False]), \
                patch.object(fixture.os, 'killpg'), patch.object(fixture.time, 'sleep') as sleep:
            fixture.terminate_at_checkpoint(process, self.root, timeout=1, settle_seconds=35)
            sleep.assert_called_once_with(35)
        receipt = json.loads((self.root / 'abrupt-termination.json').read_text())
        self.assertTrue(receipt['controlOnly'])
        self.assertEqual(receipt['idleBeforeKillSeconds'], 35)
        self.assertIn('does not establish strict', receipt['scope'])

    def test_process_inventory_observes_current_group_without_signaling(self):
        with patch.object(fixture.os, 'killpg') as kill:
            self.assertTrue(fixture.process_group_exists(os.getpgrp()))
            kill.assert_not_called()

    def test_cleanup_cannot_signal_a_foreign_process_group(self):
        process = Mock(pid=12345)
        process.poll.return_value = None
        with patch.object(fixture.os, 'getpgid', return_value=54321), patch.object(fixture.os, 'killpg') as kill:
            fixture.stop_probe(process)
            kill.assert_not_called()
        process.send_signal.assert_called_once_with(signal.SIGTERM)

    def test_acceptance_summary_keeps_strict_failure_and_control_success_distinct(self):
        for control, restarted, expected in [(False, False, False), (True, True, False), (False, True, True)]:
            receipt = dict(passed=True, exitCode=-signal.SIGKILL, processGroupAbsentAfterKill=True,
                           controlOnly=control, sessionSHA256Before='a' * 64, sessionSHA256After='a' * 64)
            restart = dict(passed=restarted, error=None if restarted else 'Cookie missing',
                           probeMode='full-fixture', savedTabCapacityOnly=False,
                           savedTabCapacityProbe=False,
            externalAppConsentOnly=False, externalAppConsentProbe=False,
                           phase='restart', abruptRecoveryProbe=True, bitwardenStoreProbe=False,
                           localFixturesPassed=restarted)
            initial = restart | dict(phase='initial', passed=True, localFixturesPassed=True)
            (self.root / 'initial.json').write_text(json.dumps(initial))
            (self.root / 'abrupt-termination.json').write_text(json.dumps(receipt))
            raw = json.dumps(restart).encode()
            (self.root / 'restart.json').write_bytes(raw)
            summary = fixture.record_abrupt_summary(self.root, control)
            self.assertEqual(summary['strictAcceptancePassed'], expected)
            self.assertEqual((self.root / 'restart.json').read_bytes(), raw)
        with self.assertRaises(RuntimeError):
            fixture.record_abrupt_summary(self.root, control_only=True)
        restart['probeMode'] = fixture.SAVED_TAB_CAPACITY_MODE
        (self.root / 'restart.json').write_text(json.dumps(restart))
        with self.assertRaises(RuntimeError):
            fixture.record_abrupt_summary(self.root, control_only=False)
        restart['probeMode'] = 'full-fixture'
        restart['abruptRecoveryProbe'] = False
        (self.root / 'restart.json').write_text(json.dumps(restart))
        with self.assertRaises(RuntimeError):
            fixture.record_abrupt_summary(self.root, control_only=False)


class SessionRecoveryRunnerTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix='arcusis-engine-probe-')
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        (self.root / '.arcusis-probe').write_text('arcusis-engine-probe-v1\n')
        self.ready = dict(schema=1, ready=True, phase='initial', mode=fixture.SESSION_RECOVERY_MODE,
                          pid=12345, expectedSnapshot='session-recovery-expected.json',
                          workspaceFile='session-recovery-workspace.json',
                          checks=['background saves reached disk'], chromiumVersion='test')

    def restart_report(self, passed=True):
        return dict(phase='restart', passed=passed, probeMode=fixture.SESSION_RECOVERY_MODE,
                    sessionRecoveryOnly=True, savedTabCapacityOnly=False,
                    externalAppConsentOnly=False, privateWindowOnly=False,
                    abruptRecoveryProbe=False, checks=['workspace restored'], error=None)

    def running_process(self):
        process = Mock(pid=12345)
        process.poll.return_value = None
        return process

    def test_flag_is_exclusive_and_forwards_to_both_child_phases(self):
        self.assertTrue(fixture.argument_parser().parse_args(['--session-recovery']).session_recovery)
        for other in ('--abrupt-restart', '--saved-tab-capacity', '--private-window'):
            with self.subTest(other=other), contextlib.redirect_stderr(io.StringIO()), \
                    self.assertRaises(SystemExit):
                fixture.argument_parser().parse_args(['--session-recovery', other])
        for phase in ('initial', 'restart'):
            arguments = fixture.build_engine_probe_arguments(
                '/tmp/ShaarVerification', self.root, 'http://127.0.0.1:43123/account', phase,
                include_bitwarden=False, onboarding_control=False, abrupt=False,
                saved_tab_capacity=False, session_recovery=True)
            self.assertIn('--probe-session-recovery', arguments)
            self.assertNotIn('--probe-await-abrupt-termination', arguments)

    def test_foreign_or_malformed_checkpoint_never_sends_a_signal(self):
        for change in [dict(pid=54321), dict(pid=True), dict(ready=False), dict(mode='full-fixture'),
                       dict(phase='restart'), dict(checks=[]),
                       dict(workspaceFile='../workspace.json')]:
            (self.root / fixture.SESSION_RECOVERY_READY).write_text(json.dumps(self.ready | change))
            with self.subTest(change=change), patch.object(fixture.os, 'kill') as kill, \
                    patch.object(fixture.os, 'killpg') as kill_group:
                with self.assertRaises(RuntimeError):
                    fixture.kill_during_session_saves(self.running_process(), self.root, timeout=1)
                kill.assert_not_called()
                kill_group.assert_not_called()

    def test_kill_targets_only_the_exact_probe_pid_and_records_a_receipt(self):
        (self.root / fixture.SESSION_RECOVERY_READY).write_text(json.dumps(self.ready))
        process = self.running_process()
        process.wait.return_value = -signal.SIGKILL
        with patch.object(fixture.os, 'kill') as kill, patch.object(fixture.os, 'killpg') as kill_group, \
                patch.object(fixture, 'wait_for_session_helpers', return_value=2.4), \
                patch.object(fixture, 'process_group_exists', side_effect=[True, False]), \
                patch.object(fixture.time, 'sleep'):
            fixture.kill_during_session_saves(process, self.root, timeout=1)
            kill.assert_called_once_with(12345, signal.SIGKILL)
            kill_group.assert_not_called()
        receipt = json.loads((self.root / fixture.SESSION_RECOVERY_RECEIPT).read_text())
        self.assertEqual(receipt['exitCode'], -signal.SIGKILL)
        self.assertEqual(receipt['secondsAfterCheckpoint'], 2.4)
        self.assertTrue(receipt['helpersExitedAfterKill'])

    def test_unexpected_exit_code_writes_no_receipt(self):
        (self.root / fixture.SESSION_RECOVERY_READY).write_text(json.dumps(self.ready))
        process = self.running_process()
        process.wait.return_value = 0
        with patch.object(fixture.os, 'kill'), patch.object(fixture, 'wait_for_session_helpers', return_value=1.1):
            with self.assertRaises(RuntimeError):
                fixture.kill_during_session_saves(process, self.root, timeout=1)
        self.assertFalse((self.root / fixture.SESSION_RECOVERY_RECEIPT).exists())

    def test_summary_requires_the_kill_receipt_and_a_passing_restart(self):
        receipt = dict(mode=fixture.SESSION_RECOVERY_MODE, passed=True, exitCode=-signal.SIGKILL)
        (self.root / fixture.SESSION_RECOVERY_RECEIPT).write_text(json.dumps(receipt))
        for restarted in (True, False):
            (self.root / 'restart.json').write_text(json.dumps(self.restart_report(restarted)))
            self.assertEqual(fixture.record_session_recovery_summary(self.root)['passed'], restarted)
        (self.root / 'restart.json').write_text(
            json.dumps(self.restart_report() | dict(probeMode='full-fixture')))
        with self.assertRaises(RuntimeError):
            fixture.record_session_recovery_summary(self.root)
        with self.assertRaises(RuntimeError):
            fixture.validate_full_fixture_report(self.restart_report(), 'restart')


class ExternalAppConsentRunnerTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix='arcusis-engine-probe-')
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.run_id = 'C766672E-AB82-4F84-8ED3-2C6D75AEB1D1'

    def main_report(self, phase):
        return dict(phase=phase, passed=True, probeMode=fixture.EXTERNAL_APP_CONSENT_MODE,
                    externalAppConsentOnly=True, externalAppConsentProbe=True,
                    externalAppConsentRunID=self.run_id, savedTabCapacityOnly=False,
                    savedTabCapacityProbe=False, bitwardenStoreProbe=False,
                    bitwardenOnboardingControl=False,
                    abruptRecoveryProbe=False,
                    scope=fixture.EXTERNAL_APP_CONSENT_SCOPE,
                    localFixturesPassed=False, error=None,
                    checks=['native external-app consent evidence'], chromiumVersion='test')

    def evidence(self, phase):
        return dict(schema=1, mode=fixture.EXTERNAL_APP_CONSENT_MODE,
                    scope=fixture.EXTERNAL_APP_CONSENT_SCOPE, phase=phase, runID=self.run_id,
                    passed=True, checks=list(fixture.EXTERNAL_APP_CONSENT_CHECKS),
                    checkCount=len(fixture.EXTERNAL_APP_CONSENT_CHECKS),
                    **{key: True for key in fixture.EXTERNAL_APP_CONSENT_BOOLEAN_FIELDS},
                    approvedRequests=2, launchCount=2, deniedRequests=6,
                    cleanup=dict(mode=fixture.EXTERNAL_APP_CONSENT_MODE,
                                 scope=fixture.EXTERNAL_APP_CONSENT_SCOPE, phase=phase,
                                 runID=self.run_id, engineClosed=True, primaryWindowClosed=True,
                                 routerClientCount=0, pendingRequests=0, passed=True))

    def write_phase(self, phase, report=None, evidence=None):
        (self.root / f'{phase}.json').write_text(json.dumps(report or self.main_report(phase)))
        if evidence is not None:
            (self.root / f'{phase}-external-app-consent.json').write_text(json.dumps(evidence))
        else:
            (self.root / f'{phase}-external-app-consent.json').write_text(
                json.dumps(self.evidence(phase)))

    def test_mode_is_exclusive_and_arguments_include_only_fixed_no_launch_flags(self):
        self.assertTrue(fixture.argument_parser().parse_args(['--external-app-consent']).external_app_consent)
        for other in ('--bitwarden', '--bitwarden-onboarding-control', '--abrupt-restart',
                      '--abrupt-control', '--saved-tab-capacity'):
            with self.subTest(other=other), contextlib.redirect_stderr(io.StringIO()), \
                    self.assertRaises(SystemExit):
                fixture.argument_parser().parse_args(['--external-app-consent', other])
        for phase in ('initial', 'restart'):
            args = fixture.build_engine_probe_arguments(
                '/tmp/ShaarVerification', self.root, 'http://127.0.0.1:43123/account', phase,
                include_bitwarden=False, onboarding_control=False, abrupt=False,
                saved_tab_capacity=False, external_app_consent=True)
            self.assertIn('--probe-external-app-consent', args)
            self.assertIn('--shaar-test-external-protocol-no-launch', args)
            self.assertEqual(sum(arg.startswith('--probe-external') for arg in args), 1)
            self.assertFalse(any(arg.startswith('--probe-external-app-consent=') for arg in args))

    def test_valid_reports_bind_each_phase_and_write_shared_run_summary(self):
        for phase in ('initial', 'restart'):
            self.write_phase(phase)
            fixture.validate_external_app_consent_report(self.root, phase,
                                                         self.main_report(phase), 0)
        summary = fixture.record_external_app_consent_summary(self.root)
        self.assertTrue(summary['passed'])
        self.assertEqual(summary['mode'], fixture.EXTERNAL_APP_CONSENT_MODE)
        self.assertEqual(summary['runID'], self.run_id)
        self.assertEqual([item['phase'] for item in summary['phases']], ['initial', 'restart'])

    def test_public_main_forwards_mode_both_phases_and_sets_marker_permissions(self):
        for phase in ('initial', 'restart'):
            self.write_phase(phase)
        server = Mock(server_port=43123)
        process = Mock()
        with contextlib.redirect_stdout(io.StringIO()), \
                patch.object(fixture.tempfile, 'mkdtemp', return_value=str(self.root)), \
                patch.object(fixture.shutil, 'copytree'), \
                patch.object(fixture.http.server, 'ThreadingHTTPServer', return_value=server), \
                patch.object(fixture.threading.Thread, 'start'), \
                patch.object(fixture.subprocess, 'Popen', return_value=process) as popen, \
                patch.object(fixture, 'wait_for_probe', return_value=0) as wait, \
                patch.object(fixture, 'stop_probe'), \
                patch.object(fixture, 'require_verification_bundle_identity') as identity:
            fixture.main(['--external-app-consent'])
        identity.assert_called_once_with(fixture.VERIFICATION_APP.resolve())
        self.assertEqual(popen.call_count, 2)
        for call in popen.call_args_list:
            args = call.args[0]
            self.assertIn('--probe-external-app-consent', args)
            self.assertIn('--shaar-test-external-protocol-no-launch', args)
        self.assertEqual([call.kwargs['timeout'] for call in wait.call_args_list], [180, 180])
        self.assertEqual((self.root / '.arcusis-probe').stat().st_mode & 0o777, 0o600)
        self.assertTrue((self.root / 'external-app-consent-summary.json').exists())

    def test_validation_rejects_wrong_phase_identity_and_malformed_counters_or_booleans(self):
        cases = (
            ('main phase', lambda main, item: main.update(phase='restart')),
            ('main mode', lambda main, item: main.update(probeMode='full-fixture')),
            ('main wrong scope', lambda main, item: main.update(scope='wrong scope')),
            ('main missing scope', lambda main, item: main.pop('scope')),
            ('evidence phase', lambda main, item: item.update(phase='restart')),
            ('run identity binding', lambda main, item: main.update(externalAppConsentRunID='F29A09F3-FAF9-4938-A25B-260F67F42CC3')),
            ('strict bool', lambda main, item: item.update(handlerAvailable=1)),
            ('approved numeric', lambda main, item: item.update(approvedRequests=True)),
            ('launch count', lambda main, item: item.update(launchCount=3)),
            ('denied count', lambda main, item: item.update(deniedRequests=5)),
            ('cleanup pending', lambda main, item: item['cleanup'].update(pendingRequests=False)),
            ('forbidden field', lambda main, item: item.update(title='private')),
            ('check list', lambda main, item: item.update(checkCount=1)),
        )
        for label, mutate in cases:
            with self.subTest(label=label):
                main, evidence = self.main_report('initial'), self.evidence('initial')
                mutate(main, evidence)
                self.write_phase('initial', main, evidence)
                with self.assertRaises(RuntimeError):
                    fixture.validate_external_app_consent_report(self.root, 'initial', main, 0)

    def test_failed_external_consent_probe_reports_product_evidence_not_schema_mismatch(self):
        main, evidence = self.main_report('initial'), self.evidence('initial')
        main.update(passed=False, error='Native no-launch audit unavailable before request.')
        evidence.update(passed=False, approvedRequests=0, launchCount=0, deniedRequests=0)
        for key in fixture.EXTERNAL_APP_CONSENT_BOOLEAN_FIELDS:
            evidence[key] = False
        self.write_phase('initial', main, evidence)
        with self.assertRaisesRegex(
                RuntimeError,
                r'probe did not complete: engineError=.*Native no-launch audit unavailable.*'
                r'failedChecks=.*approvedRequests=0.*launchCount=0.*deniedRequests=0'):
            fixture.validate_external_app_consent_report(self.root, 'initial', main, 1)

    def test_missing_phase_and_cross_phase_identity_remove_stale_summary(self):
        self.write_phase('initial')
        self.write_phase('restart')
        fixture.record_external_app_consent_summary(self.root)
        summary_path = self.root / 'external-app-consent-summary.json'
        restart = self.evidence('restart')
        restart['runID'] = 'F29A09F3-FAF9-4938-A25B-260F67F42CC3'
        restart['cleanup']['runID'] = restart['runID']
        report = self.main_report('restart')
        report['externalAppConsentRunID'] = restart['runID']
        self.write_phase('restart', report, restart)
        with self.assertRaises(RuntimeError):
            fixture.record_external_app_consent_summary(self.root)
        self.assertFalse(summary_path.exists())
        (self.root / 'restart-external-app-consent.json').unlink()
        with self.assertRaises(FileNotFoundError):
            fixture.record_external_app_consent_summary(self.root)
        self.assertFalse(summary_path.exists())

    def test_external_mode_cannot_pass_full_capacity_or_vendor_gates(self):
        main = self.main_report('initial')
        with self.assertRaises(RuntimeError):
            fixture.validate_full_fixture_report(main, 'initial')
        self.write_phase('initial')
        (self.root / 'initial-saved-tab-capacity.json').write_text('{}')
        with self.assertRaises(RuntimeError):
            fixture.validate_saved_tab_capacity_report(self.root, 'initial', main, 0)
        host = main | dict(bitwardenStoreProbe=True, bitwardenOnboardingControl=False)
        (self.root / 'initial.json').write_text(json.dumps(host))
        (self.root / 'restart.json').write_text(json.dumps(self.main_report('restart')))
        for phase in ('initial', 'restart'):
            (self.root / f'{phase}-bitwarden.json').write_text(json.dumps(dict(
                phase=phase, passed=True, controlOnly=False, firstClickAcceptancePassed=True,
                checks=['vendor evidence'])))
        with self.assertRaises(RuntimeError):
            fixture.record_bitwarden_summary(self.root, False)
        self.assertFalse((self.root / 'bitwarden-onboarding-summary.json').exists())


class QuitExitRunnerTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix='arcusis-engine-probe-')
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.reports = self.root / 'DiagnosticReports'
        self.reports.mkdir()
        directory = patch.object(fixture, 'CRASH_REPORT_DIRECTORY', self.reports)
        directory.start()
        self.addCleanup(directory.stop)

    def main_report(self, phase, pending_navigation=False):
        return dict(phase=phase, passed=True, probeMode=fixture.QUIT_EXIT_MODE, quitExitOnly=True,
                    quitPendingNavigation=pending_navigation,
                    savedTabCapacityOnly=False,
                    externalAppConsentOnly=False, privateWindowOnly=False,
                    bitwardenStoreProbe=False, checks=['quit'], chromiumVersion='test')

    def write_checkpoint(self, phase, pid):
        (self.root / f'{phase}-quit-requested.json').write_text(
            json.dumps(dict(schema=1, phase=phase, pid=pid)))

    def process(self, polls):
        process = Mock(pid=4242, args=['probe'])
        process.poll.side_effect = polls
        process.returncode = 0
        return process

    def test_mode_is_exclusive_and_forwards_only_the_quit_probe_flag(self):
        self.assertTrue(fixture.argument_parser().parse_args(['--quit-exit']).quit_exit)
        for other in ('--bitwarden', '--abrupt-restart', '--saved-tab-capacity',
                      '--external-app-consent', '--private-window'):
            with self.subTest(other=other), contextlib.redirect_stderr(io.StringIO()), \
                    self.assertRaises(SystemExit):
                fixture.argument_parser().parse_args(['--quit-exit', other])
        for phase in ('initial', 'restart'):
            args = fixture.build_engine_probe_arguments(
                '/tmp/ShaarVerification', self.root, 'http://127.0.0.1:43123/account', phase,
                include_bitwarden=False, onboarding_control=False, abrupt=False,
                saved_tab_capacity=False, quit_exit=True)
            self.assertIn('--probe-quit-exit', args)
            self.assertEqual(args[args.index('--probe-phase') + 1], phase)
            self.assertNotIn('--probe-external-app-consent', args)

    def write_crash_report(self, name, pid):
        path = self.reports / name
        path.write_text(json.dumps(dict(bug_type='309')) + '\n' + json.dumps(dict(pid=pid)))
        return path

    def test_pending_navigation_mode_forwards_both_probe_flags(self):
        options = fixture.argument_parser().parse_args(['--quit-pending-navigation'])
        self.assertTrue(options.quit_pending_navigation)
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            fixture.argument_parser().parse_args(['--quit-pending-navigation', '--quit-exit'])
        args = fixture.build_engine_probe_arguments(
            '/tmp/ShaarVerification', self.root, 'http://127.0.0.1:43123/account', 'initial',
            include_bitwarden=False, onboarding_control=False, abrupt=False,
            saved_tab_capacity=False, quit_pending_navigation=True)
        self.assertIn('--probe-quit-exit', args)
        self.assertIn('--probe-quit-pending-navigation', args)
        plain = fixture.build_engine_probe_arguments(
            '/tmp/ShaarVerification', self.root, 'http://127.0.0.1:43123/account', 'initial',
            include_bitwarden=False, onboarding_control=False, abrupt=False,
            saved_tab_capacity=False, quit_exit=True)
        self.assertNotIn('--probe-quit-pending-navigation', plain)

    def test_crash_reports_match_only_this_process_since_quit(self):
        self.write_crash_report('ShaarVerification-2026-11-01-120000.ips', 4242)
        self.write_crash_report('ShaarVerification-2026-11-01-120001.ips', 4343)
        self.write_crash_report('Chromium Helper (Renderer)-2026-11-01-120002.ips', 4242)
        (self.reports / 'ShaarVerification-2026-11-01-120003.ips').write_text('not json')
        old = self.write_crash_report('ShaarVerification-2026-11-01-110000.ips', 4242)
        os.utime(old, (1, 1))
        self.assertEqual(fixture.crash_reports_for(4242, since=100),
                         ['ShaarVerification-2026-11-01-120000.ips'])

    def test_crash_during_quit_fails_and_names_the_report(self):
        self.write_checkpoint('initial', 4242)
        self.write_crash_report('ShaarVerification-2026-11-01-120000.ips', 4242)
        process = self.process([-11, -11])
        process.returncode = -11
        with patch.object(fixture, 'process_group_exists', return_value=False), \
                self.assertRaisesRegex(RuntimeError, 'exited -11 after Quit; crash reports: '
                                       'ShaarVerification-2026-11-01-120000.ips'):
            fixture.wait_for_quit_exit(process, self.root, 'initial', timeout=5)
        receipt = json.loads((self.root / 'initial-quit-exit.json').read_text())
        self.assertFalse(receipt['passed'])
        self.assertEqual(receipt['crashReports'], ['ShaarVerification-2026-11-01-120000.ips'])

    def test_retired_reports_keep_process_and_time_filters(self):
        (self.reports / 'Retired').mkdir()
        name = 'Retired/ShaarVerification-2026-11-01-120000.ips'
        self.write_crash_report(name, 4242)
        self.write_crash_report('Retired/ShaarVerification-2026-11-01-120001.ips', 4343)
        old = self.write_crash_report('Retired/ShaarVerification-2026-11-01-110000.ips', 4242)
        os.utime(old, (1, 1))
        (self.reports / 'Retired/ShaarVerification-malformed.ips').write_text('not json')
        self.assertEqual(fixture.crash_reports_for(4242, since=100), [name])

    def test_retired_crash_report_fails_even_with_clean_exit(self):
        self.write_checkpoint('initial', 4242)
        (self.reports / 'Retired').mkdir()
        name = 'Retired/ShaarVerification-2026-11-01-120000.ips'
        self.write_crash_report(name, 4242)
        process = self.process([0, 0])
        with patch.object(fixture, 'process_group_exists', return_value=False), \
                self.assertRaisesRegex(RuntimeError, 'exited 0 after Quit; crash reports: Retired/'):
            fixture.wait_for_quit_exit(process, self.root, 'initial', timeout=5)
        receipt = json.loads((self.root / 'initial-quit-exit.json').read_text())
        self.assertFalse(receipt['passed'])
        self.assertEqual(receipt['crashReports'], [name])

    def test_abnormal_exit_without_report_still_fails(self):
        self.write_checkpoint('initial', 4242)
        process = self.process([70, 70])
        process.returncode = 70
        with patch.object(fixture, 'process_group_exists', return_value=False), \
                patch.object(fixture, 'CRASH_REPORT_SETTLE_SECONDS', 0.1), \
                self.assertRaisesRegex(RuntimeError, 'exited 70 after Quit; crash reports: none'):
            fixture.wait_for_quit_exit(process, self.root, 'initial', timeout=5)

    def test_exit_within_bounds_writes_passing_receipt(self):
        self.write_checkpoint('initial', 4242)
        process = self.process([None, 0, 0])
        with patch.object(fixture, 'process_group_exists', return_value=False):
            self.assertEqual(fixture.wait_for_quit_exit(process, self.root, 'initial', timeout=5), 0)
        receipt = json.loads((self.root / 'initial-quit-exit.json').read_text())
        self.assertTrue(receipt['passed'])
        self.assertIsNotNone(receipt['mainExitSeconds'])
        self.assertIsNotNone(receipt['helpersExitSeconds'])
        self.assertEqual(receipt['crashReports'], [])
        report = self.main_report('initial')
        self.assertEqual(fixture.validate_quit_exit_report(self.root, 'initial', report, 0), receipt)
        pending = self.main_report('initial', pending_navigation=True)
        self.assertEqual(fixture.validate_quit_exit_report(
            self.root, 'initial', pending, 0, pending_navigation=True), receipt)

    def test_process_that_outlives_quit_fails_with_last_keep_alive_sample(self):
        self.write_checkpoint('initial', 4242)
        (self.root / 'initial-quit-keepalive.log').write_text('1 quit-requested\n2 quitting held\n')
        process = Mock(pid=4242, args=['probe'], returncode=None)
        process.poll.return_value = None
        with patch.object(fixture, 'QUIT_MAIN_EXIT_SECONDS', 0.1), \
                self.assertRaisesRegex(RuntimeError, 'still running.*2 quitting held'):
            fixture.wait_for_quit_exit(process, self.root, 'initial', timeout=5)
        receipt = json.loads((self.root / 'initial-quit-exit.json').read_text())
        self.assertFalse(receipt['passed'])
        self.assertIsNone(receipt['mainExitSeconds'])

    def test_helpers_that_outlive_the_browser_fail(self):
        self.write_checkpoint('initial', 4242)
        process = self.process([0, 0])
        with patch.object(fixture, 'QUIT_HELPER_EXIT_SECONDS', 0.1), \
                patch.object(fixture, 'process_group_exists', return_value=True), \
                self.assertRaisesRegex(RuntimeError, 'helper processes still running'):
            fixture.wait_for_quit_exit(process, self.root, 'initial', timeout=5)
        self.assertFalse(json.loads((self.root / 'initial-quit-exit.json').read_text())['passed'])

    def test_foreign_checkpoint_and_early_exit_are_rejected(self):
        self.write_checkpoint('initial', 1)
        with self.assertRaisesRegex(RuntimeError, 'foreign quit checkpoint'):
            fixture.wait_for_quit_exit(self.process([None]), self.root, 'initial', timeout=5)
        (self.root / 'initial-quit-requested.json').unlink()
        with self.assertRaisesRegex(RuntimeError, 'exited before sending Quit'):
            fixture.wait_for_quit_exit(self.process([1]), self.root, 'initial', timeout=5)

    def test_report_validation_rejects_wrong_mode_phase_or_exit(self):
        receipt = dict(schema=1, phase='initial', passed=True, exitCode=0)
        (self.root / 'initial-quit-exit.json').write_text(json.dumps(receipt))
        cases = (
            ('mode', lambda report: report.update(probeMode='full-fixture')),
            ('flag', lambda report: report.update(quitExitOnly=False)),
            ('phase', lambda report: report.update(phase='restart')),
            ('pending navigation', lambda report: report.update(quitPendingNavigation=True)),
        )
        for label, mutate in cases:
            with self.subTest(label=label), self.assertRaises(RuntimeError):
                report = self.main_report('initial')
                mutate(report)
                fixture.validate_quit_exit_report(self.root, 'initial', report, 0)
        with self.assertRaises(RuntimeError):
            fixture.validate_quit_exit_report(self.root, 'initial', self.main_report('initial'), 70)


class BasicBrowsingReportTests(unittest.TestCase):
    def report(self, checks):
        return dict(phase='initial', probeMode='basic-browsing', passed=True, checks=sorted(checks))

    def test_report_with_every_check_passes(self):
        fixture.validate_basic_browsing_report(self.report(fixture.BASIC_BROWSING_CHECKS), 'initial')

    def test_report_without_the_unsafe_navigation_check_is_rejected(self):
        checks = fixture.BASIC_BROWSING_CHECKS - {fixture.UNSAFE_NAVIGATION_CHECK}
        with self.assertRaisesRegex(RuntimeError, 'Basic browsing report'):
            fixture.validate_basic_browsing_report(self.report(checks), 'initial')

    def test_wrong_phase_mode_or_malformed_checks_are_rejected(self):
        report = self.report(fixture.BASIC_BROWSING_CHECKS)
        for bad in (dict(report, phase='restart'), dict(report, probeMode='other'),
                    dict(report, passed=False), dict(report, checks=report['checks'] + [{}]), None):
            with self.subTest(report=bad), self.assertRaises(RuntimeError):
                fixture.validate_basic_browsing_report(bad, 'initial')

if __name__ == '__main__':
    unittest.main()
