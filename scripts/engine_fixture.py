# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Run the real native engine against a disposable, authored local account fixture."""

import http.server
import importlib.util
from http.cookies import SimpleCookie
import argparse
import fcntl
import json
import hashlib
import math
import os
import plistlib
import re
from pathlib import Path
import random
import signal
import shutil
import sqlite3
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import uuid
import zlib
from urllib.parse import parse_qs, urlparse

VERIFICATION_APP = Path(os.environ.get(
    'SHAAR_VERIFICATION_APP', 'build/Shaar Verification.app'))
RELEASE_FEED = Path(__file__).resolve().with_name('release_feed.py')


def load_release_config():
    spec = importlib.util.spec_from_file_location('_release_feed_for_engine_fixture', RELEASE_FEED)
    module = importlib.util.module_from_spec(spec)
    # dataclasses resolve the module through sys.modules while the class body runs.
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module.load_config()


def require_verification_bundle_identity(app):
    """Refuse to launch a harness that macOS would treat as the installed Shaar."""
    config = load_release_config()
    try:
        identifier = plistlib.loads((app / 'Contents/Info.plist').read_bytes()).get('CFBundleIdentifier')
    except (OSError, plistlib.InvalidFileException, ValueError) as error:
        raise RuntimeError(f'Unreadable verification bundle Info.plist: {app}') from error
    if identifier == config.bundle_identifier:
        raise RuntimeError(f'Verification bundle carries the shipping identifier {identifier}; rebuild it')
    if identifier != config.verification_bundle_identifier:
        raise RuntimeError(
            f'Verification bundle identifier {identifier!r} is not {config.verification_bundle_identifier}')


def record_bitwarden_summary(root, control_only):
    summary_path = root / 'bitwarden-onboarding-summary.json'
    # A prior passing result must never survive a failed recomputation.
    summary_path.unlink(missing_ok=True)
    if type(control_only) is not bool:
        raise RuntimeError('Bitwarden control mode must be explicit')

    def read_report(path):
        try:
            report = json.loads(path.read_text())
        except json.JSONDecodeError as error:
            raise RuntimeError(f'Malformed Bitwarden report: {path.name}') from error
        if not isinstance(report, dict):
            raise RuntimeError(f'Bitwarden report must be a JSON object: {path.name}')
        return report

    observations = []
    for phase in ('initial', 'restart'):
        host = read_report(root / f'{phase}.json')
        vendor = read_report(root / f'{phase}-bitwarden.json')
        if (host.get('phase') != phase or vendor.get('phase') != phase
                or host.get('probeMode') not in ('full-fixture', 'bitwarden-only')
                or host.get('savedTabCapacityOnly') is not False
                or host.get('savedTabCapacityProbe') is not False
                or host.get('externalAppConsentOnly') is not False
                or host.get('externalAppConsentProbe') is not False
                or host.get('bitwardenStoreProbe') is not True
                or host.get('bitwardenOnboardingControl') is not control_only
                or vendor.get('controlOnly') is not control_only
                or type(host.get('passed')) is not bool
                or type(host.get('localFixturesPassed')) is not bool
                or type(vendor.get('passed')) is not bool
                or type(vendor.get('firstClickAcceptancePassed')) is not bool):
            raise RuntimeError('Bitwarden summary has missing or mismatched phase/mode evidence')
        for report in (host, vendor):
            checks = report.get('checks')
            error = report.get('error')
            if (not isinstance(checks, list) or not checks
                    or not all(isinstance(check, str) and check for check in checks)
                    or error is not None and (not isinstance(error, str) or not error)
                    or report['passed'] and error is not None):
                raise RuntimeError('Bitwarden summary has malformed check/error evidence')
        expected = vendor['passed'] and not control_only
        if vendor['firstClickAcceptancePassed'] is not expected:
            raise RuntimeError('Bitwarden control or failed phase claimed clean first-click acceptance')
        observations.append(dict(phase=phase, passed=host['passed'] and vendor['passed'],
                                 localFixturesPassed=host['localFixturesPassed']))
    summary = dict(schema=1, controlOnly=control_only, phases=observations,
                   firstClickAcceptancePassed=(not control_only and all(
                       p['passed'] and p['localFixturesPassed'] for p in observations)),
                   scope='Signed-out extension onboarding only. No account credentials tested.')
    payload = json.dumps(summary, indent=2)
    temporary_path = None
    try:
        with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=root,
                                         prefix='.bitwarden-onboarding-summary-',
                                         suffix='.tmp', delete=False) as temporary:
            temporary_path = Path(temporary.name)
            temporary.write(payload)
            temporary.flush()
            os.fsync(temporary.fileno())
        os.replace(temporary_path, summary_path)
    finally:
        if temporary_path is not None:
            temporary_path.unlink(missing_ok=True)
    return summary


def require_marked_probe_root(root, purpose):
    """Return the canonical root only when this runner created and marked it."""
    canonical = root.resolve()
    allowed_parents = {Path(tempfile.gettempdir()).resolve(), Path("/tmp").resolve()}
    runner_temp = os.environ.get("RUNNER_TEMP")
    if runner_temp:
        allowed_parents.add(Path(runner_temp).resolve())
    if (canonical.parent not in allowed_parents
            or not canonical.name.startswith('arcusis-engine-probe-')
            or (canonical / '.arcusis-probe').read_text() != 'arcusis-engine-probe-v1\n'):
        raise RuntimeError(f'{purpose} requires a marked disposable probe root')
    return canonical


def validate_host_lock_checkpoint(root, ready, pid, phase):
    canonical = require_marked_probe_root(root, 'Host lock verification')
    if (not isinstance(ready, dict) or type(ready.get('schema')) is not int or ready['schema'] != 1
            or type(ready.get('pid')) is not int or ready['pid'] != pid or pid <= 1
            or ready.get('phase') != phase or phase not in ('initial', 'restart')
            or ready.get('lockFile') != 'host-workspace/workspace.lock'
            or not isinstance(ready.get('token'), str)):
        raise RuntimeError('Invalid or foreign host lock checkpoint')
    try:
        if str(uuid.UUID(ready['token'])).upper() != ready['token']:
            raise ValueError('noncanonical token')
    except ValueError as error:
        raise RuntimeError('Invalid host lock token') from error
    path = canonical / 'host-workspace/workspace.lock'
    if path.is_symlink() or path.resolve(strict=True).parent != canonical / 'host-workspace':
        raise RuntimeError('Host lock file escaped its disposable directory')
    return path


def verify_host_lock_if_ready(root, pid, phase):
    ready_file = root / f'{phase}-host-lock-ready.json'
    receipt = root / f'{phase}-host-lock-receipt.json'
    if not ready_file.exists() or receipt.exists():
        return
    ready = json.loads(ready_file.read_text())
    path = validate_host_lock_checkpoint(root, ready, pid, phase)
    descriptor = os.open(path, os.O_RDWR | os.O_NOFOLLOW)
    try:
        status = os.fstat(descriptor)
        if status.st_nlink != 1 or status.st_uid != os.getuid():
            raise RuntimeError('Invalid host lock file ownership')
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            pass
        else:
            fcntl.flock(descriptor, fcntl.LOCK_UN)
            raise RuntimeError('Another process acquired the active workspace lock')
    finally:
        os.close(descriptor)
    temporary = receipt.with_suffix('.tmp')
    temporary.write_text(json.dumps(dict(schema=1, blocked=True, pid=pid, parentPID=os.getpid(),
                                       phase=phase, token=ready['token'], lockFile=ready['lockFile'])))
    os.replace(temporary, receipt)


def probe_timeout(seconds):
    """Stretch a probe deadline on slower machines; SHAAR_PROBE_TIMEOUT_SCALE is at least 1."""
    try:
        scale = float(os.environ.get('SHAAR_PROBE_TIMEOUT_SCALE', '1'))
    except ValueError:
        scale = 1.0
    return seconds * max(1.0, scale)


def wait_for_probe(process, root, phase, timeout):
    timeout = probe_timeout(timeout)
    deadline = time.monotonic() + timeout
    while process.poll() is None:
        verify_host_lock_if_ready(root, process.pid, phase)
        if time.monotonic() >= deadline:
            raise subprocess.TimeoutExpired(process.args, timeout)
        time.sleep(0.05)
    return process.wait()


def validate_abrupt_checkpoint(root, ready, pid):
    """Bind the fault checkpoint to this parent's child and its marked temporary files."""
    canonical = require_marked_probe_root(root, 'Abrupt termination')
    if (not isinstance(ready, dict) or type(ready.get('schema')) is not int or ready['schema'] != 1
            or ready.get('ready') is not True or ready.get('localFixturesPassed') is not True
            or ready.get('phase') != 'initial' or type(ready.get('pid')) is not int
            or ready['pid'] != pid or pid <= 1
            or ready.get('expectedSnapshot') != 'pre-abrupt-session.json'
            or not isinstance(ready.get('checks'), list) or not ready['checks']
            or not all(isinstance(check, str) and check for check in ready['checks'])
            or not isinstance(ready.get('chromiumVersion'), str) or not ready['chromiumVersion']):
        raise RuntimeError('Invalid or foreign abrupt-termination checkpoint')
    files = [canonical / 'session.json', canonical / 'pre-abrupt-session.json']
    if any(path.is_symlink() or path.resolve(strict=True).parent != canonical for path in files):
        raise RuntimeError('Abrupt checkpoint files must belong to the disposable root')
    saved, expected = (path.read_bytes() for path in files)
    if saved != expected:
        raise RuntimeError('Session changed after the abrupt checkpoint')
    # Native startup performs full BrowserSession validation; reject non-object snapshots here too.
    if not isinstance(json.loads(expected), dict):
        raise RuntimeError('Invalid abrupt session snapshot')
    return saved


def process_group_exists(pgid):
    # macOS can reject killpg(..., 0) after SIGKILL. Observe groups without sending a signal.
    result = subprocess.run(['ps', '-axo', 'pgid='], capture_output=True, text=True, check=True, timeout=5)
    groups = {int(value) for value in result.stdout.split()}
    if os.getpgrp() not in groups:
        raise RuntimeError('Process inventory does not include the observer')
    return pgid in groups


def terminate_at_checkpoint(process, root, timeout, settle_seconds=0):
    """SIGKILL only the new process group created for this disposable native probe."""
    checkpoint = root / 'ready-for-abrupt-termination.json'
    deadline = time.monotonic() + probe_timeout(timeout)
    while process.poll() is None:
        verify_host_lock_if_ready(root, process.pid, 'initial')
        if checkpoint.exists():
            ready = json.loads(checkpoint.read_text())
            before = validate_abrupt_checkpoint(root, ready, process.pid)
            if os.getpgid(process.pid) != process.pid:
                raise RuntimeError('Probe does not own a separate process group')
            if not process_group_exists(process.pid):
                raise RuntimeError('Disposable process group is not observable before termination')
            if settle_seconds:
                print(f'CONTROL ONLY: idle {settle_seconds}s before SIGKILL; strict recovery acceptance is not evaluated', flush=True)
                time.sleep(settle_seconds)
                if process.poll() is not None or os.getpgid(process.pid) != process.pid:
                    raise RuntimeError('Probe ended or ownership changed during settled control')
                if validate_abrupt_checkpoint(root, ready, process.pid) != before:
                    raise RuntimeError('Session changed during settled control')
            print('initial: checkpoint ready; sending SIGKILL to disposable probe group', flush=True)
            os.killpg(process.pid, signal.SIGKILL)
            code = process.wait(timeout=10)
            if code != -signal.SIGKILL:
                raise RuntimeError(f'Unexpected abrupt termination exit: {code}')
            group_deadline = time.monotonic() + 10
            while process_group_exists(process.pid):
                if time.monotonic() >= group_deadline:
                    raise RuntimeError('Disposable probe group did not finish terminating')
                time.sleep(0.05)
            after = (root / 'session.json').read_bytes()
            if before != after:
                raise RuntimeError('Saved session changed during abrupt termination')
            receipt = {
                'passed': True, 'pid': process.pid, 'signal': 'SIGKILL', 'exitCode': code,
                'processGroupAbsentAfterKill': True,
                'controlOnly': settle_seconds != 0, 'idleBeforeKillSeconds': settle_seconds,
                'sessionSHA256Before': hashlib.sha256(before).hexdigest(),
                'sessionSHA256After': hashlib.sha256(after).hexdigest(),
                'chromiumVersion': ready['chromiumVersion'], 'checks': ready['checks'],
                'scope': ('Settled diagnostic control. The idle interval may allow pending engine writes to commit; this does not establish strict abrupt-restart acceptance.'
                          if settle_seconds else 'Fault delivery after completed fixture saves. Recovery is evaluated separately by restart.json. No graceful quit or final cookie-drain delay occurred.'),
            }
            (root / 'abrupt-termination.json').write_text(json.dumps(receipt, indent=2, sort_keys=True) + '\n')
            print(f'initial: {len(ready["checks"])} checks before SIGKILL; saved session bytes intact', flush=True)
            return
        if time.monotonic() >= deadline:
            raise RuntimeError('Timed out waiting for abrupt-termination checkpoint')
        time.sleep(0.05)
    raise RuntimeError(f'Probe exited before abrupt-termination checkpoint ({process.returncode})')


SESSION_RECOVERY_MODE = 'session-recovery-only'
SESSION_RECOVERY_READY = 'session-recovery-ready.json'
SESSION_RECOVERY_RECEIPT = 'session-recovery-kill.json'
# The probe keeps writing snapshots throughout this interval. Vary where SIGKILL lands in a save.
SESSION_RECOVERY_KILL_DELAY_SECONDS = (1.0, 1.5)


def validate_session_recovery_checkpoint(root, ready, pid):
    require_marked_probe_root(root, 'Session recovery')
    if (not isinstance(ready, dict) or type(ready.get('schema')) is not int or ready['schema'] != 1
            or ready.get('ready') is not True or ready.get('phase') != 'initial'
            or ready.get('mode') != SESSION_RECOVERY_MODE
            or type(ready.get('pid')) is not int or ready['pid'] != pid or pid <= 1
            or ready.get('expectedSnapshot') != 'session-recovery-expected.json'
            or ready.get('workspaceFile') != 'session-recovery-workspace.json'
            or not isinstance(ready.get('checks'), list) or not ready['checks']
            or not all(isinstance(check, str) and check for check in ready['checks'])
            or not isinstance(ready.get('chromiumVersion'), str) or not ready['chromiumVersion']):
        raise RuntimeError('Invalid or foreign session-recovery checkpoint')
    return ready


def wait_for_process_group_exit(pgid, seconds):
    deadline = time.monotonic() + seconds
    while process_group_exists(pgid):
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.05)
    return True


def session_helper_pids(pid):
    """Only the probe's own children, including helpers that start a new process group."""
    listing = subprocess.run(['ps', '-axo', 'pid=,ppid='], capture_output=True, text=True, check=True, timeout=5)
    parents = dict(map(int, line.split()) for line in listing.stdout.splitlines())
    if pid not in parents:
        raise RuntimeError(f'Session-recovery probe PID {pid} missing from process inventory')
    return {child for child, parent in parents.items() if parent == pid}


def wait_for_session_helpers(process, deadline):
    """A renderer can still need its parent to initialize its sandbox after the checkpoint (#4486)."""
    started = time.monotonic()
    helpers = session_helper_pids(process.pid)
    while True:
        delay = random.uniform(*SESSION_RECOVERY_KILL_DELAY_SECONDS)
        if time.monotonic() + delay > deadline:
            raise RuntimeError('Timed out waiting for session-recovery helpers to finish launching')
        time.sleep(delay)
        current = session_helper_pids(process.pid)
        if process.poll() is not None:
            raise RuntimeError(f'Probe exited before SIGKILL ({process.returncode})')
        # If a helper appeared during the delay, give it a full interval with its parent alive.
        if current <= helpers:
            return time.monotonic() - started
        helpers = current


def kill_during_session_saves(process, root, timeout):
    """SIGKILL the exact probe PID while it is still writing workspace snapshots."""
    checkpoint = root / SESSION_RECOVERY_READY
    deadline = time.monotonic() + probe_timeout(timeout)
    while process.poll() is None:
        if checkpoint.exists():
            ready = validate_session_recovery_checkpoint(
                root, json.loads(checkpoint.read_text()), process.pid)
            delay = wait_for_session_helpers(process, deadline)
            print(f'initial: sending SIGKILL to probe PID {process.pid} after {delay:.3f}s of saves', flush=True)
            os.kill(process.pid, signal.SIGKILL)
            code = process.wait(timeout=10)
            if code != -signal.SIGKILL:
                raise RuntimeError(f'Unexpected session-recovery termination exit: {code}')
            # Engine helpers exit when their browser process dies; only this probe's own group is cleaned up.
            helpers_exited = wait_for_process_group_exit(process.pid, 10)
            if not helpers_exited:
                signal_probe(process, signal.SIGKILL)
            receipt = {
                'schema': 1, 'mode': SESSION_RECOVERY_MODE, 'passed': True, 'pid': process.pid,
                'signal': 'SIGKILL', 'exitCode': code, 'secondsAfterCheckpoint': round(delay, 3),
                'helpersExitedAfterKill': helpers_exited,
                'chromiumVersion': ready['chromiumVersion'], 'checks': ready['checks'],
                'scope': 'SIGKILL of the exact probe PID while snapshots were still being written. Recovery is evaluated by restart.json.',
            }
            (root / SESSION_RECOVERY_RECEIPT).write_text(json.dumps(receipt, indent=2, sort_keys=True) + '\n')
            return receipt
        if time.monotonic() >= deadline:
            raise RuntimeError('Timed out waiting for session-recovery checkpoint')
        time.sleep(0.05)
    raise RuntimeError(f'Probe exited before session-recovery checkpoint ({process.returncode})')


def validate_basic_browsing_report(report, phase):
    """Every basic-browsing report, CI's included, must carry each check, the unsafe-scheme one too."""
    checks = report.get('checks') if isinstance(report, dict) else None
    if (not isinstance(report, dict) or report.get('phase') != phase
            or report.get('probeMode') != 'basic-browsing' or report.get('passed') is not True
            or not isinstance(checks, list)
            or any(not isinstance(check, str) or not check for check in checks)
            or not BASIC_BROWSING_CHECKS.issubset(checks)):
        raise RuntimeError('Basic browsing report has wrong phase, mode, or check evidence')


def validate_session_recovery_report(report, phase):
    if (not isinstance(report, dict) or report.get('phase') != phase
            or report.get('probeMode') != SESSION_RECOVERY_MODE
            or report.get('sessionRecoveryOnly') is not True
            or report.get('savedTabCapacityOnly') is not False
            or report.get('externalAppConsentOnly') is not False
            or report.get('privateWindowOnly') is not False
            or report.get('abruptRecoveryProbe') is not False):
        raise RuntimeError('Session recovery report has wrong phase or mode')


def record_session_recovery_summary(root):
    """Derive acceptance from the kill receipt and the restart report without modifying either."""
    receipt = json.loads((root / SESSION_RECOVERY_RECEIPT).read_text())
    restart = json.loads((root / 'restart.json').read_text())
    validate_session_recovery_report(restart, 'restart')
    killed = (receipt.get('mode') == SESSION_RECOVERY_MODE and receipt.get('passed') is True
              and receipt.get('exitCode') == -signal.SIGKILL)
    summary = {
        'schema': 1, 'mode': SESSION_RECOVERY_MODE, 'faultInjected': killed,
        'restartPassed': restart.get('passed') is True,
        'passed': killed and restart.get('passed') is True,
        'restartChecks': restart.get('checks', []), 'error': restart.get('error'),
        'sourceReports': [SESSION_RECOVERY_RECEIPT, 'restart.json'],
    }
    (root / 'session-recovery-summary.json').write_text(json.dumps(summary, indent=2, sort_keys=True) + '\n')
    return summary


def signal_probe(process, requested_signal):
    try:
        print(f'Signaling owned probe PID {process.pid}: {requested_signal.name}', flush=True)
        process.send_signal(requested_signal)
    except ProcessLookupError:
        pass


def record_abrupt_summary(root, control_only):
    """Derive acceptance without modifying either raw child report or fault receipt."""
    receipt = json.loads((root / 'abrupt-termination.json').read_text())
    restart = json.loads((root / 'restart.json').read_text())
    initial = json.loads((root / 'initial.json').read_text())
    if (initial.get('probeMode') != 'full-fixture'
            or initial.get('externalAppConsentOnly') is not False
            or initial.get('externalAppConsentProbe') is not False
            or restart.get('probeMode') != 'full-fixture'
            or restart.get('savedTabCapacityOnly') is not False
            or restart.get('savedTabCapacityProbe') is not False
            or restart.get('externalAppConsentOnly') is not False
            or restart.get('externalAppConsentProbe') is not False):
        raise RuntimeError('Abrupt summary requires full-fixture restart evidence')
    if (receipt.get('passed') is not True or receipt.get('exitCode') != -signal.SIGKILL
            or receipt.get('processGroupAbsentAfterKill') is not True
            or receipt.get('controlOnly', False) is not control_only
            or not isinstance(receipt.get('sessionSHA256Before'), str)
            or len(receipt['sessionSHA256Before']) != 64
            or receipt['sessionSHA256Before'] != receipt.get('sessionSHA256After')):
        raise RuntimeError('Abrupt fault receipt does not match the requested test mode')
    verified_recovery = (restart.get('phase') == 'restart'
                         and restart.get('abruptRecoveryProbe') is True
                         and restart.get('bitwardenStoreProbe') is False
                         and restart.get('localFixturesPassed') is True)
    if restart.get('passed') is True and not verified_recovery:
        raise RuntimeError('Successful restart report lacks abrupt-recovery context')
    summary = {
        'schema': 1, 'controlOnly': control_only, 'faultInjected': True,
        'restartPassed': restart.get('passed') is True,
        'recoveryModeVerified': verified_recovery,
        'strictAcceptancePassed': not control_only and verified_recovery and restart.get('passed') is True,
        'error': restart.get('error'),
        'sourceReports': ['abrupt-termination.json', 'restart.json'],
        'scope': 'Derived acceptance summary. Raw reports remain unchanged. A settled control never passes strict acceptance.',
    }
    (root / 'abrupt-recovery-summary.json').write_text(json.dumps(summary, indent=2, sort_keys=True) + '\n')
    return summary


def stop_probe(process):
    if process.poll() is not None:
        return
    signal_probe(process, signal.SIGTERM)
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        signal_probe(process, signal.SIGKILL)
        process.wait(timeout=10)


# Stands in for the Chrome Web Store, which fixes its body minimum width at 1280 px.
WEB_STORE_FIT_PAGE = b"""<!doctype html><html data-arcusis-fixture="web-store-fit"><meta charset="utf-8">
<title>Web Store fit fixture</title>
<style>body{margin:0;min-width:1280px;font:18px system-ui}</style>
<p>Fixed minimum width, like the Chrome Web Store.</p></html>"""

STALL_RELEASE = threading.Event()
STALL_SECONDS = 120
SW_LOCK = threading.Lock()
SW_GENERATION = 1


def inspector_service_worker_body():
    with SW_LOCK:
        generation = SW_GENERATION
    return (
        f"// shaar-sw {generation}\n"
        "self.addEventListener('install', (event) => { self.skipWaiting(); });\n"
        "self.addEventListener('activate', (event) => { event.waitUntil(self.clients.claim()); });\n"
    ).encode('utf-8')


def bump_inspector_service_worker():
    global SW_GENERATION
    with SW_LOCK:
        SW_GENERATION += 1
        return SW_GENERATION


SCALE_SOURCE_BYTES = 5 * 1024 * 1024
_SCALE_SOURCE_BODY = None


def scale_source_body():
    """A comment-only script of exactly 5 MiB. The phase 2 route caps bodies at 1 MiB."""
    global _SCALE_SOURCE_BODY
    if _SCALE_SOURCE_BODY is None:
        prefix = b'/* shaar-scale-source\n'
        suffix = b'\nshaar-scale-end */\n'
        padding = SCALE_SOURCE_BYTES - len(prefix) - len(suffix)
        _SCALE_SOURCE_BODY = prefix + (b'x' * padding) + suffix
    return _SCALE_SOURCE_BODY


# A silent canvas stream: no network or audio device. The handlers log each Media Session
# action so the probe can confirm what reached the page. The clip is a 40 second silent
# WebM loaded as a blob, so it has a duration to skip within.
MEDIA_SESSION_PAGE = b"""<!doctype html><html data-arcusis-fixture="media"><meta charset="utf-8">
<title>Media session fixture</title>
<canvas id="canvas" width="320" height="180"></canvas>
<video id="video" width="320" height="180" playsinline></video>
<video id="clip" width="320" height="180" playsinline loop></video>
<script>
const canvas=document.getElementById('canvas'),video=document.getElementById('video');
const context=canvas.getContext('2d');let hue=0;
setInterval(()=>{context.fillStyle=`hsl(${hue=(hue+9)%360} 60% 50%)`;context.fillRect(0,0,320,180);},50);
video.srcObject=canvas.captureStream(20);
fetch('/media-clip.webm').then(r=>r.blob()).then(b=>{document.getElementById('clip').src=URL.createObjectURL(b);});
window.arcusisMediaLog=[];
navigator.mediaSession.metadata=new MediaMetadata({title:'Fixture Song',artist:'Fixture Artist',
  album:'Fixture Album',artwork:[{src:'/favicon-initial.png',sizes:'64x48',type:'image/png'}]});
for(const action of ['play','pause','previoustrack','nexttrack']){
  navigator.mediaSession.setActionHandler(action,()=>{window.arcusisMediaLog.push(action);
    if(action==='play')video.play();if(action==='pause')video.pause();});
}
window.arcusisMediaReady=true;
</script></html>"""

PAGE_CSP = "default-src 'none'; img-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self' http://trackertest.org:* http://localhost:*"
INSPECTOR_TOOLS_CSP = (
    PAGE_CSP.replace("script-src 'unsafe-inline'", "script-src 'self' 'unsafe-inline'")
    .replace("style-src 'unsafe-inline'", "style-src 'self' 'unsafe-inline'")
    + "; worker-src 'self'"
)
MEDIA_SESSION_CSP = PAGE_CSP + "; media-src blob:"
FRAMEWORK_COMPONENT_FILES = {
    "/framework-components/react": "react.html",
    "/framework-components/react.js": "react.js",
    "/framework-components/vue": "vue.html",
    "/framework-components/vue.js": "vue.js",
    "/framework-components/angular": "angular.html",
    "/framework-components/angular.js": "angular.js",
    "/framework-components/plain": "plain.html",
}
MEDIA_CLIP = Path(__file__).resolve().parent.parent / 'Tests/Fixtures/Media/seekable-clip.webm'


class Fixture(http.server.BaseHTTPRequestHandler):
    cross_site_origin = None
    private_navigation_requests = {}
    private_navigation_requests_lock = threading.Lock()

    @classmethod
    def next_private_navigation_request(cls, path):
        with cls.private_navigation_requests_lock:
            request = cls.private_navigation_requests.get(path, 0) + 1
            cls.private_navigation_requests[path] = request
            return request

    def do_GET(self):
        request_url = urlparse(self.path)
        path = request_url.path
        route = path.rsplit('/', 1)[-1]
        if path.endswith('/private-navigation-count'):
            target = parse_qs(request_url.query).get('path', [''])[0]
            with self.private_navigation_requests_lock:
                count = self.private_navigation_requests.get(target, 0)
            body = json.dumps({'path': target, 'count': count}).encode()
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if route.startswith('private-window-') and route.endswith('-slow'):
            request = self.next_private_navigation_request(path)
            time.sleep(1.5)
            body = (f'<!doctype html><html data-arcusis-fixture="v1" '
                    f'data-private-request="{request}"><meta charset="utf-8">'
                    '<title>Private provisional navigation</title>'
                    '<script>window.arcusisInstance=crypto.randomUUID()</script></html>').encode()
            self.html(body)
            return
        if path == '/cross-site-a':
            destination = f'{self.cross_site_origin}/cross-site-b'
            self.html(f'''<!doctype html><meta charset="utf-8"><title>Origin A</title>
<a id="plain" href="{destination}">Plain link</a>
<a id="blank" target="_blank" href="{destination}" onclick="document.documentElement.dataset.clicked='blank';document.documentElement.dataset.trusted=String(event.isTrusted)">New tab link</a>
<button id="popup" onclick="document.documentElement.dataset.clicked='popup';document.documentElement.dataset.trusted=String(event.isTrusted);window.open('{destination}', '_blank')">Open window</button>'''.encode(),
                      csp="default-src 'self'; script-src 'unsafe-inline'")
            return
        if path == '/cross-site-b':
            self.html(b'<!doctype html><meta charset="utf-8"><title>Origin B</title><main id="destination">Cross-site destination loaded</main>')
            return
        if path == '/devmode-next':
            self.html(b'<!doctype html><title>Next fixture</title><div id="__next"></div><script src="/_next/static/chunk.js"></script>',
                      csp=PAGE_CSP.replace("script-src 'unsafe-inline'", "script-src 'self' 'unsafe-inline'"))
            return
        if path == '/devmode-vite':
            self.html(b'<!doctype html><title>Vite fixture</title><script type="module" src="/@vite/client"></script>',
                      csp=PAGE_CSP.replace("script-src 'unsafe-inline'", "script-src 'self' 'unsafe-inline'"))
            return
        if path in ('/_next/static/chunk.js', '/@vite/client'):
            self.send_response(200)
            self.send_header('Content-Type', 'text/javascript')
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        if path in FRAMEWORK_COMPONENT_FILES:
            self.framework_component(FRAMEWORK_COMPONENT_FILES[path])
            return
        if path == '/stall':
            STALL_RELEASE.wait(STALL_SECONDS)
            self.html(b'<!doctype html><title>Stalled fixture</title>')
            return
        if path == '/inspector-echo-header':
            body = self.headers.get('X-Shaar-Probe', '').encode('ascii')
            self.send_response(200)
            self.send_header('Content-Type', 'text/plain')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path == '/scale-source.js':
            body = scale_source_body()
            self.send_response(200)
            self.send_header('Content-Type', 'text/javascript; charset=utf-8')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path == '/shaar-issues-missing':
            self.send_error(404, 'Shaar issues fixture')
            return
        if path == '/shaar-css-overview.css':
            self.stylesheet(b""".shaar-overview {
  color: #5b21b6;
  background-color: rgb(91, 33, 182);
  font-family: "Shaar Overview", Georgia;
}
@media (min-width: 840px) {
  .shaar-overview { outline-color: #5b21b6; }
}
""")
            return
        if path == '/shaar-css-empty.css':
            self.stylesheet(b"""/* This sheet contributes nothing. */
div { display: block; }
""")
            return
        if path == '/profile-privacy-cache':
            body = str(time.time_ns()).encode('ascii')
            self.send_response(200)
            self.send_header('Content-Type', 'text/plain')
            self.send_header('Cache-Control', 'public, max-age=3600, immutable')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path in ('/inspector-ai', '/inspector-ai/second'):
            self.html(b"""<!doctype html><html><meta charset="utf-8"><meta name="generator" content="Inspector AI fixture"><title>Inspector AI copy</title>
<style>body{font:16px Arial;margin:24px;color:#172033;background:white}main{padding:20px;border:1px solid #ddd;width:340px}button{font:16px Arial;padding:10px;background:#2563eb;color:white}input,textarea,select{display:block;width:230px;height:32px;margin:12px 0}</style>
<main id="ai-card"><h1>Review the account card</h1><button id="ai-save" aria-label="Save changes">Save changes</button><input id="ai-password" type="password" value="password-private-fixture"><input id="ai-input" value="input-private-fixture"><textarea id="ai-textarea">textarea-private-fixture</textarea><select id="ai-select"><option selected value="option-private-fixture">selected-private-fixture</option></select><p>Public nearby context.</p></main></html>""")
            return
        if path == '/inspector-ai-failure':
            self.send_error(503, 'Inspector AI fixture error')
            return
        if path == '/inspector-viewports':
            self.html(b"""<!doctype html><html><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Viewport sync fixture</title>
<style>html,body{margin:0;background:#1d4ed8}#marker{height:220px;background:#f8fafc}.band{height:720px}</style>
<div id="marker"></div>
<div class="band" style="background:#f59e0b"></div>
<div class="band" style="background:#10b981"></div>
<div class="band" style="background:#111827"></div>
<script>document.addEventListener('click',function(){document.getElementById('marker').style.background='#dc2626'});
document.addEventListener('wheel',function(){document.getElementById('marker').style.background='#7c3aed'});</script></html>""")
            return
        if path == '/inspector-sw.js':
            body = inspector_service_worker_body()
            self.send_response(200)
            self.send_header('Content-Type', 'text/javascript; charset=utf-8')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Service-Worker-Allowed', '/')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path == '/inspector-sw-bump':
            body = str(bump_inspector_service_worker()).encode('ascii')
            self.send_response(200)
            self.send_header('Content-Type', 'text/plain; charset=utf-8')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if path == '/inspector-source-sample.js':
            body = b'function shaarSample(){const value={"probe":true,"count":2};return value.count;}\nfunction shaarThrowForSources(){console.error(new Error(\'shaar-source-jump\'));}\n'
            self.send_response(200)
            self.send_header('Content-Type', 'text/javascript; charset=utf-8')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path == '/inspector-tools':
            self.html(b"""<!doctype html><html data-page-tools-fixture="v1"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta name="generator" content="Inspector fixture">
<title>Page tools fixture</title><link rel="stylesheet" href="/shaar-css-overview.css"><link rel="stylesheet" href="/shaar-css-empty.css"><style>body{font:18px Arial;padding:32px;background:white;color:#172033}button{padding:14px}#shift{padding:20px;padding-top:env(safe-area-inset-top);background:#eef2ff}</style>
<h1>Measure the real page.</h1><button id="performance-input" onclick="window.clicked=(window.clicked||0)+1;const start=performance.now();while(performance.now()-start&lt;80){}">Save changes</button><div id="shift">Stable content</div><input id="private-fixture" type="password" value="password-private-fixture">
<script src="/inspector-source-sample.js"></script>
<script>window.originalFetch=fetch;window.originalConsoleError=console.error;localStorage.setItem('inspector-key','original');sessionStorage.setItem('session-key','session-original');console.error('page-tools-document-start');window.__shaarRunLongTask=function(){return new Promise(function(resolve){setTimeout(function(){var start=performance.now();while(performance.now()-start<80){}setTimeout(function(){resolve('ran');},0);},0);});};
(async()=>{try{const db=await new Promise((resolve,reject)=>{const request=indexedDB.open('shaar-notes',1);request.onupgradeneeded=()=>{request.result.createObjectStore('entries');};request.onsuccess=()=>resolve(request.result);request.onerror=()=>reject(request.error);});const tx=db.transaction('entries','readwrite');const store=tx.objectStore('entries');for(let i=0;i!==60;i+=1){const id=String(i).padStart(3,'0');store.put('value-'+id,'id-'+id);}await new Promise((resolve,reject)=>{tx.oncomplete=resolve;tx.onerror=()=>reject(tx.error);});const cache=await caches.open('shaar-app');await cache.put('/inspector-cached.txt',new Response('shaar-cached-body',{status:200,headers:{'Content-Type':'text/plain'}}));window.shaarApplicationReady=true;}catch(error){window.shaarApplicationError=String(error);}})();
</script></html>""", csp=INSPECTOR_TOOLS_CSP, cookie='inspector-http-only=original; Path=/; HttpOnly; SameSite=Lax')
            return
        if path == '/inspector-slow':
            time.sleep(0.15)
            self.html(b'<p>Slow authored resource</p>' + b'x' * 4096)
            return
        if path == '/inspector-frameworks.js':
            source = Path(__file__).resolve().parents[1] / 'ThirdParty/InspectorFixtures'
            body = (source / 'frameworks.js').read_bytes()
            pin = json.loads((source / 'pin.json').read_text())
            if hashlib.sha256(body).hexdigest() != pin['sha256']['frameworks.js']:
                self.send_error(500, 'Inspector fixture hash mismatch')
                return
            self.send_response(200)
            self.send_header('Content-Type', 'text/javascript; charset=utf-8')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path in {'/inspector-source/ReactCounter.jsx', '/inspector-source/vue.js', '/inspector-source/InspectorCounter.svelte'}:
            source = Path(__file__).resolve().parents[1] / 'Tests/InspectorContractTests/fixtures' / Path(path).name
            body = source.read_bytes()
            self.send_response(200)
            self.send_header('Content-Type', 'text/plain; charset=utf-8')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path == '/inspector-components':
            self.html(b"""<!doctype html><html><meta charset="utf-8"><title>Inspector component fixture</title>
<style>body{font:16px/1.5 Arial,sans-serif;margin:0;padding:32px;background:#fff;color:#111827}main{display:grid;gap:20px}button{font:600 16px/24px Arial;padding:10px 20px;border:1px solid #1e40af;border-radius:6px;background:#2563eb;color:white}img{width:128px;height:96px;image-rendering:pixelated}svg{width:120px;height:60px}</style>
<h1>Runtime component contracts</h1><main><div id="react-root"></div><div id="vue-root"></div><div id="svelte-root"></div>
<img id="asset" src="/favicon-initial.png" alt="Fixture artwork"><img id="missing-alt" src="/favicon-restart.png">
<svg id="vector" viewBox="0 0 120 60" role="img" aria-label="Fixture vector"><rect width="120" height="60" fill="#2563eb"/></svg>
<button id="unnamed" aria-label=""><svg width="16" height="16"><path d="M2 2L14 14"/></svg></button><input id="hidden-focus" aria-hidden="true" value="Authored focus warning"></main>
<script src="/inspector-frameworks.js"></script></html>""",
                      csp=PAGE_CSP.replace("script-src 'unsafe-inline'", "script-src 'self' 'unsafe-inline'"))
            return
        if path == '/inspector':
            self.html(b"""<!doctype html><html data-inspector-fixture="v2"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Inspector fixture</title>
<script>
window.addEventListener('keydown', event => {
  if (event.isTrusted && ['ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight'].includes(event.key)) {
    window.__shaarProbeArrow = event.key;
  }
}, true);
</script>
<style>body{font:16px Arial,sans-serif;margin:0;padding:32px;background:white;color:#111827}
main{padding:20px;background:#f3f4f6;border:1px solid #e5e7eb}
button{font:600 16px/24px Arial,sans-serif;letter-spacing:.25px;margin:12px 16px;padding:10px 20px;
border:2px solid #1e40af;border-radius:6px;background:#2563eb;color:white}
#next{background:white;color:#111827;border-color:#d1d5db}iframe{width:340px;height:160px;border:2px solid #ddd}
#transparent{color:rgba(0,0,0,.5);background:white;padding:12px}
#gradient{background:linear-gradient(white,black);color:white;padding:12px}
</style><h1>Inspect the details.</h1><main id="card"><button id="save" data-testid="save" onclick="window.clicked=(window.clicked||0)+1"><span id="label">Save changes</span></button><button id="next">Cancel</button><button id="labelled" aria-label="Apply the form">Apply</button>
<p id="transparent">Transparent text</p><p id="gradient">Gradient contrast</p>
<iframe id="frame" src="/inspector-frame"></iframe>
<section id="grid" style="display:grid;grid-template-columns:1fr 2fr;gap:12px;padding:8px;background:#eef2ff"><div>First track</div><div>Second track</div></section>
<section id="other" style="display:grid;grid-template-columns:1fr 1fr;gap:8px;padding:8px"><div>Left</div><div>Right</div></section>
<section id="flex" style="display:flex;gap:16px;padding:8px;background:#fef3c7"><div>First item</div><div>Second item</div></section></main></html>""",
                      csp=PAGE_CSP + "; frame-src 'self'")
            return
        if path == '/inspector-frame':
            self.html(b"""<!doctype html><html><meta charset="utf-8"><style>body{font:16px Georgia;padding:12px;background:#fff}button{font:inherit;padding:8px 16px;margin:8px;border:1px solid #bbb;background:#fafafa;color:#222}</style><button id="nested">Frame action</button></html>""")
            return
        if path.startswith('/private-privacy/'):
            body = json.dumps({'cookie': self.headers.get('Cookie', ''), 'fixture': 'privacy'}).encode()
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Access-Control-Allow-Origin', '*')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Set-Cookie', 'privacyHttp=1; HttpOnly; Path=/private-privacy/; SameSite=Lax')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        favicon_colors = {
            '/favicon-initial.png': (52, 86, 120),
            '/favicon-restart.png': (138, 75, 18),
        }
        if path in favicon_colors:
            red, green, blue = favicon_colors[path]
            rows = b''.join(b'\0' + bytes((red, green, blue)) * 64 for _ in range(48))

            def chunk(kind, data):
                return (struct.pack('!I', len(data)) + kind + data
                        + struct.pack('!I', zlib.crc32(kind + data) & 0xffffffff))

            body = (b'\x89PNG\r\n\x1a\n'
                    + chunk(b'IHDR', struct.pack('!IIBBBBB', 64, 48, 8, 2, 0, 0, 0))
                    + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b''))
            self.send_response(200)
            self.send_header('Content-Type', 'image/png')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path == '/account/agent-bridge-network':
            body = b'shaar-agent-network-granted'
            self.send_response(200)
            self.send_header('Content-Type', 'text/plain; charset=utf-8')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path == '/account/agent-bridge':
            self.html(b"""<!doctype html><html data-agent-bridge="granted"><meta charset="utf-8">
<title>Agent bridge granted tab</title>
<main id="shaar-agent-dom" data-role="granted">Granted tab DOM</main>
<script>
window.__shaarAgent = {role:'granted', console:['shaar-agent-console-granted'], network:null};
console.log('shaar-agent-console-granted');
fetch('/account/agent-bridge-network').then(function (response) { return response.text(); })
  .then(function (body) { window.__shaarAgent.network = body; });
</script></html>""")
            return
        if path == '/account/agent-bridge-other':
            self.html(b"""<!doctype html><html data-agent-bridge="other"><meta charset="utf-8">
<title>Agent bridge other tab</title>
<main id="shaar-agent-dom" data-role="other">Other tab DOM</main>
<script>
window.__shaarAgent = {role:'other', console:['shaar-agent-console-other'], network:'shaar-agent-network-other'};
console.log('shaar-agent-console-other');
</script></html>""")
            return
        if path.startswith('/download/'):
            self.download(path.rsplit('/', 1)[-1])
            return
        if path == '/web-store-fit':
            self.html(WEB_STORE_FIT_PAGE)
            return
        if path == '/media':
            self.html(MEDIA_SESSION_PAGE, csp=MEDIA_SESSION_CSP)
            return
        if path == '/media-clip.webm':
            body = MEDIA_CLIP.read_bytes()
            self.send_response(200)
            self.send_header('Content-Type', 'video/webm')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        self.html(b"""<!doctype html><html data-arcusis-fixture="v1"><meta charset="utf-8">
<title>Arcusis account isolation fixture</title>
<style>body{font:18px system-ui;padding:60px;color:#293445;background:#f0f4f8}</style>
<h1>Local account isolation fixture</h1><p>Disposable test data only.</p>
<p>OrbitFindMarker OrbitFindMarker OrbitFindMarker</p>
<form><label>Username <input id="username" autocomplete="username"></label>
<label>Password <input id="password" type="password" autocomplete="current-password"></label></form>
<script>window.arcusisInstance=crypto.randomUUID();window.__arcusisResizeEvents=0;window.addEventListener('resize',function(){window.__arcusisResizeEvents+=1});window.__shaarPageFocusEvents={focus:0,blur:0};window.addEventListener('focus',()=>window.__shaarPageFocusEvents.focus++);window.addEventListener('blur',()=>window.__shaarPageFocusEvents.blur++);</script></html>""")

    def framework_component(self, filename):
        source = Path(__file__).resolve().parents[1] / "Tests/Fixtures/framework-components" / filename
        body = source.read_bytes()
        if filename.endswith(".js"):
            self.send_response(200)
            self.send_header("Content-Type", "text/javascript; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self.html(
            body, csp=PAGE_CSP.replace("script-src 'unsafe-inline'", "script-src 'self'"))

    def stylesheet(self, body):
        data = body if isinstance(body, bytes) else body.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/css; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def html(self, body, csp=PAGE_CSP, cookie=None):
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Security-Policy", csp)
        if cookie is not None:
            self.send_header("Set-Cookie", cookie)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            # Chromium can leave a fixture request in flight while switching tabs.
            pass

    def download(self, name):
        cookies = SimpleCookie(self.headers.get('Cookie', ''))
        account = cookies['account'].value if 'account' in cookies else 'none'
        account = account if account in ('alpha', 'beta') else 'none'
        slow = name == 'slow.txt'
        cancellation = name == 'cancel.txt'
        payload_size = 16 * 1024 * 1024 if cancellation else 4 * 1024 * 1024 if slow else 1024
        body = f'account={account}\narcusis-download-fixture\n'.encode() + b'x' * payload_size
        offset = 0
        requested = self.headers.get('Range', '')
        if requested.startswith('bytes='):
            offset = int(requested[6:].split('-', 1)[0])
        if offset >= len(body):
            self.send_error(416)
            return
        self.send_response(206 if offset else 200)
        self.send_header('Content-Type', 'text/plain')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Disposition', f'attachment; filename="{name}"')
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('ETag', f'"{account}-{name}-v1"')
        self.send_header('Content-Length', str(len(body) - offset))
        if offset:
            self.send_header('Content-Range', f'bytes {offset}-{len(body)-1}/{len(body)}')
        self.end_headers()
        try:
            started = time.monotonic()
            for start in range(offset, len(body), 16384):
                self.wfile.write(body[start:start+16384])
                if slow or cancellation:
                    # Catch up after scheduler stalls instead of accumulating one
                    # overslept delay per chunk on hosted virtual machines. The
                    # cancellation fixture stays live long enough for Chromium's
                    # download observer and probe to issue a cancel command.
                    sent = min(start + 16384, len(body)) - offset
                    interval = 0.05 if cancellation else 0.02
                    deadline = started + sent / (16384 / interval)
                    delay = deadline - time.monotonic()
                    if delay > 0:
                        time.sleep(delay)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def log_message(self, *_):
        pass


SAVED_TAB_CAPACITY_MODE = 'saved-tab-capacity-only'
SAVED_TAB_CAPACITY_SCOPE = (
    'Owned managed workspace with authored loopback fixture; 1440 saved tabs, '
    'four profiles, eight visited Spaces, at most eight live tabs; no user profile '
    'or external host. Does not measure hundreds of renderers or process memory.'
)
# The first two Spaces of each profile verify storage sharing and isolation.
CAPACITY_SIZES = {1000: (5, 10), 1440: (4, 12), 10000: (10, 100)}


def capacity_scope(tabs):
    if tabs == 1440:
        return SAVED_TAB_CAPACITY_SCOPE
    profiles, _ = CAPACITY_SIZES[tabs]
    visits = profiles * 2
    return (
        f'Owned managed workspace with authored loopback fixture; {tabs} saved tabs, '
        f'{profiles} profiles, {visits} visited Spaces, at most {visits} live tabs; no user profile '
        'or external host. Does not measure hundreds of renderers or process memory.'
    )


EXTERNAL_APP_CONSENT_MODE = 'external-app-consent-only'
EXTERNAL_APP_CONSENT_SCOPE = (
    'Owned loopback external-app consent with native no-launch resolver; no operating-system handler launch '
    'and no real account.'
)
EXTERNAL_APP_CONSENT_CHECKS = (
    'handlerAvailable', 'noLaunchGuardEnabled', 'profileAApproved', 'profileBApproved',
    'denyWithoutLaunch', 'replayIgnored', 'unpresentedDenied', 'profileSwitchDenied',
    'navigationDenied', 'sameURLReloadDenied', 'tabCloseDenied', 'windowCloseDenied',
    'foreignWindowDenied', 'engineQuitDenied', 'allUnremembered',
)
EXTERNAL_APP_CONSENT_BOOLEAN_FIELDS = EXTERNAL_APP_CONSENT_CHECKS
EXTERNAL_APP_CONSENT_FORBIDDEN_KEYS = {
    'url', 'apppath', 'icon', 'title', 'message', 'rememberdestination',
}
EXTERNAL_APP_CONSENT_REPORT_KEYS = {
    'schema', 'mode', 'scope', 'phase', 'runID', 'passed', 'checks', 'checkCount',
    *EXTERNAL_APP_CONSENT_BOOLEAN_FIELDS, 'approvedRequests', 'launchCount',
    'deniedRequests', 'cleanup',
}
EXTERNAL_APP_CONSENT_CLEANUP_KEYS = {
    'mode', 'scope', 'phase', 'runID', 'engineClosed', 'primaryWindowClosed',
    'routerClientCount', 'pendingRequests', 'passed',
}
UNSAFE_NAVIGATION_CHECK = (
    'page-initiated location, window.open, and link attempts to four unsafe schemes are blocked')
BASIC_BROWSING_CHECKS = frozenset({
    'address bar accepts every letter a-z',
    'address bar typing opens no menu or picker',
    'Command-T search accepts every letter a-z',
    'Command-T typing opens no menu or picker',
    'normal window searches and lands on live results',
    'smoke-one renders live, non-black web contents',
    'smoke-two renders live, non-black web contents',
    'smoke-three renders live, non-black web contents',
    UNSAFE_NAVIGATION_CHECK,
    'closed tab reopens and renders live web contents',
    'clean quit closes the normal window and engine client',
})
PRIVATE_WINDOW_MODE = 'private-window-owned-engine-fixture'
PRIVATE_MULTITAB_MODE = 'private-multitab-owned-engine-fixture'
PRIVATE_WINDOW_SCOPE = (
    'Owned hidden native product and engine windows on synthetic loopback origin. No real accounts, '
    'third-party endpoints or physical input.'
)
PRIVATE_WINDOW_CHECKS = (
    'privatePrivacyDefaultsAndCookieAllow', 'privateCookieAllowanceEndsWithGrantingWindow',
    'freshMarkedRoot', 'sourceProfileAccepted', 'unknownSourceRejected', 'otrSourceRejected',
    'malformedContextRejected',
    'normalProfileIDCollisionRejected', 'normalWindowIDCollisionRejected',
    'normalTabIDCollisionRejected',
    'multipleTabsShareNativePrivateWindow', 'privateSelectionAndNativeViewsOwned',
    'privateNavigationReloadBackForward', 'privateCallbacksUseOwnersWithoutRegularContamination',
    'invalidPrivateOperationsRejected', 'privateTabCloseConfirmedAndStaleRejected',
    'privateDuckingKeepsPageVolume', 'privateDuckingRejectsClosedWindow',
    'privateWindowCloseCallbackOwnerRouted', 'repeatedPrivateWindowCloseRejected',
    'normalFactoriesRejectPrivateIdentities', 'releaseWhileOwnedWindowRejected',
    'sameSourcePendingCallbacksShareOTR',
    'releaseDuringPendingWindowCreationRejected',
    'nativePrivateTabOwnedByActiveWebContents',
    'hiddenWindowsRemainUnordered',
    'sameSourceWindowsShareCookiesAndLocalStorage', 'sameSourceSessionStorageIsTabLocal',
    'differentSourceContextsIsolated', 'closingOneSharedWindowRetainsOther',
    'closeCancellationRetainsOwnership',
    'normalDocumentAndStorageRemainLive', 'normalHistoryIncludesAuthoredVisit',
    'normalHistoryExcludesPrivateVisitsBeforeClose', 'normalHistoryExcludesPrivateVisitsAfterClose',
    'lastCloseReopenClearsPrivateData', 'normalSelectionUnchanged', 'staleContextRejected',
    'closedWindowRejected', 'cleanupChildrenClosed', 'cleanupContextsRetired',
    'productHostOwnsPrivateNativeWindow', 'productCommandTUsesPrivateOpaqueSearch',
    'productPrivateHostRemainsAttachedAcrossTabs',
    'productPrivateHostRemainsAttachedAfterTabClose',
    'productAlphabetSearchDoesNotOpenPicker', 'productFirstPrivateTabRenders',
    'productSecondPrivateTabRenders', 'productThirdPrivateTabRenders',
    'productPrivateWindowCloseLeavesNoData',
    'productCommandLTargetsCurrentPrivateTab',
    'productPrivateNavigationReloadBackForwardCallbacks',
    'productPrivateFocusUsesOwnedTab',
    'productSameSourceWindowsShareContext', 'productDifferentSourceWindowsIsolateContext',
    'productCancelledCloseRetainsOwner', 'productNormalHistoryExcludesPrivateVisit',
    'productCancelledQuitRetainsLivePrivateLease',
    'productNativeQuitCancellationReturned', 'productCancelledQuitRestoredRuntimeState',
    'productCancelledQuitRetainedPrivateWindow', 'productCancelledQuitRetainedPrivateContext',
    'productCancelledQuitRetainedNormalWindow',
    'productFinalCloseAfterCancelledQuitReleasesLease',
    'productFinalPrivateWindowCloseRequestedWhileQuitAndReleasedAfterConfirmation',
    'productWorkspaceBytesUnchanged', 'productWorkspaceBytesUnchangedAfterClose',
    'productFinalCloseReleasesOwners', 'productWeakStoreReleasedAfterConfirmedClose',
    'productWeakHostingReleasedAfterConfirmedClose',
    'productBeforeUnloadUsesRendererUserActivation',
    'productNativeCDPHoldConfirmedPending',
    'productNativeBeforeUnloadHandlerFired',
    'productBeforeUnloadRemovedBeforeFinalFixtureQuit',
    'productCancelledQuitRetiresOnlyConfirmedPrivateLease',
)


def argument_parser():
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--bitwarden", action="store_true", help="Install Bitwarden from the real Chrome Web Store in a disposable profile")
    mode.add_argument("--bitwarden-only", action="store_true",
                      help="Run only the signed Chrome Web Store Bitwarden fixture")
    mode.add_argument("--library-only", action="store_true",
                      help="Run only bookmarks, history, and Chrome/Safari import fixtures")
    mode.add_argument("--bitwarden-onboarding-control", action="store_true",
                      help="Diagnostic only: wait two seconds on intro before Log in; cannot establish clean first-click acceptance")
    mode.add_argument("--abrupt-restart", action="store_true", help="SIGKILL the disposable probe after its fixture checkpoint, then verify recovery")
    mode.add_argument("--abrupt-control", action="store_true", help="Diagnostic only: idle 35s before SIGKILL; does not establish strict crash-recovery acceptance")
    mode.add_argument("--saved-tab-capacity", type=int, nargs="?", const=1440,
                      choices=tuple(CAPACITY_SIZES), metavar="TABS",
                      help="Run both saved-tab capacity phases with 1000, 1440 (default) or 10000 tabs")
    mode.add_argument("--external-app-consent", action="store_true",
                      help="Run only the external-app consent probe with native no-launch guard")
    mode.add_argument("--private-window", action="store_true",
                      help="Compose owned native OTR windows with both normal engine fixture phases")
    mode.add_argument("--private-multitab", action="store_true",
                      help="Verify three navigated and rendered tabs in one hidden private window")
    mode.add_argument("--quit-exit", action="store_true",
                      help="Quit through the host menu with an extension installed; assert main and helper exit")
    mode.add_argument("--quit-pending-navigation", action="store_true",
                      help="Quit-exit probe with a navigation pending in every host window")
    mode.add_argument("--session-recovery", action="store_true",
                      help="SIGKILL the exact probe PID while it saves a managed workspace, then verify the restored session")
    mode.add_argument("--basic-browsing", action="store_true",
                      help="Run the normal-window address/search/tab/close/reopen/quit smoke")
    mode.add_argument("--reload-window", action="store_true",
                      help="Run hidden two-origin link, failed-page Reload, and closed-window recovery probe")
    mode.add_argument("--dev-mode", action="store_true",
                      help="Prove Next.js and Vite detection on hidden local fixture tabs")
    mode.add_argument("--local-extension-install", action="store_true",
                      help="Install and exercise a disposable unpacked MV3 extension in a hidden profile")
    parser.add_argument("--probe-phase", choices=("initial", "restart"),
                        help="Run one half of a baseline or private-window probe using a transferred profile")
    parser.add_argument("--probe-root", help="Marked temporary root used by a split probe phase")
    parser.add_argument("--private-only", action="store_true",
                        help="Stop after the private-window checks instead of running the general suite; requires --private-window")
    return parser


def build_engine_probe_arguments(executable, root, fixture_url, phase, *, include_bitwarden,
                                 onboarding_control, abrupt, saved_tab_capacity, capacity_tabs=1440,
                                 external_app_consent=False, private_window=False,
                                 private_window_run_id=None, quit_exit=False,
                                 quit_pending_navigation=False, session_recovery=False,
                                 private_multitab=False, basic_browsing=False,
                                 local_extension_install=False,
                                 reload_window=False,
                                 dev_mode=False, library_only=False, bitwarden_only=False):
    arguments = [str(executable), "--probe-data-dir", str(root),
                 "--probe-url", fixture_url, "--probe-phase", phase,
                 "--probe-output", str(root / f"{phase}.json")]
    if os.environ.get('SHAAR_V02_PROOF_LOCALE') == 'he':
        arguments.extend(('-AppleLanguages', '(he)'))
    if include_bitwarden and not bitwarden_only:
        arguments.append("--bitwarden")
    if library_only:
        arguments.append("--probe-library-only")
    if bitwarden_only:
        arguments.append("--probe-bitwarden-only")
    if onboarding_control:
        arguments.append('--bitwarden-onboarding-control')
    if abrupt:
        arguments.append('--probe-await-abrupt-termination' if phase == 'initial'
                         else '--probe-expect-abrupt-recovery')
    if saved_tab_capacity:
        arguments.append('--probe-saved-tab-capacity')
        if capacity_tabs != 1440:
            arguments.extend(['--probe-capacity-tabs', str(capacity_tabs)])
    if external_app_consent:
        arguments.append('--probe-external-app-consent')
        arguments.append('--shaar-test-external-protocol-no-launch')
    if private_window:
        if not isinstance(private_window_run_id, str):
            raise RuntimeError('Private window mode requires a run identity')
        arguments.append('--probe-private-window')
        arguments.extend(('--probe-private-window-run-id', private_window_run_id))
    if private_multitab:
        arguments.append('--probe-private-multitab')
    if quit_exit or quit_pending_navigation:
        arguments.append('--probe-quit-exit')
    if quit_pending_navigation:
        arguments.append('--probe-quit-pending-navigation')
    if session_recovery:
        arguments.append('--probe-session-recovery')
    if basic_browsing:
        arguments.append('--probe-basic-browsing')
    if local_extension_install:
        arguments.append('--probe-local-extension-install')
    if reload_window:
        arguments.append('--probe-reload-window')
    if dev_mode:
        arguments.append('--probe-dev-mode-only')
    return arguments


def validate_dev_mode_report(report, evidence, phase, exit_code):
    expected = [('Next.js', '/devmode-next'), ('Vite', '/devmode-vite')]
    if (exit_code != 0 or not isinstance(report, dict) or not isinstance(evidence, dict)
            or report.get('phase') != phase or report.get('probeMode') != 'dev-mode-only'
            or report.get('devModeOnly') is not True or report.get('passed') is not True
            or report.get('localFixturesPassed') is not True or report.get('error') is not None
            or evidence.get('phase') != phase or evidence.get('mode') != 'dev-mode-only'
            or evidence.get('passed') is not True or evidence.get('error') is not None):
        raise RuntimeError('Dev Mode report has failed or mismatched mode, phase, or process exit')
    detections = evidence.get('detections')
    if not isinstance(detections, list) or len(detections) != len(expected):
        raise RuntimeError('Dev Mode report must contain both framework detections')
    for item, (framework, path) in zip(detections, expected):
        if (not isinstance(item, dict) or item.get('framework') != framework
                or item.get('path') != path or item.get('host') != '127.0.0.1'
                or type(item.get('port')) is not int or not 1 <= item['port'] <= 65535
                or item.get('nativeSelected') is not True
                or item.get('nativeDisplayed') is not True
                or item.get('windowHidden') is not True
                or item.get('documentReady') is not True):
            raise RuntimeError(f'Dev Mode {framework} detection lacks native page evidence')


LOCAL_EXTENSION_INSTALL_CHECKS = {
    'unpacked MV3 install requests consent for its owning profile and loopback tab',
    'accepted unpacked MV3 extension appears enabled in the product extension list',
    'unpacked MV3 content script runs in the owning loopback page',
    'all application windows remain hidden during local MV3 installation',
    'disposable unpacked MV3 extension is removed after the probe',
}


def validate_local_extension_install_report(report, evidence, phase, exit_code):
    checks = report.get('checks') if isinstance(report, dict) else None
    evidence_checks = evidence.get('checks') if isinstance(evidence, dict) else None
    if (exit_code != 0 or not isinstance(report, dict) or not isinstance(evidence, dict)
            or report.get('phase') != phase or report.get('probeMode') != 'local-extension-install-only'
            or report.get('localExtensionInstallOnly') is not True or report.get('passed') is not True
            or report.get('localFixturesPassed') is not True or report.get('error') is not None
            or evidence.get('phase') != phase or evidence.get('passed') is not True
            or evidence.get('error') is not None or not isinstance(checks, list)
            or not LOCAL_EXTENSION_INSTALL_CHECKS.issubset(checks)
            or 'clean quit closes the normal window and engine client' not in checks
            or not isinstance(evidence_checks, list)
            or not LOCAL_EXTENSION_INSTALL_CHECKS.issubset(evidence_checks)):
        raise RuntimeError('Local MV3 install report has failed or mismatched mode, phase, or process exit')


def ensure_private_failure_reports(root, phase, run_id, exit_code):
    main_path = root / f'{phase}.json'
    private_path = root / f'{phase}-private-window.json'
    if main_path.exists() and private_path.exists():
        return
    try:
        main = json.loads(main_path.read_text()) if main_path.exists() else None
    except (OSError, ValueError):
        main = None
    log_path = root / f'{phase}.log'
    try:
        last_log_line = log_path.read_text(errors='replace').splitlines()[-1][-300:]
    except (OSError, IndexError):
        last_log_line = 'no process diagnostic'
    try:
        last_stage = (root / f'{phase}-private-window-stage.txt').read_text().strip()
    except OSError:
        last_stage = 'process-exit'
    error = main.get('error') if isinstance(main, dict) else None
    error = error or f'verification process exit {exit_code}: {last_log_line}'
    if not main_path.exists():
        main_path.write_text(json.dumps({
            'phase': phase, 'passed': False, 'probeMode': PRIVATE_WINDOW_MODE,
            'privateWindowOnly': True, 'privateWindowProbe': True, 'error': error,
        }, indent=2, sort_keys=True) + '\n')
    if not private_path.exists():
        private_path.write_text(json.dumps({
            'schema': 1, 'mode': PRIVATE_WINDOW_MODE, 'phase': phase,
            'runID': run_id, 'passed': False, 'lastStage': last_stage,
            'error': error, 'productLifecycleBlocker': error,
        }, indent=2, sort_keys=True) + '\n')


def validate_private_window_report(root, phase, report, *, private_only=False):
    path = root / f'{phase}-private-window.json'
    try:
        evidence = json.loads(path.read_text())
    except FileNotFoundError as error:
        probe_error = report.get('error') if isinstance(report, dict) else None
        raise RuntimeError(f'{phase} private-window report is missing: {probe_error or path.name}') from error
    except json.JSONDecodeError as error:
        raise RuntimeError(f'Malformed private-window report: {path.name}') from error
    if not isinstance(evidence, dict):
        raise RuntimeError(f'Private-window report must be a JSON object: {path.name}')
    if evidence.get('passed') is False:
        probe_error = evidence.get('error') or evidence.get('productLifecycleBlocker')
        raise RuntimeError(f'{phase} private-window probe failed: {probe_error or "no error recorded"}')
    checks = evidence.get('checks')
    expected_failures = evidence.get('expectedFailures', {})
    cleanup = evidence.get('cleanup')
    disk_audit = evidence.get('privateDiskArtifactAudit')
    run_id = evidence.get('runID')
    try:
        canonical_run = isinstance(run_id, str) and str(uuid.UUID(run_id)).upper() == run_id
    except ValueError:
        canonical_run = False
    digest = evidence.get('historyPathDigest')
    workspace_digest = evidence.get('workspaceSHA256')
    private_uuid_marker = disk_audit.get('privateUUIDMarker') if isinstance(disk_audit, dict) else None
    normal_uuid_matches = (
        disk_audit.get('normalProfileUUIDMatches') if isinstance(disk_audit, dict) else None)
    private_uuid_matches = disk_audit.get('privateUUIDMatches') if isinstance(disk_audit, dict) else None
    post_close_uuid_matches = (
        disk_audit.get('postCloseUUIDMatches') if isinstance(disk_audit, dict) else None)
    screenshot_digest = evidence.get('productScreenshotSHA256')
    renderer_digest = evidence.get('productRendererScreenshotSHA256')
    viewport_audit = evidence.get('productRendererViewportAudit')
    screenshot_path = Path('build/private-window-evidence') / (
        run_id if isinstance(run_id, str) else 'invalid') / f'product-{phase}.png'
    renderer_path = Path('build/private-window-evidence') / (
        run_id if isinstance(run_id, str) else 'invalid') / f'renderer-product-{phase}.png'
    try:
        screenshot_bytes = screenshot_path.read_bytes()
    except OSError:
        screenshot_bytes = b''
    try:
        renderer_bytes = renderer_path.read_bytes()
    except OSError:
        renderer_bytes = b''
    if (not isinstance(report, dict)
            or report.get('phase') != phase
            or report.get('probeMode') != PRIVATE_WINDOW_MODE
            or report.get('privateWindowOnly') is not True
            or report.get('privateWindowProbe') is not True
            or (private_only and report.get('privateWindowSuite') != 'private-only')
            or (not private_only and report.get('privateWindowSuite') not in (None, 'combined'))
            or report.get('savedTabCapacityOnly') is not False
            or report.get('externalAppConsentOnly') is not False
            or report.get('bitwardenStoreProbe') is not False
            or type(evidence.get('schema')) is not int or evidence['schema'] != 1
            or evidence.get('mode') != PRIVATE_WINDOW_MODE or evidence.get('phase') != phase
            or not canonical_run or evidence.get('passed') is not True
            or type(evidence.get('requiredCheckCount')) is not int
            or evidence['requiredCheckCount'] != len(PRIVATE_WINDOW_CHECKS)
            or type(evidence.get('checkCount')) is not int
            or not isinstance(checks, dict) or set(checks) != set(PRIVATE_WINDOW_CHECKS)
            or evidence['checkCount'] != len(checks)
            or evidence['checkCount'] != evidence['requiredCheckCount']
            or type(evidence.get('historyEntryCount')) is not int
            or evidence['historyEntryCount'] <= 0
            or evidence.get('historyQuerySucceeded') is not True
            or not isinstance(expected_failures, dict)
            or set(expected_failures) not in (set(), {'productSecondPrivateTabRenders'})
            or (expected_failures and expected_failures != {
                'productSecondPrivateTabRenders':
                    'Issue #417: second private tab may display a black page.'})
            or any(type(checks.get(name)) is not bool for name in PRIVATE_WINDOW_CHECKS)
            or any(checks[name] is not True for name in PRIVATE_WINDOW_CHECKS
                   if name not in expected_failures)
            or any(checks[name] is not False for name in expected_failures)
            or not isinstance(digest, str) or len(digest) != 64
            or any(character not in '0123456789abcdef' for character in digest)
            or not isinstance(workspace_digest, str) or len(workspace_digest) != 64
            or any(character not in '0123456789abcdef' for character in workspace_digest)
            or not isinstance(screenshot_digest, str) or len(screenshot_digest) != 64
            or any(character not in '0123456789abcdef' for character in screenshot_digest)
            or not screenshot_bytes.startswith(b'\x89PNG\r\n\x1a\n')
            or hashlib.sha256(screenshot_bytes).hexdigest() != screenshot_digest
            or not isinstance(renderer_digest, str) or len(renderer_digest) != 64
            or any(character not in '0123456789abcdef' for character in renderer_digest)
            or not renderer_bytes.startswith(b'\x89PNG\r\n\x1a\n')
            or hashlib.sha256(renderer_bytes).hexdigest() != renderer_digest
            or evidence.get('productRendererCaptureOutcome') != 'captured'
            or not isinstance(viewport_audit, dict)
            or viewport_audit.get('allWindowsNativeWindowsAlive') is not True
            or type(viewport_audit.get('allTabsAttachedToHostView')) is not bool
            or viewport_audit.get('allWindowsDisplayOwnedWebContents') is not True
            or viewport_audit.get('visibleNativeViewportCount') != 1
            or not isinstance(cleanup, dict) or cleanup.get('windowsRemaining') != 0
            or cleanup.get('contextsRemaining') != 0 or cleanup.get('passed') is not True
            or not isinstance(disk_audit, dict) or disk_audit.get('passed') is not True
            or type(disk_audit.get('newFileCount')) is not int
            or not isinstance(private_uuid_marker, str)
            or not isinstance(normal_uuid_matches, list) or normal_uuid_matches
            or not isinstance(private_uuid_matches, list) or private_uuid_matches
            or not isinstance(post_close_uuid_matches, list) or post_close_uuid_matches
            or disk_audit.get('baselineStage') != 'after-normal-positive-controls'
            or evidence.get('scope') != PRIVATE_WINDOW_SCOPE):
        raise RuntimeError(f'{phase} private-window evidence has failed or mismatched checks/cleanup')
    return evidence


def record_private_window_summary(root, *, listener_closed, child_receipts, proof_directory, private_only=False):
    summaries = []
    for phase in ('initial', 'restart'):
        try:
            report = json.loads((root / f'{phase}.json').read_text())
        except (OSError, ValueError):
            report = None
        overall_fixture_passed = (
            isinstance(report, dict) and report.get('exitCode') == 0
            and report.get('passed') is True and report.get('localFixturesPassed') is True)
        if overall_fixture_passed:
            overall_fixture_error = None
        elif isinstance(report, dict) and report.get('privateWindowProbe') is True:
            overall_fixture_error = 'engine-fixture-failed-after-private-window-evidence'
        else:
            overall_fixture_error = 'engine-fixture-failed-before-private-window-evidence'
        try:
            evidence = json.loads((root / f'{phase}-private-window.json').read_text())
            if not isinstance(evidence, dict):
                evidence = {}
        except (OSError, ValueError):
            evidence = {}
        try:
            validate_private_window_report(root, phase, report, private_only=private_only)
            validation_error = None
        except (RuntimeError, OSError):
            validation_error = 'failed-or-mismatched-private-window-evidence'
        summaries.append(dict(
            phase=phase, passed=validation_error is None,
            overallFixturePassed=overall_fixture_passed,
            overallFixtureError=overall_fixture_error,
            runID=evidence.get('runID'),
            checkCount=evidence.get('checkCount'),
            requiredCheckCount=evidence.get('requiredCheckCount'),
            expectedFailures=evidence.get('expectedFailures', {}),
            workspaceSHA256=evidence.get('workspaceSHA256'),
            productScreenshotSHA256=evidence.get('productScreenshotSHA256'),
            validationError=validation_error,
            cleanup=evidence.get('cleanup')))
    run_ids = [phase['runID'] for phase in summaries]
    if all(isinstance(run_id, str) and run_id for run_id in run_ids) \
            and run_ids[0] != run_ids[1]:
        for phase in summaries:
            phase['passed'] = False
            phase['validationError'] = 'private-window-run-identity-mismatch'
    workspace_digests = [phase['workspaceSHA256'] for phase in summaries]
    if all(isinstance(digest, str) and len(digest) == 64 for digest in workspace_digests) \
            and workspace_digests[0] != workspace_digests[1]:
        for phase in summaries:
            phase['passed'] = False
            phase['validationError'] = 'normal-workspace-changed-between-phases'
    children_closed = (
        len(child_receipts) == 2
        and [item.get('phase') for item in child_receipts] == ['initial', 'restart']
        and all(item.get('childExited') is True and item.get('processGroupAbsent') is True
                for item in child_receipts))
    passed = all(
        phase['passed'] and phase['overallFixturePassed'] for phase in summaries
    ) and listener_closed is True and children_closed
    summary = dict(schema=1, mode=PRIVATE_WINDOW_MODE,
                   privateSuiteMode="private-only" if private_only else "combined",
                   phases=summaries,
                   childProcesses=child_receipts, listenerClosed=listener_closed,
                   passed=passed, proofDirectory=str(proof_directory), scope=PRIVATE_WINDOW_SCOPE)
    (root / 'private-window-summary.json').write_text(json.dumps(summary, indent=2, sort_keys=True) + '\n')
    proof_directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    for phase in ('initial', 'restart'):
        main_path = root / f'{phase}.json'
        try:
            main = json.loads(main_path.read_text())
        except (OSError, ValueError):
            main = None
        if isinstance(main, dict):
            # Keep authored check descriptions and bounded stage, never raw error text.
            fields = ('phase', 'passed', 'chromiumVersion', 'probeMode', 'savedTabCapacityOnly',
                      'savedTabCapacityProbe', 'bitwardenStoreProbe',
                      'bitwardenOnboardingControl', 'externalAppConsentOnly',
                      'externalAppConsentProbe', 'privateWindowOnly', 'privateWindowProbe',
                      'privateWindowSuite',
                      'abruptRecoveryProbe', 'localFixturesPassed',
                      'nativeFavoritesPassed', 'bootstrapStage', 'fixtureStage', 'checkCount',
                      'checks', 'exitCode', 'scope')
            redacted = {key: main[key] for key in fields if key in main}
            error = main.get('error')
            redacted['error'] = (None if error is None else
                                 'timeout' if isinstance(error, str) and 'Engine probe timed out.' in error else
                                 'host-identities-missing' if isinstance(error, str) and 'host-identities.json' in error else
                                 'probe-failed')
            if isinstance(error, str) and 'host-identities.json' in error:
                redacted['hostIdentityError'] = True
            (proof_directory / main_path.name).write_text(json.dumps(redacted, indent=2, sort_keys=True) + '\n')
        private_path = root / f'{phase}-private-window.json'
        if private_path.is_file():
            shutil.copy2(private_path, proof_directory)
        privacy_path = root / f'{phase}-private-privacy.json'
        if privacy_path.is_file():
            shutil.copy2(privacy_path, proof_directory)
        for appearance in ('light', 'dark'):
            panel = root / f'{phase}-private-site-controls-{appearance}.png'
            if panel.is_file():
                shutil.copy2(panel, proof_directory)
        diagnostic = root / f'{phase}-private-quit-diagnostic.json'
        if diagnostic.is_file():
            shutil.copy2(diagnostic, proof_directory)
        run_id = summaries[0]['runID']
        if not isinstance(run_id, str) or not re.fullmatch(r'[0-9A-F-]{36}', run_id):
            continue
        screenshot = Path('build/private-window-evidence') / run_id / f'product-{phase}.png'
        if screenshot.is_file() and screenshot.resolve() != (proof_directory / screenshot.name).resolve():
            shutil.copy2(screenshot, proof_directory)
        renderer = Path('build/private-window-evidence') / summaries[0]['runID'] / f'renderer-product-{phase}.png'
        if renderer.is_file() and renderer.resolve() != (proof_directory / renderer.name).resolve():
            shutil.copy2(renderer, proof_directory)
    shutil.copy2(root / 'private-window-summary.json', proof_directory)
    return summary


def verify_fixture_listener_closed(port):
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            listener.bind(('127.0.0.1', port))
        except OSError:
            return False
    return True


def _reject_external_consent_fields(value):
    if isinstance(value, dict):
        if any(''.join(character for character in key.lower() if character.isalnum())
               in EXTERNAL_APP_CONSENT_FORBIDDEN_KEYS for key in value if isinstance(key, str)):
            raise RuntimeError('External-app consent report contains forbidden raw fields')
        for nested in value.values():
            _reject_external_consent_fields(nested)
    elif isinstance(value, list):
        for nested in value:
            _reject_external_consent_fields(nested)


def validate_external_app_consent_report(root, phase, report, exit_code):
    if not isinstance(report, dict):
        raise RuntimeError(f'{phase} engine report must be a JSON object')
    path = root / f'{phase}-external-app-consent.json'
    try:
        evidence = json.loads(path.read_text())
    except json.JSONDecodeError as error:
        raise RuntimeError(f'Malformed external-app consent report: {path.name}') from error
    if not isinstance(evidence, dict):
        raise RuntimeError(f'External-app consent report must be a JSON object: {path.name}')
    _reject_external_consent_fields(evidence)
    if set(evidence) != EXTERNAL_APP_CONSENT_REPORT_KEYS:
        raise RuntimeError('External-app consent report has unknown or missing fields')
    if not isinstance(evidence.get('cleanup'), dict) or set(evidence['cleanup']) != EXTERNAL_APP_CONSENT_CLEANUP_KEYS:
        raise RuntimeError('External-app consent cleanup has unknown or missing fields')
    run_id = evidence.get('runID')
    try:
        if not isinstance(run_id, str) or str(uuid.UUID(run_id)).upper() != run_id:
            raise ValueError('noncanonical UUID')
    except ValueError as error:
        raise RuntimeError('External-app consent report has invalid run identity') from error
    checks = evidence.get('checks')
    cleanup = evidence.get('cleanup')
    failed_checks = [key for key in EXTERNAL_APP_CONSENT_BOOLEAN_FIELDS
                     if evidence.get(key) is not True]
    if (exit_code != 0 or report.get('passed') is not True
            or report.get('error') is not None or evidence.get('passed') is not True):
        cleanup_summary = {
            key: cleanup.get(key) for key in (
                'engineClosed', 'primaryWindowClosed', 'routerClientCount', 'pendingRequests', 'passed')
        } if isinstance(cleanup, dict) else cleanup
        raise RuntimeError(
            f'{phase} external-app consent probe did not complete: '
            f'engineError={report.get("error")!r}, failedChecks={failed_checks}, '
            f'approvedRequests={evidence.get("approvedRequests")!r}, '
            f'launchCount={evidence.get("launchCount")!r}, '
            f'deniedRequests={evidence.get("deniedRequests")!r}, cleanup={cleanup_summary!r}')
    if (exit_code != 0 or report.get('phase') != phase
            or report.get('probeMode') != EXTERNAL_APP_CONSENT_MODE
            or report.get('externalAppConsentOnly') is not True
            or report.get('externalAppConsentProbe') is not True
            or report.get('externalAppConsentRunID') != run_id
            or report.get('savedTabCapacityOnly') is not False
            or report.get('savedTabCapacityProbe') is not False
            or report.get('bitwardenStoreProbe') is not False
            or report.get('bitwardenOnboardingControl') is not False
            or report.get('abruptRecoveryProbe') is not False
            or report.get('scope') != EXTERNAL_APP_CONSENT_SCOPE
            or report.get('passed') is not True
            or report.get('localFixturesPassed') is not False
            or report.get('error') is not None
            or type(evidence.get('schema')) is not int or evidence['schema'] != 1
            or evidence.get('mode') != EXTERNAL_APP_CONSENT_MODE
            or evidence.get('scope') != EXTERNAL_APP_CONSENT_SCOPE
            or evidence.get('phase') != phase
            or evidence.get('passed') is not True
            or not isinstance(checks, list) or checks != list(EXTERNAL_APP_CONSENT_CHECKS)
            or type(evidence.get('checkCount')) is not int or evidence['checkCount'] != len(checks)
            or any(type(evidence.get(key)) is not bool or evidence[key] is not True
                   for key in EXTERNAL_APP_CONSENT_BOOLEAN_FIELDS)
            or type(evidence.get('approvedRequests')) is not int or evidence['approvedRequests'] != 2
            or type(evidence.get('launchCount')) is not int or evidence['launchCount'] != 2
            or type(evidence.get('deniedRequests')) is not int or evidence['deniedRequests'] < 6
            or not isinstance(cleanup, dict)
            or cleanup.get('mode') != EXTERNAL_APP_CONSENT_MODE
            or cleanup.get('scope') != EXTERNAL_APP_CONSENT_SCOPE
            or cleanup.get('phase') != phase or cleanup.get('runID') != run_id
            or cleanup.get('engineClosed') is not True
            or cleanup.get('primaryWindowClosed') is not True
            or type(cleanup.get('routerClientCount')) is not int or cleanup['routerClientCount'] != 0
            or type(cleanup.get('pendingRequests')) is not int or cleanup['pendingRequests'] != 0
            or cleanup.get('passed') is not True):
        raise RuntimeError(f'{phase} external-app consent evidence has mismatched mode, scope, counts, or cleanup')
    return evidence


def validate_full_fixture_report(report, phase):
    if (not isinstance(report, dict) or report.get('phase') != phase
            or report.get('probeMode') != 'full-fixture'
            or report.get('savedTabCapacityOnly') is not False
            or report.get('savedTabCapacityProbe') is not False
            or report.get('externalAppConsentOnly') is not False
            or report.get('externalAppConsentProbe') is not False):
        raise RuntimeError('Full fixture report has wrong phase or mode')


QUIT_EXIT_MODE = 'quit-exit-only'
# Bounds from the Quit menu command: the browser process, then every helper in its group.
QUIT_MAIN_EXIT_SECONDS = 15
QUIT_HELPER_EXIT_SECONDS = 10
CRASH_REPORT_SETTLE_SECONDS = 5
CRASH_REPORT_DIRECTORY = Path.home() / 'Library' / 'Logs' / 'DiagnosticReports'
CRASH_REPORT_PROCESS = 'ShaarVerification'


def read_quit_checkpoint(root, phase, pid):
    path = root / f'{phase}-quit-requested.json'
    if not path.exists():
        return None
    checkpoint = json.loads(path.read_text())
    if (not isinstance(checkpoint, dict) or checkpoint.get('schema') != 1
            or checkpoint.get('phase') != phase or checkpoint.get('pid') != pid):
        raise RuntimeError('Invalid or foreign quit checkpoint')
    return checkpoint


def last_keep_alive_sample(root, phase):
    path = root / f'{phase}-quit-keepalive.log'
    lines = path.read_text().splitlines() if path.exists() else []
    return lines[-1] if lines else None


def wait_until(condition, seconds):
    """Return elapsed seconds once condition holds, or None when the bound passes first."""
    start = time.monotonic()
    deadline = start + probe_timeout(seconds)
    while not condition():
        if time.monotonic() >= deadline:
            return None
        time.sleep(0.05)
    return time.monotonic() - start


def crash_reports_for(pid, since, directory=None):
    """Names of macOS crash reports for this probe process since the given time."""
    directory = directory or CRASH_REPORT_DIRECTORY
    names = []
    paths = [*directory.glob(f'{CRASH_REPORT_PROCESS}-*.ips'),
             *(directory / 'Retired').glob(f'{CRASH_REPORT_PROCESS}-*.ips')]
    for path in sorted(paths):
        try:
            if path.stat().st_mtime < since:
                continue
            _, body = path.read_text(errors='replace').split('\n', 1)
            report = json.loads(body)
        except (OSError, ValueError):
            continue
        if isinstance(report, dict) and report.get('pid') == pid:
            names.append(path.relative_to(directory).as_posix())
    return names


def quit_crash_reports(process, since):
    if process.returncode != 0:
        wait_until(lambda: bool(crash_reports_for(process.pid, since)), CRASH_REPORT_SETTLE_SECONDS)
    return crash_reports_for(process.pid, since)


def wait_for_quit_exit(process, root, phase, timeout):
    """Time main and helper exit from the probe's Quit command; write the phase receipt."""
    deadline = time.monotonic() + probe_timeout(timeout)
    while read_quit_checkpoint(root, phase, process.pid) is None:
        if process.poll() is not None:
            raise RuntimeError(f'{phase} exited before sending Quit ({process.returncode})')
        if time.monotonic() >= deadline:
            raise subprocess.TimeoutExpired(process.args, timeout)
        time.sleep(0.05)
    quit_requested_at = time.time()
    main_seconds = wait_until(lambda: process.poll() is not None, QUIT_MAIN_EXIT_SECONDS)
    helper_seconds = None
    crash_reports = []
    if main_seconds is not None:
        helper_seconds = wait_until(lambda: not process_group_exists(process.pid),
                                    QUIT_HELPER_EXIT_SECONDS)
        crash_reports = quit_crash_reports(process, quit_requested_at - 1)
    receipt = {
        'schema': 1, 'phase': phase, 'pid': process.pid,
        'mainExitSeconds': main_seconds, 'helpersExitSeconds': helper_seconds,
        'mainExitBoundSeconds': probe_timeout(QUIT_MAIN_EXIT_SECONDS),
        'helpersExitBoundSeconds': probe_timeout(QUIT_HELPER_EXIT_SECONDS),
        'exitCode': process.returncode, 'lastKeepAliveSample': last_keep_alive_sample(root, phase),
        'crashReports': crash_reports,
        'passed': main_seconds is not None and helper_seconds is not None
                  and process.returncode == 0 and not crash_reports,
    }
    (root / f'{phase}-quit-exit.json').write_text(json.dumps(receipt, indent=2, sort_keys=True) + '\n')
    if main_seconds is None:
        raise RuntimeError(f'{phase}: process still running {receipt["mainExitBoundSeconds"]:.0f}s after Quit; '
                           f'last sample: {receipt["lastKeepAliveSample"]}')
    if helper_seconds is None:
        raise RuntimeError(f'{phase}: helper processes still running '
                           f'{receipt["helpersExitBoundSeconds"]:.0f}s after the browser exited')
    if not receipt['passed']:
        reports = ', '.join(crash_reports) or 'none'
        raise RuntimeError(f'{phase}: browser exited {process.returncode} after Quit; crash reports: {reports}')
    return process.returncode


def validate_quit_exit_report(root, phase, report, exit_code, pending_navigation=False):
    receipt = json.loads((root / f'{phase}-quit-exit.json').read_text())
    if (not isinstance(report, dict) or report.get('phase') != phase
            or report.get('probeMode') != QUIT_EXIT_MODE
            or report.get('quitExitOnly') is not True
            or report.get('quitPendingNavigation') is not pending_navigation
            or report.get('savedTabCapacityOnly') is not False
            or report.get('externalAppConsentOnly') is not False
            or report.get('privateWindowOnly') is not False
            or report.get('bitwardenStoreProbe') is not False
            or not isinstance(receipt, dict) or receipt.get('phase') != phase
            or receipt.get('passed') is not True or receipt.get('exitCode') != exit_code):
        raise RuntimeError(f'{phase} quit-exit evidence has mismatched mode, phase, or exit timing')
    return receipt


def validate_saved_tab_capacity_report(root, phase, report, exit_code, tabs=1440):
    profiles, spaces = CAPACITY_SIZES[tabs]
    visits = profiles * 2
    scope = capacity_scope(tabs)
    if not isinstance(report, dict):
        raise RuntimeError(f'{phase} engine report must be a JSON object')
    path = root / f'{phase}-saved-tab-capacity.json'
    try:
        capacity = json.loads(path.read_text())
    except json.JSONDecodeError as error:
        raise RuntimeError(f'Malformed capacity report: {path.name}') from error
    if not isinstance(capacity, dict):
        raise RuntimeError(f'Capacity report must be a JSON object: {path.name}')
    run_id = capacity.get('runID')
    try:
        if not isinstance(run_id, str) or str(uuid.UUID(run_id)).upper() != run_id:
            raise ValueError('noncanonical UUID')
    except ValueError as error:
        raise RuntimeError('Capacity report has invalid run identity') from error
    cleanup = capacity.get('cleanup')
    checks = capacity.get('checks')
    def canonical_ids(values, count):
        if not isinstance(values, list) or len(values) != count:
            return False
        try:
            return all(isinstance(value, str) and str(uuid.UUID(value)).upper() == value
                       for value in values) and len(set(values)) == count
        except ValueError:
            return False

    profile_ids = capacity.get('profileIDs')
    space_ids = capacity.get('savedSpaceIDs')
    selected_tab_ids = capacity.get('selectedTabIDs')
    native_tab_ids = capacity.get('visitedNativeTabIDs')
    timings = capacity.get('visitTimings')
    native_ids_valid = (isinstance(native_tab_ids, list) and len(native_tab_ids) == visits
                        and all(type(value) is int and value >= 0 for value in native_tab_ids)
                        and len(set(native_tab_ids)) == visits)
    timing_valid = (isinstance(timings, list) and len(timings) == visits
                    and all(isinstance(item, dict)
                            and item.get('spaceID') == space_ids[index]
                            and item.get('profileID') in profile_ids
                            and type(item.get('nativeTabID')) is int
                            and item['nativeTabID'] == native_tab_ids[index]
                            and type(item.get('nativeLiveTabs')) is int
                            and item['nativeLiveTabs'] == index + 1
                            and type(item.get('elapsedMilliseconds')) in (int, float)
                            and math.isfinite(item['elapsedMilliseconds'])
                            and item['elapsedMilliseconds'] >= 0
                            for index, item in enumerate(timings))
                    and {item.get('profileID') for item in timings} == set(profile_ids)) if (
                                canonical_ids(profile_ids, profiles) and canonical_ids(space_ids, spaces)
                                and canonical_ids(selected_tab_ids, spaces)
                                and native_ids_valid) else False
    initial_document_ms = capacity.get('initialDocumentWaitMilliseconds')
    visits_ms = capacity.get('visitDurationMilliseconds')
    if (exit_code != 0 or report.get('phase') != phase or report.get('passed') is not True
            or report.get('probeMode') != SAVED_TAB_CAPACITY_MODE
            or report.get('savedTabCapacityOnly') is not True
            or report.get('savedTabCapacityProbe') is not True
            or report.get('savedTabCapacityRunID') != run_id
            or report.get('scope') != scope
            or report.get('localFixturesPassed') is not False
            or report.get('bitwardenStoreProbe') is not False
            or report.get('bitwardenOnboardingControl') is not False
            or report.get('abruptRecoveryProbe') is not False
            or report.get('externalAppConsentOnly') is not False
            or report.get('externalAppConsentProbe') is not False
            or report.get('error') is not None
            or type(capacity.get('schema')) is not int or capacity['schema'] != 1
            or capacity.get('phase') != phase or capacity.get('mode') != SAVED_TAB_CAPACITY_MODE
            or capacity.get('scope') != scope or capacity.get('runID') != run_id
            or capacity.get('passed') is not True or capacity.get('error') is not None
            or capacity.get('workspaceSnapshot') != 'saved-tab-capacity-workspace.json'
            or capacity.get('identityCheckpoint') != 'saved-tab-capacity-identities.json'
            or not isinstance(space_ids, list)
            or capacity.get('selectedSpaceID') not in space_ids
            or any(type(capacity.get(key)) is not int or capacity[key] != expected for key, expected in {
                'profileCount': profiles, 'spaceCount': spaces, 'savedTabs': tabs, 'visitedSpaces': visits,
                'visitedProfiles': profiles, 'initialNativeLiveTabs': 1, 'peakNativeLiveTabs': visits,
                'liveTabsAfterVisits': visits, 'unvisitedTabsMaterialized': 0,
            }.items())
            or not canonical_ids(profile_ids, profiles) or not canonical_ids(space_ids, spaces)
            or not canonical_ids(selected_tab_ids, spaces) or not native_ids_valid
            or capacity.get('initialNativeTabID') != native_tab_ids[0]
            or not timing_valid
            or type(initial_document_ms) not in (int, float)
            or not math.isfinite(initial_document_ms) or initial_document_ms < 0
            or type(visits_ms) not in (int, float) or not math.isfinite(visits_ms) or visits_ms < 0
            or not math.isclose(visits_ms, sum(item['elapsedMilliseconds'] for item in timings),
                                rel_tol=1e-6, abs_tol=0.01)
            or not isinstance(checks, list) or not checks
            or not all(isinstance(check, str) and check for check in checks)
            or not isinstance(cleanup, dict) or cleanup.get('mode') != SAVED_TAB_CAPACITY_MODE
            or cleanup.get('phase') != phase or cleanup.get('runID') != run_id
            or cleanup.get('scope') != scope
            or cleanup.get('engineClosed') is not True
            or cleanup.get('primaryWindowClosed') is not True
            or type(cleanup.get('routerClientCount')) is not int
            or cleanup['routerClientCount'] != 0 or cleanup.get('passed') is not True):
        raise RuntimeError(f'{phase} capacity evidence has mismatched mode, scope, counts, or cleanup')
    return capacity


def record_saved_tab_capacity_summary(root, tabs=1440):
    scope = capacity_scope(tabs)
    summary_path = root / 'saved-tab-capacity-summary.json'
    summary_path.unlink(missing_ok=True)
    reports = []
    for phase in ('initial', 'restart'):
        try:
            main_report = json.loads((root / f'{phase}.json').read_text())
        except json.JSONDecodeError as error:
            raise RuntimeError(f'Malformed engine report: {phase}.json') from error
        if (not isinstance(main_report, dict) or main_report.get('phase') != phase
                or main_report.get('probeMode') != SAVED_TAB_CAPACITY_MODE
                or main_report.get('savedTabCapacityOnly') is not True
                or main_report.get('savedTabCapacityProbe') is not True
                or main_report.get('scope') != scope
                or main_report.get('localFixturesPassed') is not False):
            raise RuntimeError('Capacity summary has mismatched phase or main-report scope')
        capacity = validate_saved_tab_capacity_report(root, phase, main_report, 0, tabs)
        reports.append(dict(phase=phase, passed=True, runID=capacity['runID'],
                            savedTabs=capacity['savedTabs'], visitedSpaces=capacity['visitedSpaces'],
                            visitedProfiles=capacity['visitedProfiles'], cleanup=capacity['cleanup']))
    if reports[0]['runID'] != reports[1]['runID']:
        raise RuntimeError('Capacity initial and restart evidence have different run identities')
    summary = dict(schema=1, mode=SAVED_TAB_CAPACITY_MODE, runID=reports[0]['runID'],
                   scope=scope, phases=reports, passed=True)
    temporary_path = None
    try:
        with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=root,
                                         prefix='.saved-tab-capacity-summary-',
                                         suffix='.tmp', delete=False) as temporary:
            temporary_path = Path(temporary.name)
            temporary.write(json.dumps(summary, indent=2, sort_keys=True) + '\n')
            temporary.flush()
            os.fsync(temporary.fileno())
        os.replace(temporary_path, summary_path)
    finally:
        if temporary_path is not None:
            temporary_path.unlink(missing_ok=True)
    return summary


def record_external_app_consent_summary(root):
    summary_path = root / 'external-app-consent-summary.json'
    summary_path.unlink(missing_ok=True)
    reports = []
    for phase in ('initial', 'restart'):
        try:
            main_report = json.loads((root / f'{phase}.json').read_text())
        except json.JSONDecodeError as error:
            raise RuntimeError(f'Malformed engine report: {phase}.json') from error
        evidence = validate_external_app_consent_report(root, phase, main_report, 0)
        reports.append(dict(phase=phase, passed=True, runID=evidence['runID'],
                            approvedRequests=evidence['approvedRequests'],
                            deniedRequests=evidence['deniedRequests'],
                            launchCount=evidence['launchCount'], cleanup=evidence['cleanup']))
    if reports[0]['runID'] != reports[1]['runID']:
        raise RuntimeError('External-app consent initial and restart evidence have different run identities')
    summary = dict(schema=1, mode=EXTERNAL_APP_CONSENT_MODE, runID=reports[0]['runID'],
                   scope=EXTERNAL_APP_CONSENT_SCOPE, phases=reports, passed=True)
    temporary_path = None
    try:
        with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=root,
                                         prefix='.external-app-consent-summary-',
                                         suffix='.tmp', delete=False) as temporary:
            temporary_path = Path(temporary.name)
            temporary.write(json.dumps(summary, indent=2, sort_keys=True) + '\n')
            temporary.flush()
            os.fsync(temporary.fileno())
        os.replace(temporary_path, summary_path)
    finally:
        if temporary_path is not None:
            temporary_path.unlink(missing_ok=True)
    return summary



def validate_private_multitab_report(root, phase, report, exit_code):
    path = root / f'{phase}-private-multitab.json'
    try:
        evidence = json.loads(path.read_text())
    except (OSError, ValueError) as error:
        raise RuntimeError(
            f"{phase} private multitab evidence is missing or malformed: {report.get('error')}"
        ) from error
    if (exit_code != 0 or report.get('passed') is not True
            or report.get('probeMode') != PRIVATE_MULTITAB_MODE
            or report.get('privateMultiTabOnly') is not True
            or report.get('localFixturesPassed') is not True
            or evidence.get('schema') != 1 or evidence.get('phase') != phase
            or evidence.get('passed') is not True or evidence.get('windowHidden') is not True
            or evidence.get('openedThroughMenu') is not True
            or evidence.get('savedNormalSession') is not True
            or evidence.get('tabCount') != 3 or evidence.get('cleanupPassed') is not True
            or 'saved normal window opens a hidden private window through the menu and renders three live tabs' not in report.get('checks', [])
            or 'three normal tabs navigate and render in one hidden window' not in report.get('checks', [])
            or 'normal address bar search opens a live native tab' not in report.get('checks', [])
            or parse_qs(urlparse(evidence.get('addressSearchURL', '')).query).get('q')
                != ['shaar private smoke search']):
        raise RuntimeError(f'{phase} private multitab report failed')
    for visit, entries in (('opened', evidence.get('tabs')),
                           ('reselected', evidence.get('reselected'))):
        if not isinstance(entries, list) or len(entries) != 3:
            raise RuntimeError(f'{phase} private multitab {visit} captures are incomplete')
        if sorted(entry.get('index') for entry in entries if isinstance(entry, dict)) != [0, 1, 2]:
            raise RuntimeError(f'{phase} private multitab {visit} tab indexes differ')
        for entry in entries:
            index = entry['index']
            filename = f'{phase}-private-multitab-{index}-{visit}.png'
            image = root / filename
            if (entry.get('capture') != filename
                    or entry.get('path') != f'/account/private-multitab-{phase}-{index}'
                    or not isinstance(entry.get('tabID'), str)
                    or type(entry.get('lightSamples')) is not int or entry['lightSamples'] < 48
                    or not image.is_file() or not image.read_bytes().startswith(b'\x89PNG\r\n\x1a\n')
                    or hashlib.sha256(image.read_bytes()).hexdigest() != entry.get('sha256')):
                raise RuntimeError(f'{phase} private multitab {visit} tab {index} failed capture validation')
    opened_ids = [entry['tabID'] for entry in evidence['tabs']]
    if len(set(opened_ids)) != 3 or {entry['tabID'] for entry in evidence['reselected']} != set(opened_ids):
        raise RuntimeError(f'{phase} private multitab identities differ')
    for stage in ('tab-0', 'tab-1', 'tab-2', 'search'):
        audit_path = root / f'{phase}-private-shell-{stage}.json'
        audit = json.loads(audit_path.read_text())
        if (audit.get('stage') != stage or audit.get('containerCount') != 1
                or audit.get('layerBacked') != [True]
                or audit.get('attached') is not True or audit.get('attachedInWindow') is not True
                or audit.get('nativeHidden') is not False):
            raise RuntimeError(f'{phase} private shell {stage} lacks its live layer-backed page')
    search = json.loads((root / f'{phase}-private-search.json').read_text())
    if not private_search_has_results(search, urlparse(evidence['addressSearchURL']).hostname):
        raise RuntimeError(f'{phase} private search has no authored results document')
    return evidence


def private_search_has_results(search, expected_host):
    return (search.get('host') == expected_host
            and search.get('ready') in ('interactive', 'complete')
            and type(search.get('textLength')) is int and search['textLength'] > 100)


def prepare_library_import_fixtures(root):
    fixtures = Path('Tests/BrowserCoreTests/Fixtures/BrowserImport')
    profiles = root / 'library-import'
    chrome = profiles / 'chrome'
    safari = profiles / 'safari'
    chrome.mkdir(parents=True)
    safari.mkdir()
    shutil.copyfile(fixtures / 'ChromiumBookmarks', chrome / 'Bookmarks')
    shutil.copyfile(fixtures / 'SafariBookmarks.plist', safari / 'Bookmarks.plist')
    for sql_name, profile, database_name in (
            ('ChromiumHistory.sql', chrome, 'History'),
            ('SafariHistory.sql', safari, 'History.db')):
        with sqlite3.connect(profile / database_name) as database:
            database.executescript((fixtures / sql_name).read_text())
    move_import_visits_into_retention(chrome / 'History', safari / 'History.db', time.time())


# Chromium deletes history older than 90 days, so a restarted probe would lose the
# fixture's fixed old visits. Move the valid visits so the newest is one day old;
# invalid timestamps (zero or negative) stay as they are for the importer checks.
CHROMIUM_EPOCH_OFFSET_SECONDS = 11_644_473_600
SAFARI_EPOCH_OFFSET_SECONDS = 978_307_200
ONE_DAY_SECONDS = 24 * 60 * 60


def move_import_visits_into_retention(chrome_history, safari_history, now):
    chrome_target = int((now - ONE_DAY_SECONDS + CHROMIUM_EPOCH_OFFSET_SECONDS) * 1_000_000)
    with sqlite3.connect(chrome_history) as database:
        newest = database.execute('SELECT MAX(visit_time) FROM visits WHERE visit_time > 0').fetchone()[0]
        if newest:
            delta = chrome_target - newest
            database.execute('UPDATE visits SET visit_time = visit_time + ? WHERE visit_time > 0', (delta,))
            database.execute(
                'UPDATE urls SET last_visit_time = last_visit_time + ? WHERE last_visit_time > 0', (delta,))
    safari_target = now - ONE_DAY_SECONDS - SAFARI_EPOCH_OFFSET_SECONDS
    with sqlite3.connect(safari_history) as database:
        newest = database.execute(
            'SELECT MAX(visit_time) FROM history_visits WHERE visit_time > 0').fetchone()[0]
        if newest:
            database.execute(
                'UPDATE history_visits SET visit_time = visit_time + ? WHERE visit_time > 0',
                (safari_target - newest,))


def record_find_retry(root, phase):
    directory = os.environ.get("SHAAR_RETRY_DIRECTORY")
    report = root / f"{phase}-activation.json"
    if directory and report.is_file():
        activation = json.loads(report.read_text())
        if activation.get("secondaryFindRetried") is True:
            from ci_retry import record_retry
            record_retry(Path(directory), f"{os.environ['SHAAR_RETRY_PROBE']} {phase}",
                         "secondary Find timeout", activation.get("secondaryFindAnswered") is True)


def main(argv=None):
    parser = argument_parser()
    options = parser.parse_args(argv)
    if options.private_only and not options.private_window:
        parser.error("--private-only requires --private-window")
    split_phase = options.probe_phase is not None
    if split_phase and (options.bitwarden or options.bitwarden_onboarding_control or options.abrupt_restart
                        or options.abrupt_control or options.saved_tab_capacity or options.external_app_consent
                        or options.quit_exit or options.session_recovery or options.basic_browsing
                        or options.reload_window
                        or options.dev_mode or options.local_extension_install
                        or options.library_only or options.bitwarden_only
                        or not options.probe_root):
        raise ValueError("Split probe phases require only the baseline or private-window mode and a probe root")
    include_bitwarden = (
        options.bitwarden or options.bitwarden_onboarding_control or options.bitwarden_only)
    if options.bitwarden_onboarding_control:
        print('CONTROL ONLY: two-second intro-screen age; clean first-click acceptance is not evaluated', flush=True)
    abrupt = options.abrupt_restart or options.abrupt_control
    quit_exit = options.quit_exit or options.quit_pending_navigation
    if options.saved_tab_capacity:
        print('SAVED TAB CAPACITY ONLY: no account, MV3, or full baseline claims', flush=True)
    if options.external_app_consent:
        print('EXTERNAL APP CONSENT ONLY: owned loopback; native no-launch guard enabled', flush=True)
    if options.private_window:
        print('PRIVATE WINDOW FIXTURE: owned hidden OTR windows; synthetic loopback only', flush=True)
    if options.private_multitab:
        print('PRIVATE MULTITAB: one hidden OTR window; three navigated renderer captures', flush=True)
    if quit_exit:
        print('QUIT EXIT ONLY: host Quit command with an extension installed; process exit is timed', flush=True)
    if options.quit_pending_navigation:
        print('QUIT PENDING NAVIGATION: every host window has a navigation in flight at Quit', flush=True)
    if options.session_recovery:
        print('SESSION RECOVERY ONLY: SIGKILL of the exact probe PID during saves, then restore', flush=True)
    if options.basic_browsing:
        print('BASIC BROWSING: hidden normal window, authored pages, real renderer captures, clean quit', flush=True)
    if options.reload_window:
        print('RELOAD WINDOW: hidden two-origin links, lost-window Reload and closed windows', flush=True)
    if options.dev_mode:
        print('DEV MODE: hidden local Next.js and Vite fixture pages; no desktop window', flush=True)
    if options.local_extension_install:
        print('LOCAL MV3 INSTALL: consented unpacked extension in a hidden disposable profile', flush=True)
    if options.library_only:
        print('LIBRARY ONLY: bookmarks, history, and Chrome/Safari import assertions', flush=True)
    if options.bitwarden_only:
        print('BITWARDEN ONLY: signed Chrome Web Store installation and persistence', flush=True)
    app = VERIFICATION_APP.resolve()
    require_verification_bundle_identity(app)
    root = Path(options.probe_root) if split_phase else Path(tempfile.mkdtemp(prefix="arcusis-engine-probe-"))
    phase_state_path = root / "engine-phase-state.json"
    saved_phase_state = None
    if split_phase and options.probe_phase == "restart":
        require_marked_probe_root(root, "Transferred engine probe restart")
        saved_phase_state = json.loads(phase_state_path.read_text())
        expected_mode = "private-window" if options.private_window else "baseline"
        if (saved_phase_state.get("schema") != 1 or saved_phase_state.get("phase") != "initial"
                or saved_phase_state.get("mode") != expected_mode
                or type(saved_phase_state.get("port")) is not int
                or not 1 <= saved_phase_state["port"] <= 65535
                or saved_phase_state.get("listenerClosed") is not True
                or not isinstance(saved_phase_state.get("childProcesses", []), list)):
            raise RuntimeError("Transferred engine probe state has the wrong source phase or mode")
    else:
        if split_phase:
            allowed_parents = {Path("/tmp").resolve()}
            runner_temp = os.environ.get("RUNNER_TEMP")
            if runner_temp:
                allowed_parents.add(Path(runner_temp).resolve())
            if root.parent.resolve() not in allowed_parents:
                raise RuntimeError("Split engine probe root is outside an approved temporary directory")
            if root.exists():
                raise RuntimeError(f"Split engine probe root already exists: {root}")
            root.mkdir(mode=0o700, parents=True)
        (root / ".arcusis-probe").write_text("arcusis-engine-probe-v1\n")
        (root / ".arcusis-probe").chmod(0o600)
        shutil.copytree("Tests/Fixtures/ProfileExtension", root / "Extension")
        prepare_library_import_fixtures(root)
    private_window_run_id = (
        saved_phase_state.get("privateWindowRunID") if saved_phase_state else
        str(uuid.uuid4()).upper() if options.private_window else None)
    private_window_children = list(saved_phase_state.get("childProcesses", [])) if saved_phase_state else []
    if split_phase and options.probe_phase == "restart" and options.private_window:
        initial_proof = root / "engine-private-window-initial-evidence"
        if not initial_proof.is_dir():
            raise RuntimeError("Transferred private-window state is missing initial phase evidence")
        shutil.copytree(initial_proof, Path("build/private-window-evidence") / private_window_run_id,
                        dirs_exist_ok=True)
    server = http.server.ThreadingHTTPServer(
        ("127.0.0.1", saved_phase_state["port"] if saved_phase_state else 0), Fixture)
    cross_site_server = None
    if options.reload_window:
        cross_site_server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Fixture)
        Fixture.cross_site_origin = f"http://localhost:{cross_site_server.server_port}"
        threading.Thread(target=cross_site_server.serve_forever, daemon=True).start()
    server_port = server.server_port
    if split_phase and options.probe_phase == "initial":
        (root / "engine-phase-state.json").write_text(json.dumps({
            "schema": 1, "phase": "initial",
            "mode": "private-window" if options.private_window else "baseline",
            "port": server_port, "privateWindowRunID": private_window_run_id,
            "childProcesses": [],
        }, indent=2, sort_keys=True) + "\n")
    threading.Thread(target=server.serve_forever, daemon=True).start()
    executable = app / "Contents/MacOS/ShaarVerification"
    (root / 'Downloads').mkdir(mode=0o700, exist_ok=True)
    # Probe state is scoped to the disposable test root and hidden harness.
    probe_env = dict(os.environ)
    if options.private_only:
        probe_env["SHAAR_PRIVATE_WINDOW_ONLY"] = "1"
    else:
        probe_env.pop("SHAAR_PRIVATE_WINDOW_ONLY", None)
    print(f"Probe evidence: {root}", flush=True)
    failures = []
    try:
        phases = ((options.probe_phase,) if split_phase else
                  ("initial",) if options.basic_browsing or options.reload_window or options.dev_mode
                  or options.local_extension_install
                  else ("initial", "restart"))
        for phase in phases:
            if options.private_window and phase == 'restart' and failures:
                print('SKIPPED restart: initial fixture failed; no valid seeded restart baseline', flush=True)
                break
            output = root / f"{phase}.json"
            arguments = build_engine_probe_arguments(
                executable, root, f"http://127.0.0.1:{server.server_port}/account", phase,
                include_bitwarden=include_bitwarden,
                onboarding_control=options.bitwarden_onboarding_control,
                abrupt=abrupt, saved_tab_capacity=bool(options.saved_tab_capacity),
                capacity_tabs=options.saved_tab_capacity,
                external_app_consent=options.external_app_consent,
                private_window=options.private_window,
                private_window_run_id=private_window_run_id, quit_exit=quit_exit,
                quit_pending_navigation=options.quit_pending_navigation,
                session_recovery=options.session_recovery,
                private_multitab=options.private_multitab,
                basic_browsing=options.basic_browsing, reload_window=options.reload_window,
                local_extension_install=options.local_extension_install,
                dev_mode=options.dev_mode, library_only=options.library_only,
                bitwarden_only=options.bitwarden_only)
            with (root / f"{phase}.log").open("w") as log:
                process = subprocess.Popen(arguments, stdout=log, stderr=log, start_new_session=True, env=probe_env)
                print(f"Probe PID: {process.pid}", flush=True)
                try:
                    if abrupt and phase == 'initial':
                        terminate_at_checkpoint(process, root, timeout=90, settle_seconds=35 if options.abrupt_control else 0)
                        continue
                    if options.session_recovery and phase == 'initial':
                        kill_during_session_saves(process, root, timeout=120)
                        continue
                    if quit_exit:
                        code = wait_for_quit_exit(process, root, phase, timeout=90)
                    else:
                        timeout = (280 if options.private_window else 90 if options.private_multitab else 180 if options.external_app_consent else 180 if options.saved_tab_capacity
                                   else 280)
                        code = wait_for_probe(process, root, phase, timeout=timeout)
                except subprocess.TimeoutExpired:
                    raise RuntimeError(f"{phase} timed out; see {root}/{phase}.log")
                finally:
                    stop_probe(process)
            record_find_retry(root, phase)
            if options.private_window:
                group_deadline = time.monotonic() + 10
                while process_group_exists(process.pid) and time.monotonic() < group_deadline:
                    time.sleep(0.05)
                private_window_children.append(dict(
                    phase=phase, pid=process.pid, childExited=process.poll() is not None,
                    processGroupAbsent=not process_group_exists(process.pid)))
                ensure_private_failure_reports(root, phase, private_window_run_id, code)
            if not output.exists():
                if options.private_window:
                    failures.append(f'{phase}: main report missing (exit {code})')
                    continue
                raise RuntimeError(f"{phase} failed ({code}); see {root}/{phase}.log")
            try:
                report = json.loads(output.read_text())
            except (OSError, ValueError):
                if options.private_window:
                    failures.append(f'{phase}: main report malformed')
                    continue
                raise
            if options.private_window and not isinstance(report, dict):
                failures.append(f'{phase}: main report malformed')
                continue
            if options.private_window:
                report['exitCode'] = code
                output.write_text(json.dumps(report, indent=2, sort_keys=True) + '\n')
            if options.saved_tab_capacity:
                validate_saved_tab_capacity_report(root, phase, report, code, options.saved_tab_capacity)
            elif options.library_only:
                evidence_path = root / f'{phase}-library.json'
                try:
                    evidence = json.loads(evidence_path.read_text())
                except (OSError, ValueError) as error:
                    raise RuntimeError(f'Library evidence is missing or invalid: {evidence_path}') from error
                required = {
                    'Chrome and Safari import fixtures preview their bookmarks and history',
                    'Chrome import submits bookmarks and history',
                    'Safari import submits bookmarks and history',
                    'Chrome and Safari imported Library rows stay in their selected profile',
                } if phase == 'initial' else {
                    'Chrome and Safari imported bookmarks and history persist after restart',
                }
                checks = evidence.get('checks') if isinstance(evidence, dict) else None
                if (not isinstance(evidence, dict) or code != 0
                        or report.get('probeMode') != 'library-only'
                        or report.get('libraryOnly') is not True or report.get('passed') is not True
                        or evidence.get('passed') is not True or not isinstance(checks, list)
                        or not required.issubset(checks)):
                    raise RuntimeError(
                        f'Library import assertions failed: {evidence.get("error") if isinstance(evidence, dict) else evidence}')
            elif options.bitwarden_only:
                evidence_path = root / f'{phase}-bitwarden.json'
                try:
                    evidence = json.loads(evidence_path.read_text())
                except (OSError, ValueError) as error:
                    raise RuntimeError(f'Bitwarden evidence is missing or invalid: {evidence_path}') from error
                checks = evidence.get('checks') if isinstance(evidence, dict) else None
                popup_check = (
                    f'{phase} actual Bitwarden popup reaches its email login form without entering credentials'
                    if isinstance(evidence, dict) and evidence.get('loginStepTested') is not False else
                    f'{phase} actual Bitwarden popup renders its first-run UI; login step not testable '
                    'because hidden probe clicks are limited to authored elements')
                required = {
                    f'{phase} Bitwarden is registered as a non-component store extension',
                    popup_check,
                }
                if phase == 'initial':
                    required.add(
                        'real Bitwarden store consent targets its disposable profile and source tab')
                if (not isinstance(evidence, dict) or code != 0
                        or report.get('probeMode') != 'bitwarden-only'
                        or report.get('bitwardenOnly') is not True or report.get('passed') is not True
                        or evidence.get('passed') is not True or evidence.get('phase') != phase
                        or not isinstance(checks, list) or not required.issubset(checks)):
                    raise RuntimeError(
                        f'Bitwarden Web Store assertions failed: {evidence.get("error") if isinstance(evidence, dict) else evidence}')
            elif options.external_app_consent:
                validate_external_app_consent_report(root, phase, report, code)
            elif quit_exit:
                receipt = validate_quit_exit_report(root, phase, report, code,
                                                    pending_navigation=options.quit_pending_navigation)
                print(f"{phase}: browser exited {receipt['mainExitSeconds']:.2f}s after Quit; "
                      f"helpers {receipt['helpersExitSeconds']:.2f}s later", flush=True)
            elif options.session_recovery:
                validate_session_recovery_report(report, phase)
            elif options.private_multitab:
                validate_private_multitab_report(root, phase, report, code)
            elif options.basic_browsing:
                validate_basic_browsing_report(report, phase)
            elif options.local_extension_install:
                evidence_path = root / f'{phase}-local-extension-install.json'
                try:
                    evidence = json.loads(evidence_path.read_text())
                except (OSError, ValueError) as error:
                    raise RuntimeError(f'Local MV3 install evidence is missing or invalid: {evidence_path}') from error
                try:
                    validate_local_extension_install_report(report, evidence, phase, code)
                except RuntimeError as error:
                    raise RuntimeError(
                        f"Local MV3 install report failed: {report.get('error') if isinstance(report, dict) else report}"
                    ) from error
            elif options.reload_window:
                checks = report.get('checks') if isinstance(report, dict) else None
                required = {
                    'plain reaches the second origin without a failed page or visible window',
                    'plain cross-site link reached the second site five times',
                    'fresh profile materializes its first tab in a second hidden regular window',
                    'target blank reaches the second origin without a failed page or visible window',
                    'window.open reaches the second origin without a failed page or visible window',
                    'failed-page Reload recreates a destroyed pinned tab',
                    'Reload after engine-window loss rehomes the tab without quitting',
                    'engine window closed on purpose under a failed page stays closed without quitting',
                    'clean quit closes the normal window and engine client',
                }
                if (code != 0 or not isinstance(report, dict) or report.get('phase') != phase
                        or report.get('probeMode') != 'reload-window' or report.get('passed') is not True
                        or report.get('localFixturesPassed') is not True
                        or not isinstance(checks, list) or not required.issubset(checks)):
                    raise RuntimeError(f"Reload window report failed: {report.get('error') if isinstance(report, dict) else report}")
            elif options.dev_mode:
                evidence_path = root / f'{phase}-dev-mode.json'
                try:
                    evidence = json.loads(evidence_path.read_text())
                except (OSError, ValueError) as error:
                    raise RuntimeError(f'Dev Mode evidence is missing or invalid: {evidence_path}') from error
                validate_dev_mode_report(report, evidence, phase, code)
            elif options.private_window:
                try:
                    validate_private_window_report(root, phase, report, private_only=options.private_only)
                except RuntimeError as error:
                    failure = f"{phase}: {error}"
                    failures.append(failure)
                    print(f"FAILED {failure}", flush=True)
                    continue
            else:
                validate_full_fixture_report(report, phase)
            if include_bitwarden and phase == 'restart':
                record_bitwarden_summary(root, control_only=options.bitwarden_onboarding_control)
            if abrupt and phase == 'restart':
                record_abrupt_summary(root, control_only=options.abrupt_control)
            if code != 0 or not report["passed"]:
                failure = f"{phase}: {report.get('error') or f'process exit {code}'}"
                failures.append(failure)
                print(f"FAILED {failure}", flush=True)
                if include_bitwarden and report.get("localFixturesPassed") and (root / f"{phase}-bitwarden.json").exists():
                    # Preserve cold-install failure while also collecting restart evidence.
                    continue
                if options.private_window:
                    continue
                raise RuntimeError(failure)
            print(f"{phase}: {len(report['checks'])} checks passed; Chromium {report['chromiumVersion']}", flush=True)
        if failures and not options.private_window:
            raise RuntimeError("; ".join(failures))
        if options.saved_tab_capacity:
            record_saved_tab_capacity_summary(root, options.saved_tab_capacity)
        if options.external_app_consent:
            record_external_app_consent_summary(root)
        if options.session_recovery:
            summary = record_session_recovery_summary(root)
            print(f"session recovery: {'passed' if summary['passed'] else 'FAILED'}", flush=True)
    finally:
        screenshot_directory = os.environ.get('SHAAR_V02_PROOF_SCREENSHOT_DIR')
        if screenshot_directory:
            destination = Path(screenshot_directory)
            destination.mkdir(parents=True, exist_ok=True)
            for screenshot in root.glob('*.png'):
                shutil.copy2(screenshot, destination / screenshot.name)
        STALL_RELEASE.set()
        server.shutdown()
        server.server_close()
        if cross_site_server:
            cross_site_server.shutdown()
            cross_site_server.server_close()
    if split_phase and options.probe_phase == "initial":
        listener_closed = verify_fixture_listener_closed(server_port)
        if not listener_closed:
            raise RuntimeError("Initial phase left its local fixture listener open")
        phase_state = json.loads(phase_state_path.read_text())
        phase_state["childProcesses"] = private_window_children
        phase_state["listenerClosed"] = listener_closed
        phase_state_path.write_text(json.dumps(phase_state, indent=2, sort_keys=True) + "\n")
        if failures:
            raise RuntimeError("; ".join(failures))
        if options.private_window:
            proof_directory = Path("build/private-window-evidence") / private_window_run_id
            if not proof_directory.is_dir():
                raise RuntimeError("Initial private-window probe did not produce its proof directory")
            shutil.copytree(proof_directory, root / "engine-private-window-initial-evidence")
    if options.private_window and not (split_phase and options.probe_phase == "initial"):
        summary = record_private_window_summary(
            root, listener_closed=verify_fixture_listener_closed(server.server_port),
            child_receipts=private_window_children,
            proof_directory=Path('build/private-window-evidence') / private_window_run_id,
            private_only=options.private_only)
        print(f"Redacted private evidence: {summary['proofDirectory']}", flush=True)
        if not summary['passed']:
            raise RuntimeError('; '.join(failures) or 'Private-window cleanup gate failed')


if __name__ == "__main__":
    main()
