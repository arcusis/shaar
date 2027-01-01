# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import hashlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
import uuid
from unittest import mock
from urllib.parse import quote


spec = importlib.util.spec_from_file_location(
    'engine_fixture', Path(__file__).resolve().parents[2] / 'scripts/engine_fixture.py')
fixture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixture)


class LoopbackRequest:
    """Stands in for an accepted socket so handler tests need no listener or ephemeral port."""

    def __init__(self, raw_request):
        self.raw_request = raw_request
        self.sent = bytearray()

    def makefile(self, *_args, **_kwargs):
        return io.BytesIO(self.raw_request)

    def sendall(self, data):
        self.sent += data


def fixture_get(path):
    """Run one GET through the real fixture handler and return (status, body)."""
    request = LoopbackRequest(f'GET {path} HTTP/1.0\r\n\r\n'.encode())
    fixture.Fixture(request, ('127.0.0.1', 0), None)
    head, _, body = bytes(request.sent).partition(b'\r\n\r\n')
    return int(head.split()[1]), body


class PrivateWindowFixtureTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='arcusis-engine-probe-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.run_id = str(uuid.uuid4()).upper()

    def report(self, phase):
        return dict(phase=phase, passed=True, probeMode=fixture.PRIVATE_WINDOW_MODE,
                    privateWindowOnly=True, privateWindowProbe=True,
                    savedTabCapacityOnly=False, externalAppConsentOnly=False,
                    bitwardenStoreProbe=False,
                    localFixturesPassed=True, error=None, fixtureStage="normal-fixtures-complete",
                    checkCount=1, checks=["normal fixture completed"], exitCode=0)

    def evidence(self, phase):
        screenshot = b'\x89PNG\r\n\x1a\n' + f'product-{phase}-owned-window'.encode()
        renderer = b'\x89PNG\r\n\x1a\n' + f'renderer-product-{phase}-owned-tab'.encode()
        return dict(schema=1, mode=fixture.PRIVATE_WINDOW_MODE, phase=phase,
                    runID=self.run_id, passed=True,
                    checkCount=len(fixture.PRIVATE_WINDOW_CHECKS),
                    requiredCheckCount=len(fixture.PRIVATE_WINDOW_CHECKS),
                    checks={name: True for name in fixture.PRIVATE_WINDOW_CHECKS},
                    expectedFailures={},
                    historyEntryCount=1,
                    historyQuerySucceeded=True,
                    historyPathDigest='a' * 64,
                    workspaceSHA256='b' * 64,
                    productScreenshotSHA256=hashlib.sha256(screenshot).hexdigest(),
                    productRendererScreenshotSHA256=hashlib.sha256(renderer).hexdigest(),
                    productRendererCaptureOutcome='captured',
                    productRendererViewportAudit=dict(
                        allWindowsNativeWindowsAlive=True,
                        allTabsAttachedToHostView=True,
                        allWindowsDisplayOwnedWebContents=True,
                        visibleNativeViewportCount=1),
                    cleanup=dict(windowsRemaining=0, contextsRemaining=0, passed=True),
                    privateDiskArtifactAudit=dict(
                        passed=True, newFileCount=3,
                        privateUUIDMarker=self.run_id.lower(),
                        normalProfileUUIDMatches=[], privateUUIDMatches=[],
                        postCloseUUIDMatches=[],
                        baselineStage='after-normal-positive-controls'),
                    scope=fixture.PRIVATE_WINDOW_SCOPE)

    def write_phase(self, phase, evidence=None):
        (self.root / f'{phase}.json').write_text(json.dumps(self.report(phase)))
        value = evidence or self.evidence(phase)
        (self.root / f'{phase}-private-window.json').write_text(json.dumps(value))
        (self.root / f'{phase}-private-quit-diagnostic.json').write_text(
            json.dumps(dict(schema=1, scope='owned test diagnostic', stages=[])))
        screenshot = Path('build/private-window-evidence') / self.run_id / f'product-{phase}.png'
        screenshot.parent.mkdir(parents=True, exist_ok=True)
        screenshot.write_bytes(b'\x89PNG\r\n\x1a\n' + f'product-{phase}-owned-window'.encode())
        renderer = Path('build/private-window-evidence') / self.run_id / f'renderer-product-{phase}.png'
        renderer.write_bytes(b'\x89PNG\r\n\x1a\n' + f'renderer-product-{phase}-owned-tab'.encode())

    def test_flag_exclusive_and_child_arguments_preserve_phase(self):
        self.assertTrue(fixture.argument_parser().parse_args(['--private-window']).private_window)
        for other in ('--bitwarden', '--abrupt-restart', '--saved-tab-capacity',
                      '--external-app-consent'):
            with self.subTest(other=other), self.assertRaises(SystemExit):
                fixture.argument_parser().parse_args(['--private-window', other])
        for phase in ('initial', 'restart'):
            args = fixture.build_engine_probe_arguments(
                '/tmp/ShaarVerification', self.root, 'http://127.0.0.1:43123/account', phase,
                include_bitwarden=False, onboarding_control=False, abrupt=False,
                saved_tab_capacity=False, private_window=True,
                private_window_run_id=self.run_id)
            self.assertIn('--probe-private-window', args)
            self.assertEqual(args[args.index('--probe-private-window-run-id') + 1], self.run_id)
            self.assertEqual(args[args.index('--probe-phase') + 1], phase)
            self.assertNotIn('--probe-external-app-consent', args)

    def test_valid_report_binds_phase_checks_digest_and_cleanup(self):
        for phase in ('initial', 'restart'):
            self.write_phase(phase)
            fixture.validate_private_window_report(self.root, phase, self.report(phase))
        children = [dict(phase=phase, pid=100 + index, childExited=True,
                         processGroupAbsent=True)
                    for index, phase in enumerate(('initial', 'restart'))]
        result = fixture.record_private_window_summary(
            self.root, listener_closed=True, child_receipts=children,
            proof_directory=self.root / 'proof')
        self.assertTrue(result['passed'])
        self.assertEqual(result['mode'], fixture.PRIVATE_WINDOW_MODE)
        self.assertEqual([item['phase'] for item in result['phases']], ['initial', 'restart'])
        self.assertTrue(result['listenerClosed'])
        self.assertEqual(len(result['childProcesses']), 2)
        self.assertEqual(result['phases'][0]['requiredCheckCount'], len(fixture.PRIVATE_WINDOW_CHECKS))
        self.assertTrue((self.root / 'proof' / 'initial-private-quit-diagnostic.json').exists())
        self.assertTrue((self.root / 'proof' / 'renderer-product-initial.png').exists())
        self.assertTrue((self.root / 'proof' / 'private-window-summary.json').exists())
        for phase in ('initial', 'restart'):
            self.assertEqual(json.loads((self.root / 'proof' / f'{phase}.json').read_text()),
                             self.report(phase))

    def test_missing_private_report_names_the_probe_error(self):
        report = self.report('initial')
        report['passed'] = False
        report['error'] = 'store selects live normal Alpha WebContents before private fixture'
        with self.assertRaisesRegex(RuntimeError, 'store selects live normal Alpha WebContents'):
            fixture.validate_private_window_report(self.root, 'initial', report)

    def test_private_disk_artifact_leak_fails_evidence_validation(self):
        evidence = self.evidence('initial')
        evidence['privateDiskArtifactAudit']['privateUUIDMatches'] = [
            'Chromium/Default/Local Storage/leveldb/000003.log']
        (self.root / 'initial-private-window.json').write_text(json.dumps(evidence))
        with self.assertRaisesRegex(RuntimeError, 'failed or mismatched checks/cleanup'):
            fixture.validate_private_window_report(self.root, 'initial', self.report('initial'))

    def test_private_disk_audit_rejects_uuid_in_normal_profile(self):
        evidence = self.evidence('initial')
        evidence['privateDiskArtifactAudit']['normalProfileUUIDMatches'] = [
            'Chromium/Default/Session Storage/000003.log']
        (self.root / 'initial-private-window.json').write_text(json.dumps(evidence))
        with self.assertRaisesRegex(RuntimeError, 'failed or mismatched checks/cleanup'):
            fixture.validate_private_window_report(self.root, 'initial', self.report('initial'))

    def test_private_window_schema_includes_native_host_attachment_checks(self):
        self.assertIn('productPrivateHostRemainsAttachedAcrossTabs', fixture.PRIVATE_WINDOW_CHECKS)
        self.assertIn('productPrivateHostRemainsAttachedAfterTabClose', fixture.PRIVATE_WINDOW_CHECKS)

    def test_private_audio_requires_live_and_closed_handle_checks(self):
        for name in ('privateDuckingKeepsPageVolume', 'privateDuckingRejectsClosedWindow'):
            with self.subTest(name=name):
                self.assertIn(name, fixture.PRIVATE_WINDOW_CHECKS)
                evidence = self.evidence('initial')
                evidence['checks'][name] = False
                self.write_phase('initial', evidence)
                with self.assertRaises(RuntimeError):
                    fixture.validate_private_window_report(
                        self.root, 'initial', self.report('initial'))

    def test_private_disk_audit_requires_baseline_after_normal_controls(self):
        evidence = self.evidence('initial')
        evidence['privateDiskArtifactAudit'].pop('baselineStage')
        (self.root / 'initial-private-window.json').write_text(json.dumps(evidence))
        with self.assertRaisesRegex(RuntimeError, 'failed or mismatched checks/cleanup'):
            fixture.validate_private_window_report(self.root, 'initial', self.report('initial'))

    def test_failed_private_report_names_its_error(self):
        evidence = self.evidence('initial')
        evidence['passed'] = False
        evidence['error'] = 'Shaar native selection audit failed'
        (self.root / 'initial-private-window.json').write_text(json.dumps(evidence))
        report = self.report('initial')
        report['passed'] = False
        report['error'] = 'Shaar native selection audit failed'
        with self.assertRaisesRegex(RuntimeError, 'Shaar native selection audit failed'):
            fixture.validate_private_window_report(self.root, 'initial', report)

    def test_crashed_probe_keeps_main_and_private_failure_receipts(self):
        (self.root / 'initial.log').write_text('length_error was thrown in -fno-exceptions mode')
        (self.root / 'initial-private-window-stage.txt').write_text('private-document-load')
        fixture.ensure_private_failure_reports(self.root, 'initial', self.run_id, -6)
        main = json.loads((self.root / 'initial.json').read_text())
        private = json.loads((self.root / 'initial-private-window.json').read_text())
        self.assertFalse(main['passed'])
        self.assertFalse(private['passed'])
        self.assertEqual(private['runID'], self.run_id)
        self.assertIn('exit -6', private['error'])
        self.assertIn('length_error', private['error'])
        self.assertEqual(private['lastStage'], 'private-document-load')

    def test_summary_preserves_failing_observed_count_and_runs_both_phases(self):
        initial = self.evidence('initial')
        initial['checks'].pop('staleContextRejected')
        initial['checkCount'] = len(initial['checks'])
        initial['passed'] = False
        initial['requiredCheckCount'] = len(fixture.PRIVATE_WINDOW_CHECKS)
        restart = self.evidence('restart')
        self.write_phase('initial', initial)
        self.write_phase('restart', restart)
        children = [dict(phase=phase, pid=200 + index, childExited=True,
                         processGroupAbsent=True)
                    for index, phase in enumerate(('initial', 'restart'))]
        result = fixture.record_private_window_summary(
            self.root, listener_closed=True, child_receipts=children,
            proof_directory=self.root / 'proof')
        self.assertFalse(result['passed'])
        self.assertEqual(result['phases'][0]['checkCount'], len(fixture.PRIVATE_WINDOW_CHECKS) - 1)
        self.assertEqual(result['phases'][0]['requiredCheckCount'], len(fixture.PRIVATE_WINDOW_CHECKS))
        self.assertEqual([phase['phase'] for phase in result['phases']], ['initial', 'restart'])

    def test_missing_or_failed_main_report_is_rejected_and_redacted(self):
        children = [dict(phase=phase, childExited=True, processGroupAbsent=True)
                    for phase in ('initial', 'restart')]
        for phase in ('initial', 'restart'):
            for missing in (False, True):
                with self.subTest(phase=phase, missing=missing):
                    self.write_phase('initial')
                    self.write_phase('restart')
                    path = self.root / f'{phase}.json'
                    if missing:
                        path.unlink()
                    else:
                        report = self.report(phase)
                        report.update(passed=False, error='Engine probe timed out. secret host-identities.json',
                                      fixtureStage='NativeHost')
                        path.write_text(json.dumps(report))
                    proof = self.root / f'proof-{phase}-{missing}'
                    result = fixture.record_private_window_summary(
                        self.root, listener_closed=True, child_receipts=children,
                        proof_directory=proof)
                    self.assertFalse(result['passed'])
                    if not missing:
                        retained = json.loads((proof / f'{phase}.json').read_text())
                        self.assertEqual(retained['error'], 'timeout')
                        self.assertTrue(retained['hostIdentityError'])
                        self.assertEqual(retained['fixtureStage'], 'NativeHost')
                        self.assertNotIn('secret', json.dumps(retained))

    def test_listener_cleanup_probe_distinguishes_bound_port(self):
        import socket
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
            listener.bind(('127.0.0.1', 0))
            port = listener.getsockname()[1]
            self.assertFalse(fixture.verify_fixture_listener_closed(port))
        self.assertTrue(fixture.verify_fixture_listener_closed(port))

    def test_private_navigation_count_endpoint_reports_inflight_request(self):
        path = f'/account/private-window-{self.run_id.lower()}-slow'
        fixture.Fixture.private_navigation_requests.pop(path, None)
        self.assertEqual(fixture.Fixture.next_private_navigation_request(path), 1)
        status, body = fixture_get(f'/account/private-navigation-count?path={quote(path, safe="")}')
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body), {'path': path, 'count': 1})

    def test_nested_private_slow_route_counts_the_authored_request(self):
        path = f'/account/private-window-{self.run_id.lower()}-slow'
        fixture.Fixture.private_navigation_requests.pop(path, None)
        with mock.patch.object(fixture.time, 'sleep') as sleep:
            status, body = fixture_get(path)
        sleep.assert_called_once_with(1.5)
        self.assertEqual(status, 200)
        self.assertIn(b'data-private-request="1"', body)
        status, count_body = fixture_get(f'/account/private-navigation-count?path={quote(path, safe="")}')
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(count_body)['count'], 1)

    def test_schema_rejects_missing_check_failed_check_digest_and_cleanup(self):
        mutations = (
            lambda value: value['checks'].pop('staleContextRejected'),
            lambda value: value['checks'].__setitem__('closedWindowRejected', False),
            lambda value: value['checks'].pop('multipleTabsShareNativePrivateWindow'),
            lambda value: value['checks'].__setitem__('privateNavigationReloadBackForward', False),
            lambda value: value['checks'].__setitem__('privateCallbacksUseOwnersWithoutRegularContamination', False),
            lambda value: value['checks'].__setitem__('productNativeBeforeUnloadHandlerFired', False),
            lambda value: value['checks'].__setitem__('productNativeCDPHoldConfirmedPending', False),
            lambda value: value['checks'].__setitem__(
                'productFinalPrivateWindowCloseRequestedWhileQuitAndReleasedAfterConfirmation',
                False),
            lambda value: value['checks'].pop('privateTabCloseConfirmedAndStaleRejected'),
            lambda value: value['checks'].__setitem__('privateWindowCloseCallbackOwnerRouted', False),
            lambda value: value['checks'].__setitem__('normalFactoriesRejectPrivateIdentities', False),
            lambda value: value['checks'].pop('releaseWhileOwnedWindowRejected'),
            lambda value: value.__setitem__('runID', self.run_id.lower()),
            lambda value: value.__setitem__('checkCount', 1),
            lambda value: value.__setitem__('historyEntryCount', 0),
            lambda value: value.__setitem__('historyQuerySucceeded', False),
            lambda value: value.__setitem__('historyPathDigest', 'raw-path'),
            lambda value: value['cleanup'].__setitem__('windowsRemaining', 1),
            lambda value: value.__setitem__('productRendererScreenshotSHA256', 'raw-renderer'),
            lambda value: value['productRendererViewportAudit'].__setitem__('visibleNativeViewportCount', -1),
        )
        for mutate in mutations:
            evidence = self.evidence('initial')
            mutate(evidence)
            with self.subTest(mutation=mutate), self.assertRaises(RuntimeError):
                self.write_phase('initial', evidence)
                fixture.validate_private_window_report(
                    self.root, 'initial', self.report('initial'))

    def test_phase_mismatch_and_unknown_check_rejected(self):
        evidence = self.evidence('restart')
        evidence['checks']['unreviewed'] = True
        self.write_phase('initial', evidence)
        with self.assertRaises(RuntimeError):
            fixture.validate_private_window_report(self.root, 'initial', self.report('initial'))
        self.write_phase('initial')
        report = self.report('initial')
        report['exitCode'] = 1
        (self.root / 'initial.json').write_text(json.dumps(report))
        fixture.validate_private_window_report(self.root, 'initial', report)
        summary = fixture.record_private_window_summary(
            self.root, listener_closed=True, child_receipts=[], proof_directory=self.root / 'proof')
        self.assertTrue(summary['phases'][0]['passed'])
        self.assertFalse(summary['phases'][0]['overallFixturePassed'])
        self.assertFalse(summary['passed'])

    def test_second_private_tab_is_the_only_issue_417_expected_failure(self):
        evidence = self.evidence('initial')
        evidence['checks']['productSecondPrivateTabRenders'] = False
        evidence['expectedFailures'] = {
            'productSecondPrivateTabRenders':
                'Issue #417: second private tab may display a black page.'}
        self.write_phase('initial', evidence)
        fixture.validate_private_window_report(self.root, 'initial', self.report('initial'))

        for name in ('productFirstPrivateTabRenders', 'productThirdPrivateTabRenders'):
            evidence = self.evidence('initial')
            evidence['checks'][name] = False
            evidence['expectedFailures'] = {
                name: 'Issue #417: second private tab may display a black page.'}
            self.write_phase('initial', evidence)
            with self.subTest(name=name), self.assertRaises(RuntimeError):
                fixture.validate_private_window_report(
                    self.root, 'initial', self.report('initial'))

    def test_issue_417_expected_failure_cannot_be_declared_if_second_tab_passes(self):
        evidence = self.evidence('initial')
        evidence['expectedFailures'] = {
            'productSecondPrivateTabRenders':
                'Issue #417: second private tab may display a black page.'}
        self.write_phase('initial', evidence)
        with self.assertRaises(RuntimeError):
            fixture.validate_private_window_report(self.root, 'initial', self.report('initial'))


    def test_private_only_mode_requires_private_window_and_records_suite_mode(self):
        parsed = fixture.argument_parser().parse_args(["--private-window", "--private-only"])
        self.assertTrue(parsed.private_window)
        self.assertTrue(parsed.private_only)
        with self.assertRaises(SystemExit):
            fixture.main(["--private-only"])
        for phase in ("initial", "restart"):
            report = self.report(phase)
            report["privateWindowSuite"] = "private-only"
            (self.root / f"{phase}.json").write_text(json.dumps(report))
            (self.root / f"{phase}-private-window.json").write_text(json.dumps(self.evidence(phase)))
            (self.root / f"{phase}-private-quit-diagnostic.json").write_text(
                json.dumps(dict(schema=1, scope="owned test diagnostic", stages=[])))
            screenshot = Path("build/private-window-evidence") / self.run_id / f"product-{phase}.png"
            screenshot.parent.mkdir(parents=True, exist_ok=True)
            screenshot.write_bytes(b"\x89PNG\r\n\x1a\n" + f"product-{phase}-owned-window".encode())
            renderer = Path("build/private-window-evidence") / self.run_id / f"renderer-product-{phase}.png"
            renderer.write_bytes(b"\x89PNG\r\n\x1a\n" + f"renderer-product-{phase}-owned-tab".encode())
            fixture.validate_private_window_report(self.root, phase, report, private_only=True)
        bad_report = self.report("initial")
        bad_report["privateWindowSuite"] = "combined"
        with self.assertRaisesRegex(RuntimeError, "failed or mismatched checks/cleanup"):
            fixture.validate_private_window_report(self.root, "initial", bad_report, private_only=True)
        children = [dict(phase=phase, pid=100 + index, childExited=True, processGroupAbsent=True)
                    for index, phase in enumerate(("initial", "restart"))]
        summary = fixture.record_private_window_summary(
            self.root, listener_closed=True, child_receipts=children,
            proof_directory=self.root / "proof-private-only", private_only=True)
        self.assertTrue(summary["passed"])
        self.assertEqual(summary["privateSuiteMode"], "private-only")


if __name__ == '__main__':
    unittest.main()
