#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Prove unsafe navigation blocking and private-window disk isolation on a release-shaped bundle.

`run` is called by prove-shipping-isolation.sh after it signs the verification bundle with the
release signing steps. It checks that the embedded engine is the pinned build, launches the hidden
basic-browsing and private-window engine fixtures with a disposable HOME and, after every app
process has exited, searches the files those runs could write for the private windows' markers:
the probe data roots, HOME, the bundle's user cache, and every file in the user temporary directory
created or changed during the run. It then writes a receipt. `check` validates that receipt for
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
import struct
import subprocess
import sys
import tempfile
import time
import uuid
from dataclasses import dataclass
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent
if str(SCRIPTS) not in sys.path:
    sys.path.insert(0, str(SCRIPTS))
from engine_fixture import UNSAFE_NAVIGATION_CHECK  # noqa: E402
from probe_runner import SYSTEM_FAULT_PREFIXES, crash_names, wait_for_helpers  # noqa: E402

ROOT = SCRIPTS.parent
REPORT_SETTLE_SECONDS = 60  # The first report on a new runner came 25 seconds after the crash.
# Schema 2 measures the engine and the signing mode instead of trusting the build arguments.
SCHEMA = 2
ENGINE_BINARY = 'Versions/Current/Chromium Framework'
LIBRARY_VALIDATION_OFF = 'com.apple.security.cs.disable-library-validation'
MH_MAGIC_64 = 0xfeedfacf
LC_UUID = 0x1b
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
    # When set, only files created or changed at or after this time are searched.
    changed_since: float | None = None
    # Resolved directories searched under their own root, so never twice.
    skip: frozenset[Path] = frozenset()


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
        libraryValidationDisabled=LIBRARY_VALIDATION_OFF in entitlement_keys,
        entitlements=entitlement_keys)


def signing_mode(signature: dict) -> str:
    identity = ('ad hoc' if signature.get('adHoc')
                else f"Team ID {signature.get('teamIdentifier')}")
    validation = 'off' if signature.get('libraryValidationDisabled') else 'on'
    return f'{identity} signature, hardened runtime, library validation {validation}'


def macho_uuid(path: Path) -> str | None:
    """LC_UUID of a thin 64-bit Mach-O file. The linker sets it; re-signing never changes it."""
    try:
        with path.open('rb') as stream:
            header = stream.read(32)
            if len(header) < 32 or struct.unpack_from('<I', header)[0] != MH_MAGIC_64:
                return None
            count, size = struct.unpack_from('<II', header, 16)
            commands = stream.read(size)
    except OSError:
        return None
    offset = 0
    for _ in range(count):
        if offset + 8 > len(commands):
            return None
        command, length = struct.unpack_from('<II', commands, offset)
        if command == LC_UUID and length >= 24 and offset + 24 <= len(commands):
            return str(uuid.UUID(bytes=commands[offset + 8:offset + 24])).upper()
        if length < 8:
            return None
        offset += length
    return None


def engine_evidence(app: Path, pinned_framework: Path) -> dict:
    """Whether the bundle embeds the engine build that fetch-engine.sh verified against the pin."""
    embedded = macho_uuid(app / 'Contents/Frameworks/Chromium Framework.framework' / ENGINE_BINARY)
    pinned = macho_uuid(pinned_framework / ENGINE_BINARY)
    return dict(embeddedUUID=embedded, pinnedUUID=pinned,
                matchesPin=embedded is not None and embedded == pinned)


def bundle_evidence(app: Path, pin: dict) -> dict:
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    return dict(
        identifier=info.get('CFBundleIdentifier'), version=info.get('CFBundleShortVersionString'),
        build=info.get('CFBundleVersion'), mockKeychain=info.get('ShaarUseMockKeychain') is True,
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


def changed_before(path: Path, since: float | None) -> bool:
    if since is None:
        return False
    try:
        details = path.stat()
    except OSError:
        return True
    # ctime moves on creation, rename and every write, so new and rewritten files both count.
    return max(details.st_mtime, details.st_ctime) < since


def scan(roots: list[ScanRoot], markers: list[Marker]) -> dict:
    """Search every regular file under the roots for any marker, in UTF-8 and UTF-16."""
    matches, scanned, unreadable = [], 0, 0
    for root in roots:
        if not root.path.is_dir():
            continue
        for directory, subdirectories, names in os.walk(root.path):
            if root.skip:
                subdirectories[:] = [name for name in subdirectories
                                     if (Path(directory) / name).resolve() not in root.skip]
            for name in names:
                path = Path(directory) / name
                if (path.is_symlink() or not path.is_file() or is_harness_output(path, root)
                        or changed_before(path, root.changed_since)):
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


def scan_roots(home: Path, temp: Path, started: float, probe_roots: list[Path],
               cache: Path, identifier: str) -> list[ScanRoot]:
    """Every place the hidden runs could write: probe roots, HOME, the app cache, and each file
    anywhere in the user temporary directory created or changed since the run started."""
    roots = [ScanRoot('probe data root', root, probe_root=True) for root in probe_roots]
    roots.append(ScanRoot('disposable HOME', home))
    roots.append(ScanRoot('user cache for the verification bundle', cache / identifier))
    known = frozenset(root.path.resolve() for root in roots)
    roots.append(ScanRoot('user temporary directory, changed during the run', temp,
                          changed_since=started, skip=known))
    return roots


def proof_scope(signature: dict, bundle: dict) -> str:
    keychain = 'mock keychain' if bundle.get('mockKeychain') else 'login keychain'
    return ('ShaarVerification harness bundle: release Swift build with testing enabled, its own '
            f'bundle identifier, no update feed and the {keychain}, embedding the pinned engine. '
            f'Signed with the release signing steps: {signing_mode(signature)}. Synthetic loopback '
            'pages, disposable HOME, no visible windows or desktop input.')


def reports_since(crashes_before: set[str], faults_before: set[str]) -> tuple[list[str], list[str]]:
    """New crash reports and new system faults. macOS writes a report some seconds after the end."""
    time.sleep(REPORT_SETTLE_SECONDS)
    return (sorted(crash_names() - crashes_before),
            sorted(crash_names(prefixes=SYSTEM_FAULT_PREFIXES) - faults_before))


def run(options) -> int:
    app = options.app.resolve()
    signature = signing_evidence(app)
    engine = engine_evidence(app, options.pinned_engine)
    bundle = bundle_evidence(app, read_json(options.pin) or {})
    evidence = options.receipt.parent
    evidence.mkdir(parents=True, exist_ok=True)
    temp = user_directory('DARWIN_USER_TEMP_DIR')
    cache = user_directory('DARWIN_USER_CACHE_DIR')
    # Whole-second slack for file systems with coarse timestamps.
    started = time.time() - 1
    crashes_before = crash_names()
    faults_before = crash_names(prefixes=SYSTEM_FAULT_PREFIXES)
    home = Path(tempfile.mkdtemp(prefix='shaar-isolation-home-')).resolve()
    navigation_code, navigation_root = run_fixture(
        'basic-browsing', app, home, evidence / 'basic-browsing.log')
    private_code, private_root = run_fixture(
        'private-window', app, home, evidence / 'private-window.log')
    wait_for_helpers(app)
    navigation = unsafe_navigation_result(navigation_code, navigation_root)
    private, markers = private_window_result(private_code, private_root)
    probe_roots = [root for root in (navigation_root, private_root) if root]
    audit = disk_audit(
        scan_roots(home, temp, started, probe_roots, cache, bundle['identifier'] or ''), markers)
    crashes, faults = reports_since(crashes_before, faults_before)
    passed = (signature['verifiedDeepStrict'] and signature['hardenedRuntime']
              and engine['matchesPin'] and navigation['passed'] and private['passed']
              and audit['passed'] and not crashes)
    receipt = dict(
        schema=SCHEMA, passed=passed, commit=options.commit,
        createdAt=datetime.datetime.now(datetime.timezone.utc).isoformat(timespec='seconds'),
        bundle=bundle, engine=engine, signature=signature, unsafeNavigation=navigation,
        privateWindow=private, postExitDiskAudit=audit, crashReports=crashes,
        systemFaults=faults, scope=proof_scope(signature, bundle))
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
    }
    errors = [f'{name} is {actual!r}, expected {wanted!r}'
              for name, (actual, wanted) in expected.items() if actual != wanted]
    required = {
        'passed': receipt.get('passed'),
        'deep strict signature': signature.get('verifiedDeepStrict'),
        'hardened runtime': signature.get('hardenedRuntime'),
        'embedded engine matches the pin': (receipt.get('engine') or {}).get('matchesPin'),
        'unsafe navigation blocked': (receipt.get('unsafeNavigation') or {}).get('passed'),
        'private window fixture': (receipt.get('privateWindow') or {}).get('passed'),
        'post-exit disk audit': (receipt.get('postExitDiskAudit') or {}).get('passed'),
    }
    errors += [f'{name} did not pass' for name, value in required.items() if value is not True]
    if receipt.get('crashReports') != []:
        errors.append('the proof run left new crash reports')
    if not isinstance(signature.get('adHoc'), bool) or not isinstance(
            signature.get('libraryValidationDisabled'), bool):
        errors.append('signing mode is not recorded')
    elif signature['libraryValidationDisabled'] and not signature['adHoc']:
        # Only ad hoc proof bundles may turn it off; a Team ID bundle must prove the shipped shape.
        errors.append('library validation is off on a Team ID signature')
    return errors


def check(options) -> int:
    pin = read_json(options.pin) or {}
    receipt = read_json(options.receipt)
    errors = receipt_errors(receipt, commit=options.commit, pin=pin,
                            version=options.bundle_version, build=options.build_version)
    for error in errors:
        print(f'error: isolation receipt {options.receipt}: {error}', file=sys.stderr)
    if errors:
        return 1
    print(f'Isolation receipt proves {options.commit}; signing: {signing_mode(receipt["signature"])}')
    return 0


def argument_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    run_parser = commands.add_parser('run', help='Run the proof against a release-signed bundle')
    run_parser.add_argument('--app', type=Path, required=True)
    run_parser.add_argument('--receipt', type=Path, required=True)
    run_parser.add_argument('--commit', required=True)
    run_parser.add_argument('--pinned-engine', type=Path, required=True,
                            help='the engine framework fetch-engine.sh verified against the pin')
    run_parser.add_argument('--pin', type=Path, default=ROOT / 'ThirdParty/ChromiumEngine/pin.json')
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
