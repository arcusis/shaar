#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Prove unsafe navigation blocking and private-window disk isolation on a release-signed bundle.

`run` is called by prove-shipping-isolation.sh after it signs the verification bundle like the
Developer ID release. It launches the hidden basic-browsing and private-window engine fixtures
with a disposable HOME. After every app process has exited, it searches each file those runs could
write for the private windows' markers, then writes a receipt. `check` validates that receipt for
`release.sh --upload`. Standard library only.
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent
if str(SCRIPTS) not in sys.path:
    sys.path.insert(0, str(SCRIPTS))
from engine_fixture import UNSAFE_NAVIGATION_CHECK  # noqa: E402
from probe_runner import crash_names  # noqa: E402

ROOT = SCRIPTS.parent
SCHEMA = 1
FIXTURE_TIMEOUT_SECONDS = 900
READ_CHUNK_BYTES = 8 << 20
# Files the fixture harness itself writes into a probe root: its reports, logs, stage markers and
# screenshots name the markers on purpose. Everything else in the root is app or engine data.
HARNESS_OUTPUT = re.compile(
    r'(initial|restart)([.-].*)?|\.arcusis-probe|engine-phase-state\.json|private-window-summary\.json')
PROBE_ROOT_LINE = re.compile(r'^Probe evidence: (/.+)$', re.MULTILINE)


@dataclass(frozen=True)
class Marker:
    name: str
    text: str

    def encodings(self) -> tuple[bytes, bytes]:
        # Chromium keeps some strings, such as Local Storage values, as UTF-16.
        return self.text.encode(), self.text.encode('utf-16-le')


@dataclass(frozen=True)
class ScanRoot:
    label: str
    path: Path
    probe_root: bool = False


def write_json(path: Path, value) -> None:
    if path.is_symlink() or (path.exists() and not path.is_file()):
        raise ValueError(f'receipt path must be a regular file: {path}')
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + '\n')


def read_json(path: Path):
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return None


def user_directory(name: str) -> Path:
    """DARWIN_USER_TEMP_DIR or DARWIN_USER_CACHE_DIR: Foundation ignores TMPDIR for these."""
    value = subprocess.run(['getconf', name], capture_output=True, text=True, check=True).stdout
    return Path(value.strip()).resolve()


def signing_evidence(app: Path) -> dict:
    details = subprocess.run(['codesign', '-dvv', str(app)], capture_output=True, text=True).stderr
    flags = re.search(r'^CodeDirectory .*flags=0x[0-9a-f]+\(([^)]*)\)', details, re.MULTILINE)
    team = re.search(r'^TeamIdentifier=(.+)$', details, re.MULTILINE)
    authority = re.search(r'^Authority=(.+)$', details, re.MULTILINE)
    verified = subprocess.run(
        ['codesign', '--verify', '--deep', '--strict', str(app)], capture_output=True).returncode == 0
    entitlements = subprocess.run(
        ['codesign', '-d', '--entitlements', '-', '--xml', str(app)], capture_output=True).stdout
    try:
        entitlement_keys = sorted(plistlib.loads(entitlements)) if entitlements else []
    except (plistlib.InvalidFileException, ValueError):
        entitlement_keys = []
    flag_names = flags.group(1).split(',') if flags else []
    return dict(
        verifiedDeepStrict=verified, hardenedRuntime='runtime' in flag_names,
        adHoc='Signature=adhoc' in details.splitlines(),
        teamIdentifier=team.group(1) if team else None,
        authority=authority.group(1) if authority else None,
        entitlements=entitlement_keys)


def bundle_evidence(app: Path, configuration: str) -> dict:
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    pin = read_json(app / 'Contents/Resources/ChromiumEngine/pin.json') or {}
    return dict(
        identifier=info.get('CFBundleIdentifier'), version=info.get('CFBundleShortVersionString'),
        build=info.get('CFBundleVersion'), configuration=configuration,
        engineReleaseTag=pin.get('releaseTag'), engineSHA256=pin.get('sha256'))


def run_fixture(mode: str, app: Path, home: Path, log: Path) -> tuple[int, Path | None]:
    """Run one engine fixture mode with the disposable HOME; return its exit code and probe root."""
    environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                       SHAAR_VERIFICATION_APP=str(app))
    with log.open('w') as output:
        try:
            code = subprocess.run(
                [sys.executable, str(SCRIPTS / 'engine_fixture.py'), f'--{mode}'], cwd=ROOT,
                env=environment, stdout=output, stderr=subprocess.STDOUT,
                timeout=FIXTURE_TIMEOUT_SECONDS, check=False).returncode
        except subprocess.TimeoutExpired:
            code = -1
    found = PROBE_ROOT_LINE.search(log.read_text(errors='replace'))
    return code, Path(found.group(1)) if found else None


def unsafe_navigation_result(code: int, root: Path | None) -> dict:
    report = read_json(root / 'initial.json') if root else None
    checks = report.get('checks') if isinstance(report, dict) else None
    blocked = isinstance(checks, list) and UNSAFE_NAVIGATION_CHECK in checks
    return dict(
        passed=code == 0 and isinstance(report, dict) and report.get('passed') is True and blocked,
        exitCode=code, check=UNSAFE_NAVIGATION_CHECK, checkPassed=blocked,
        chromiumVersion=report.get('chromiumVersion') if isinstance(report, dict) else None)


def private_window_result(code: int, root: Path | None) -> tuple[dict, list[Marker]]:
    """Summarize the private-window fixture and return the markers only its private pages wrote."""
    summary = read_json(root / 'private-window-summary.json') if root else None
    phases, markers = [], []
    for phase in ('initial', 'restart'):
        evidence = read_json(root / f'{phase}-private-window.json') if root else None
        evidence = evidence if isinstance(evidence, dict) else {}
        audit = evidence.get('privateDiskArtifactAudit')
        audit = audit if isinstance(audit, dict) else {}
        checks = evidence.get('checks') if isinstance(evidence.get('checks'), dict) else {}
        storage_marker = audit.get('privateUUIDMarker')
        if isinstance(storage_marker, str) and storage_marker:
            markers.append(Marker(f'{phase} private storage value', storage_marker))
        phases.append(dict(
            phase=phase, runID=evidence.get('runID'),
            inProcessDiskAuditPassed=audit.get('passed') is True,
            closeLeavesNoData=checks.get('productPrivateWindowCloseLeavesNoData') is True))
    run_ids = {phase['runID'] for phase in phases}
    run_id = run_ids.pop() if len(run_ids) == 1 else None
    if isinstance(run_id, str) and run_id:
        # Private page paths. The normal control page is private-window-normal-<run>, so it never
        # matches these.
        markers.append(Marker('private window page path', f'private-window-{run_id.lower()}-'))
        markers.append(Marker('private product page path', f'private-product-{run_id.lower()}'))
    passed = (code == 0 and isinstance(summary, dict) and summary.get('passed') is True
              and len(markers) == 4
              and all(phase['inProcessDiskAuditPassed'] and phase['closeLeavesNoData']
                      for phase in phases))
    return dict(passed=passed, exitCode=code, runID=run_id, phases=phases), markers


def is_harness_output(path: Path, root: ScanRoot) -> bool:
    return root.probe_root and path.parent == root.path and bool(HARNESS_OUTPUT.fullmatch(path.name))


def markers_in_file(path: Path, markers: list[Marker]) -> list[Marker]:
    """Markers found in the file, read in chunks so a large cache file never loads whole."""
    patterns = [(marker, encoded) for marker in markers for encoded in marker.encodings()]
    overlap = max((len(encoded) for _, encoded in patterns), default=1) - 1
    found, tail = set(), b''
    with path.open('rb') as stream:
        while chunk := stream.read(READ_CHUNK_BYTES):
            window = tail + chunk
            found.update(marker.name for marker, encoded in patterns if encoded in window)
            tail = window[-overlap:] if overlap else b''
    return [marker for marker in markers if marker.name in found]


def scan(roots: list[ScanRoot], markers: list[Marker]) -> dict:
    """Search every regular file under the roots for any marker, in UTF-8 and UTF-16."""
    matches, scanned, unreadable = [], 0, 0
    for root in roots:
        if not root.path.is_dir():
            continue
        for directory, _, names in os.walk(root.path):
            for name in names:
                path = Path(directory) / name
                if path.is_symlink() or not path.is_file() or is_harness_output(path, root):
                    continue
                try:
                    found = markers_in_file(path, markers)
                except OSError:
                    unreadable += 1
                    continue
                scanned += 1
                matches += [dict(location=root.label, marker=marker.name,
                                 path=str(path.relative_to(root.path))) for marker in found]
    return dict(filesScanned=scanned, unreadableFiles=unreadable, matches=matches)


def disk_audit(roots: list[ScanRoot], markers: list[Marker]) -> dict:
    result = scan(roots, markers)
    result.update(
        passed=len(markers) == 4 and result['filesScanned'] > 0 and not result['matches'],
        markers=[marker.name for marker in markers],
        locations=sorted({root.label for root in roots}))
    return result


def scan_roots(home: Path, temp: Path, temp_before: set[str], probe_roots: list[Path],
               cache: Path, identifier: str) -> list[ScanRoot]:
    """Every place the hidden runs could write: probe roots, HOME, new temp entries, the app cache."""
    roots = [ScanRoot('probe data root', root, probe_root=True) for root in probe_roots]
    roots.append(ScanRoot('disposable HOME', home))
    known = {root.resolve() for root in probe_roots} | {home.resolve()}
    for name in sorted(set(os.listdir(temp)) - temp_before):
        path = (temp / name).resolve()
        if path not in known and path.is_dir():
            roots.append(ScanRoot('new user temporary entry', path))
    roots.append(ScanRoot('user cache for the verification bundle', cache / identifier))
    return roots


def run(options) -> int:
    app = options.app.resolve()
    signature = signing_evidence(app)
    bundle = bundle_evidence(app, options.configuration)
    evidence = options.receipt.parent
    evidence.mkdir(parents=True, exist_ok=True)
    temp = user_directory('DARWIN_USER_TEMP_DIR')
    cache = user_directory('DARWIN_USER_CACHE_DIR')
    temp_before = set(os.listdir(temp))
    crashes_before = crash_names()
    home = Path(tempfile.mkdtemp(prefix='shaar-isolation-home-')).resolve()
    navigation_code, navigation_root = run_fixture(
        'basic-browsing', app, home, evidence / 'basic-browsing.log')
    private_code, private_root = run_fixture(
        'private-window', app, home, evidence / 'private-window.log')
    navigation = unsafe_navigation_result(navigation_code, navigation_root)
    private, markers = private_window_result(private_code, private_root)
    probe_roots = [root for root in (navigation_root, private_root) if root]
    audit = disk_audit(
        scan_roots(home, temp, temp_before, probe_roots, cache, bundle['identifier'] or ''), markers)
    crashes = sorted(crash_names() - crashes_before)
    passed = (signature['verifiedDeepStrict'] and signature['hardenedRuntime']
              and navigation['passed'] and private['passed'] and audit['passed'] and not crashes)
    receipt = dict(
        schema=SCHEMA, passed=passed, commit=options.commit,
        createdAt=datetime.datetime.now(datetime.timezone.utc).isoformat(timespec='seconds'),
        bundle=bundle, signature=signature, unsafeNavigation=navigation, privateWindow=private,
        postExitDiskAudit=audit, crashReports=crashes,
        scope=('Hidden verification bundle signed like the Developer ID release with the hardened '
               'runtime. Synthetic loopback pages, disposable HOME, no visible windows or desktop input.'))
    write_json(options.receipt, receipt)
    print(json.dumps(receipt, indent=2, sort_keys=True))
    if passed:
        for path in (home, *probe_roots):
            shutil.rmtree(path, ignore_errors=True)
        return 0
    print(f'Isolation proof failed; evidence kept in {home} and {", ".join(map(str, probe_roots))}',
          file=sys.stderr)
    return 1


def receipt_errors(receipt, *, commit: str, pin: dict, version: str, build: str) -> list[str]:
    """Reasons a receipt does not prove this release; empty when it does."""
    if not isinstance(receipt, dict) or receipt.get('schema') != SCHEMA:
        return ['receipt is missing or has an unknown schema']
    bundle = receipt.get('bundle') if isinstance(receipt.get('bundle'), dict) else {}
    signature = receipt.get('signature') if isinstance(receipt.get('signature'), dict) else {}
    expected = {
        'commit': (receipt.get('commit'), commit),
        'engine release tag': (bundle.get('engineReleaseTag'), pin.get('releaseTag')),
        'engine SHA-256': (bundle.get('engineSHA256'), pin.get('sha256')),
        'app version': (bundle.get('version'), version),
        'build number': (bundle.get('build'), build),
        'build configuration': (bundle.get('configuration'), 'release'),
    }
    errors = [f'{name} is {actual!r}, expected {wanted!r}'
              for name, (actual, wanted) in expected.items() if actual != wanted]
    required = {
        'passed': receipt.get('passed'),
        'deep strict signature': signature.get('verifiedDeepStrict'),
        'hardened runtime': signature.get('hardenedRuntime'),
        'unsafe navigation blocked': (receipt.get('unsafeNavigation') or {}).get('passed'),
        'private window fixture': (receipt.get('privateWindow') or {}).get('passed'),
        'post-exit disk audit': (receipt.get('postExitDiskAudit') or {}).get('passed'),
    }
    errors += [f'{name} did not pass' for name, value in required.items() if value is not True]
    if receipt.get('crashReports') != []:
        errors.append('the proof run left new crash reports')
    return errors


def check(options) -> int:
    pin = read_json(options.pin) or {}
    errors = receipt_errors(read_json(options.receipt), commit=options.commit, pin=pin,
                            version=options.bundle_version, build=options.build_version)
    for error in errors:
        print(f'error: isolation receipt {options.receipt}: {error}', file=sys.stderr)
    return 1 if errors else 0


def argument_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    run_parser = commands.add_parser('run', help='Run the proof against a release-signed bundle')
    run_parser.add_argument('--app', type=Path, required=True)
    run_parser.add_argument('--receipt', type=Path, required=True)
    run_parser.add_argument('--commit', required=True)
    run_parser.add_argument('--configuration', choices=('release', 'debug'), required=True)
    check_parser = commands.add_parser('check', help='Validate a receipt for a release')
    check_parser.add_argument('--receipt', type=Path, required=True)
    check_parser.add_argument('--commit', required=True)
    check_parser.add_argument('--pin', type=Path, default=ROOT / 'ThirdParty/ChromiumEngine/pin.json')
    check_parser.add_argument('--bundle-version', required=True)
    check_parser.add_argument('--build-version', required=True)
    return parser


def main(argv=None) -> int:
    options = argument_parser().parse_args(argv)
    return run(options) if options.command == 'run' else check(options)


if __name__ == '__main__':
    raise SystemExit(main())
