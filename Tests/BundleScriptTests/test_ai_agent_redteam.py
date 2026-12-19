# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Adversarial local-IPC security contract tests for Shaar AI agent control (#3999).

Exercises real macOS filesystem, Unix domain socket, and ad-hoc code-signing
primitives alongside reference security contracts for the ShaarAgentProtocol API:
  - AgentIPCFrame / AgentFrameReader / validateJSONNestingDepth
  - AgentEndpointDiscovery
  - AgentStringSanitizer
  - AgentTrustTier / AgentPeerKey
  - AgentApprovalStateMachine
  - Approval store anti-rollback & MAS exclusion invariants
"""

from __future__ import annotations

import errno
import hashlib
import hmac
import json
import os
import plistlib
import re
import shutil
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import unittest
from dataclasses import dataclass, field
from enum import Enum
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
SUN_PATH_MAX_UTF8_BYTES = 103  # Darwin sockaddr_un.sun_path is char[104] including NUL.
MAX_FRAME_BYTES = 1024 * 1024
MAX_JSON_DEPTH = 32
MAX_DISPLAY_NAME_BYTES = 64
GLOBAL_APPROVAL_QUEUE_CAP = 8
UNVERIFIED_APPROVAL_QUEUE_CAP = 2
APPROVAL_ARMING_DELAY_SECONDS = 0.500


# ---------------------------------------------------------------------------
# Reference Security Oracles mirroring locked-down ShaarAgentProtocol contracts
# ---------------------------------------------------------------------------


class ProtocolContractError(ValueError):
    """Structured rejection raised by reference protocol validators."""


def encode_ipc_frame(payload: bytes, max_frame_bytes: int = MAX_FRAME_BYTES) -> bytes:
    """Reference contract for AgentIPCFrame.encode."""
    if not payload:
        raise ProtocolContractError("emptyFrame")
    if len(payload) > max_frame_bytes:
        raise ProtocolContractError("frameTooLarge")
    return struct.pack(">I", len(payload)) + payload


class ReferenceAgentFrameReader:
    """Reference contract for AgentFrameReader (streaming length-prefixed frames)."""

    def __init__(self, max_frame_bytes: int = MAX_FRAME_BYTES) -> None:
        self.max_frame_bytes = max_frame_bytes
        self._buffer = bytearray()
        self._expected_length: int | None = None
        self._poisoned = False

    def feed(self, chunk: bytes) -> list[bytes]:
        if self._poisoned:
            raise ProtocolContractError("readerPoisoned")
        self._buffer.extend(chunk)
        frames: list[bytes] = []
        while True:
            if self._expected_length is None:
                if len(self._buffer) < 4:
                    break
                length = struct.unpack(">I", self._buffer[:4])[0]
                if length == 0:
                    self._poisoned = True
                    self._buffer.clear()
                    raise ProtocolContractError("emptyFrame")
                if length > self.max_frame_bytes:
                    self._poisoned = True
                    self._buffer.clear()
                    raise ProtocolContractError("frameTooLarge")
                self._expected_length = length
                del self._buffer[:4]
            if len(self._buffer) < self._expected_length:
                break
            frame = bytes(self._buffer[: self._expected_length])
            del self._buffer[: self._expected_length]
            self._expected_length = None
            frames.append(frame)
        return frames


def validate_json_nesting_depth(data: bytes, max_depth: int = MAX_JSON_DEPTH) -> None:
    """Reference contract for validateJSONNestingDepth (iterative O(1)-stack byte scanner).

    Rejects malformed UTF-8, embedded NUL, unpaired UTF-16 surrogates, negative/unbalanced
    closing depth, and container nesting beyond max_depth, while accurately tracking
    backslash escapes inside JSON strings (including even backslash counts before quotes).
    """
    if b"\x00" in data:
        raise ProtocolContractError("embeddedNul")
    try:
        text = data.decode("utf-8", errors="strict")
    except UnicodeDecodeError as error:
        raise ProtocolContractError("invalidUTF8") from error

    depth = 0
    in_string = False
    escaped = False
    index = 0
    length = len(text)
    while index < length:
        ch = text[index]
        if in_string:
            if escaped:
                if ch == "u":
                    hex_digits = text[index + 1 : index + 5]
                    if len(hex_digits) < 4 or not re.fullmatch(r"[0-9a-fA-F]{4}", hex_digits):
                        raise ProtocolContractError("invalidUnicodeEscape")
                    code_unit = int(hex_digits, 16)
                    if 0xD800 <= code_unit <= 0xDBFF:
                        # High surrogate must be immediately followed by \uDC00..\uDFFF.
                        low_prefix = text[index + 5 : index + 7]
                        low_hex = text[index + 7 : index + 11]
                        if (
                            low_prefix != "\\u"
                            or len(low_hex) < 4
                            or not re.fullmatch(r"[0-9a-fA-F]{4}", low_hex)
                            or not (0xDC00 <= int(low_hex, 16) <= 0xDFFF)
                        ):
                            raise ProtocolContractError("unpairedSurrogate")
                        index += 10
                    elif 0xDC00 <= code_unit <= 0xDFFF:
                        raise ProtocolContractError("unpairedSurrogate")
                    else:
                        index += 4
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                in_string = False
            elif ord(ch) < 0x20:
                raise ProtocolContractError("unescapedControlChar")
        else:
            if ch == '"':
                in_string = True
                escaped = False
            elif ch in "{[":
                depth += 1
                if depth > max_depth:
                    raise ProtocolContractError("nestingDepthExceeded")
            elif ch in "}]":
                depth -= 1
                if depth < 0:
                    raise ProtocolContractError("unbalancedCloser")
        index += 1
    if in_string or depth != 0:
        raise ProtocolContractError("unterminatedJSON")


_ANSI_SEQUENCE_RE = re.compile(
    r"(?:"
    r"\u009b[0-?]*[ -/]*[@-~]"  # 8-bit C1 CSI sequence (U+009B replaces ESC [)
    r"|\u009d[^\x07\x1b\u009c]*(?:\x07|\x1b\\|\u009c)?"  # 8-bit C1 OSC sequence
    r"|\x1b(?:"
    r"\[[0-?]*[ -/]*[@-~]"  # 7-bit CSI sequence
    r"|\][^\x07\x1b]*(?:\x07|\x1b\\)?"  # 7-bit OSC sequence
    r"|[PX^_][^\x1b]*(?:\x1b\\)?"  # DCS/SOS/PM/APC sequence
    r"|[@-Z\\-_]"  # 2-byte ESC sequence
    r"))"
)


def _is_forbidden_display_scalar(codepoint: int) -> bool:
    if codepoint < 0x20 or 0x7F <= codepoint <= 0x9F:
        return True
    if codepoint in (
        0x00AD,  # Soft hyphen
        0x061C,  # Arabic letter mark
        0x200B, 0x200C, 0x200D, 0x200E, 0x200F,  # Zero-width & LRM/RLM
        0x2028, 0x2029,  # Line / paragraph separator
        0x2060,  # Word joiner
        0xFEFF,  # BOM / ZWNBSP
    ):
        return True
    if 0x202A <= codepoint <= 0x202E or 0x2066 <= codepoint <= 0x2069:
        return True
    if 0xE0000 <= codepoint <= 0xE007F:
        return True
    return False


def sanitize_agent_display_name(raw: str, max_bytes: int = MAX_DISPLAY_NAME_BYTES) -> str:
    """Reference contract for AgentStringSanitizer.sanitizeDisplayName."""
    # Bound input window upfront so 100 KB inputs never trigger expensive full scans.
    bounded = raw[: max_bytes * 4]
    without_ansi = _ANSI_SEQUENCE_RE.sub("", bounded)
    filtered = "".join(
        " " if ch in "\t\r\n" else ("" if _is_forbidden_display_scalar(ord(ch)) else ch)
        for ch in without_ansi
    )
    collapsed = re.sub(r" +", " ", filtered).strip()
    encoded = collapsed.encode("utf-8")
    if len(encoded) > max_bytes:
        # Truncate cleanly on UTF-8 character boundary.
        encoded = encoded[:max_bytes].decode("utf-8", errors="ignore").encode("utf-8")
    return encoded.decode("utf-8")


class AgentTrustTier(Enum):
    SHAAR_SIGNED = "shaarSigned"
    VERIFIED_DEVELOPER = "verifiedDeveloper"
    APPLE_PLATFORM = "applePlatform"
    UNVERIFIED = "unverified"


WRAPPER_EXECUTABLES = frozenset({
    "shaar",
    "sh", "bash", "zsh", "dash", "fish", "tcsh", "csh", "ksh",
    "python", "python3", "node", "deno", "bun", "ruby", "perl", "php", "swift",
    "osascript", "env", "xargs", "nohup", "make", "ssh", "tmux", "screen", "launchd",
})

WRAPPER_BUNDLE_IDS = frozenset({
    "com.arcusis.browser.cli",
    "com.apple.Terminal",
    "com.googlecode.iterm2",
    "com.mitchellh.ghostty",
    "io.alacritty",
    "com.github.wez.wezterm",
    "net.kovidgoyal.kitty",
})


@dataclass(frozen=True)
class PeerCodeSignInfo:
    executable_name: str
    signing_identifier: str | None
    team_identifier: str | None
    cdhash_hex: str
    is_adhoc: bool
    is_apple_anchor_valid: bool
    has_hardened_runtime: bool
    is_debugged: bool = False
    start_time_ns: int = 100
    child_start_time_ns: int = 200


def classify_peer(info: PeerCodeSignInfo) -> tuple[AgentTrustTier, str, bool]:
    """Reference contract for AgentTrustTier + AgentPeerKey derivation.

    Returns (trust_tier, peer_key, eligible_for_persistent_approval).
    """
    # Parent-start-time > child-start-time signals PID reuse during PPID walk.
    if info.start_time_ns > info.child_start_time_ns:
        return (AgentTrustTier.UNVERIFIED, f"unverified:pidreuse:{info.cdhash_hex}", False)

    # Ad-hoc, invalid anchor, debugged, or non-hardened-runtime peers cannot be verified.
    if (
        info.is_adhoc
        or not info.is_apple_anchor_valid
        or info.is_debugged
        or not info.has_hardened_runtime
        or not info.signing_identifier
    ):
        return (AgentTrustTier.UNVERIFIED, f"unverified:cdhash:{info.cdhash_hex}", False)

    # Wrapper binaries and terminals collapse unrelated callers and can never hold persistent trust.
    if info.executable_name in WRAPPER_EXECUTABLES or info.signing_identifier in WRAPPER_BUNDLE_IDS:
        return (AgentTrustTier.UNVERIFIED, f"wrapper:{info.signing_identifier}:{info.cdhash_hex}", False)

    if info.team_identifier == "F9Z784RA6D" and info.signing_identifier == "com.arcusis.browser":
        return (AgentTrustTier.SHAAR_SIGNED, f"team:{info.team_identifier}:{info.signing_identifier}", True)

    if info.team_identifier:
        return (
            AgentTrustTier.VERIFIED_DEVELOPER,
            f"team:{info.team_identifier}:{info.signing_identifier}",
            True,
        )

    return (AgentTrustTier.UNVERIFIED, f"unverified:cdhash:{info.cdhash_hex}", False)


@dataclass
class PendingApproval:
    request_id: str
    peer_key: str
    trust_tier: AgentTrustTier
    display_name: str
    presented_at: float
    armed_since: float | None


class ReferenceApprovalStateMachine:
    """Reference contract for AgentApprovalStateMachine."""

    def __init__(
        self,
        global_cap: int = GLOBAL_APPROVAL_QUEUE_CAP,
        unverified_cap: int = UNVERIFIED_APPROVAL_QUEUE_CAP,
        arming_delay: float = APPROVAL_ARMING_DELAY_SECONDS,
    ) -> None:
        self.global_cap = global_cap
        self.unverified_cap = unverified_cap
        self.arming_delay = arming_delay
        self.pending: list[PendingApproval] = []
        self.persisted_approvals: set[str] = set()
        self.window_is_key = True

    def enqueue(
        self,
        request_id: str,
        peer_key: str,
        trust_tier: AgentTrustTier,
        display_name: str,
        now: float,
    ) -> str:
        # Duplicate peer coalescing keyed strictly by peer_key (never display_name).
        for existing in self.pending:
            if existing.peer_key == peer_key:
                return "coalesced"
        if len(self.pending) >= self.global_cap:
            return "rejected_global_cap"
        if trust_tier == AgentTrustTier.UNVERIFIED:
            unverified_count = sum(1 for item in self.pending if item.trust_tier == AgentTrustTier.UNVERIFIED)
            if unverified_count >= self.unverified_cap:
                return "rejected_unverified_cap"
        self.pending.append(
            PendingApproval(
                request_id=request_id,
                peer_key=peer_key,
                trust_tier=trust_tier,
                display_name=display_name,
                presented_at=now,
                armed_since=now if self.window_is_key else None,
            )
        )
        return "queued"

    def resign_key(self) -> None:
        self.window_is_key = False
        for item in self.pending:
            item.armed_since = None

    def become_key(self, now: float) -> None:
        self.window_is_key = True
        for item in self.pending:
            item.armed_since = now

    def disconnect(self, request_id: str) -> bool:
        before = len(self.pending)
        self.pending = [item for item in self.pending if item.request_id != request_id]
        return len(self.pending) < before

    def deny(self, request_id: str) -> bool:
        return self.disconnect(request_id)

    def approve(self, request_id: str, now: float, persist: bool = False) -> str:
        match = next((item for item in self.pending if item.request_id == request_id), None)
        if match is None:
            return "rejected_disconnected_or_unknown"
        if not self.window_is_key or match.armed_since is None:
            return "rejected_not_key"
        if (now - match.armed_since) < self.arming_delay:
            return "rejected_arming_delay"
        self.pending.remove(match)
        if persist and match.trust_tier != AgentTrustTier.UNVERIFIED:
            self.persisted_approvals.add(match.peer_key)
        return "approved"


def validate_cli_install_paths(bundle_path: str, target_link: Path) -> str:
    """Reference contract for AgentEndpointDiscovery / PATH symlink installer."""
    resolved_bundle = os.path.realpath(bundle_path)
    forbidden_prefixes = ("/Volumes/", "/tmp/", "/private/tmp/")
    if "/AppTranslocation/" in bundle_path or "/AppTranslocation/" in resolved_bundle:
        return "refused_app_translocation"
    if any(
        bundle_path.startswith(prefix) or resolved_bundle.startswith(prefix)
        for prefix in forbidden_prefixes
    ):
        return "refused_untrusted_volume_or_tmp"
    if "/var/folders/" in resolved_bundle:
        return "refused_ephemeral_var_folders"

    try:
        st = os.lstat(target_link)
    except FileNotFoundError:
        return "allowed_fresh_install"

    if not stat.S_ISLNK(st.st_mode):
        return "refused_foreign_regular_file"

    existing_target = os.readlink(target_link)
    if not re.search(r"/Shaar[^/]*\.app/Contents/(?:MacOS|Helpers)/shaar$", existing_target):
        return "refused_unrelated_symlink"
    return "allowed_replace_shaar_symlink"


def open_verified_owner_directory(directory: Path) -> int:
    """Hardened directory open that defeats WorkspaceProcessLock's symlink race."""
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
    fd = os.open(directory, flags)
    try:
        st = os.fstat(fd)
        if not stat.S_ISDIR(st.st_mode):
            raise ProtocolContractError("notDirectory")
        if st.st_uid != os.geteuid():
            raise ProtocolContractError("wrongOwner")
        if stat.S_IMODE(st.st_mode) != 0o700:
            raise ProtocolContractError("insecurePermissions")
        return fd
    except Exception:
        os.close(fd)
        raise


# ---------------------------------------------------------------------------
# 1. Socket Symlink / TOCTOU / sun_path / Squatting Tests
# ---------------------------------------------------------------------------


class SocketPathAndSymlinkAttackTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(dir="/tmp", prefix="sr-")
        self.root = Path(self.temp.name)

    def tearDown(self) -> None:
        self.temp.cleanup()

    def test_sun_path_103_vs_104_utf8_byte_boundary(self) -> None:
        base = str(self.root) + "/"
        self.assertLess(len(base.encode("utf-8")), 90)

        # Exactly 103 UTF-8 bytes MUST bind on macOS.
        exact_103 = base + ("a" * (SUN_PATH_MAX_UTF8_BYTES - len(base.encode("utf-8"))))
        self.assertEqual(len(exact_103.encode("utf-8")), 103)
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            srv.bind(exact_103)
        finally:
            srv.close()

        # 104 UTF-8 bytes leaves no room for NUL terminator and MUST fail.
        exact_104 = base + ("b" * (104 - len(base.encode("utf-8"))))
        self.assertEqual(len(exact_104.encode("utf-8")), 104)
        srv2 = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            with self.assertRaises(OSError):
                srv2.bind(exact_104)
        finally:
            srv2.close()

        # Multi-byte Unicode path: character count < 103, UTF-8 byte count == 104 -> MUST fail.
        # Hebrew letter alef (U+05D0) is 2 UTF-8 bytes per character.
        remaining = 104 - len(base.encode("utf-8"))
        hebrew_count = remaining // 2
        pad = "x" * (remaining - hebrew_count * 2)
        unicode_104 = base + ("\u05d0" * hebrew_count) + pad
        self.assertLess(len(unicode_104), 103)
        self.assertEqual(len(unicode_104.encode("utf-8")), 104)
        srv3 = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            with self.assertRaises(OSError):
                srv3.bind(unicode_104)
        finally:
            srv3.close()

    def test_directory_symlink_race_vs_hardened_nofollow_open(self) -> None:
        # Reproduce the exact vulnerability pattern in WorkspaceProcessLock.swift:26-28
        # and SnapshotFile.swift:114-116: createDirectory + setAttributes follows symlinks.
        attacker_dir = self.root / "attacker-target"
        attacker_dir.mkdir(mode=0o755)
        os.chmod(attacker_dir, 0o755)
        symlink_dir = self.root / "agent"
        os.symlink(attacker_dir, symlink_dir)

        # Naive pattern silently follows symlink and chmods the victim/attacker target.
        os.makedirs(symlink_dir, mode=0o700, exist_ok=True)
        os.chmod(symlink_dir, 0o700)
        self.assertEqual(stat.S_IMODE(os.stat(attacker_dir).st_mode), 0o700)

        # Hardened O_RDONLY | O_DIRECTORY | O_NOFOLLOW rejects symlink (ENOTDIR on Darwin, ELOOP on POSIX).
        with self.assertRaises(OSError) as ctx:
            open_verified_owner_directory(symlink_dir)
        self.assertIn(ctx.exception.errno, (errno.ELOOP, errno.ENOTDIR))

        # Real directory with overly broad 0755 permissions is also rejected.
        broad_dir = self.root / "broad-agent"
        broad_dir.mkdir(mode=0o755)
        os.chmod(broad_dir, 0o755)
        with self.assertRaisesRegex(ProtocolContractError, "insecurePermissions"):
            open_verified_owner_directory(broad_dir)

        # Real owner-only 0700 directory passes cleanly.
        safe_dir = self.root / "safe-agent"
        safe_dir.mkdir(mode=0o700)
        os.chmod(safe_dir, 0o700)
        fd = open_verified_owner_directory(safe_dir)
        os.close(fd)

    def test_rogue_socket_squatting_and_atomic_bind_rename_eviction(self) -> None:
        sock_dir = self.root / "s"
        sock_dir.mkdir(mode=0o700)
        os.chmod(sock_dir, 0o700)
        control_sock = sock_dir / "control.sock"

        # Attacker squats on control.sock before Shaar starts.
        rogue = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            rogue.bind(str(control_sock))
            rogue.listen(1)

            # Direct bind collides with EADDRINUSE.
            naive = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            try:
                with self.assertRaises(OSError) as ctx:
                    naive.bind(str(control_sock))
                self.assertEqual(ctx.exception.errno, errno.EADDRINUSE)
            finally:
                naive.close()

            # After acquiring WorkspaceProcessLock, atomic bind(tmp) + listen + replace
            # evicts the rogue squatter without an unlink->bind TOCTOU window.
            staged_sock = sock_dir / ".control.new.sock"
            legit = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            try:
                legit.bind(str(staged_sock))
                legit.listen(1)
                os.replace(staged_sock, control_sock)

                # New client reaches legit server, NOT rogue squatter.
                client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                try:
                    client.connect(str(control_sock))
                    accepted, _ = legit.accept()
                    try:
                        client.sendall(b"ping")
                        self.assertEqual(accepted.recv(4), b"ping")
                    finally:
                        accepted.close()
                finally:
                    client.close()
            finally:
                legit.close()
        finally:
            rogue.close()


# ---------------------------------------------------------------------------
# 2. Peer Identity / Ad-Hoc Spoofing / Wrapper Collapse Tests
# ---------------------------------------------------------------------------


class PeerIdentityAndCodeSigningAttackTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "macOS codesign required")
    def test_adhoc_codesign_spoofs_identifier_without_team_id(self) -> None:
        """Prove empirically that `codesign -s - -i com.arcusis.browser` spoofs Identifier."""
        with tempfile.TemporaryDirectory(prefix="shaar-rt-sign-") as tmp:
            spoof_bin = Path(tmp) / "spoof-agent"
            shutil.copyfile("/usr/bin/true", spoof_bin)
            os.chmod(spoof_bin, 0o755)
            subprocess.run(
                [
                    "codesign", "--force", "--timestamp=none",
                    "--sign", "-", "--identifier", "com.arcusis.browser",
                    str(spoof_bin),
                ],
                check=True,
                capture_output=True,
                text=True,
            )
            details = subprocess.run(
                ["codesign", "-dvv", str(spoof_bin)],
                check=True,
                capture_output=True,
                text=True,
            ).stderr

            self.assertIn("Identifier=com.arcusis.browser", details)
            self.assertIn("Signature=adhoc", details)
            self.assertIn("TeamIdentifier=not set", details)

        # Contract verification: ad-hoc spoof MUST classify as UNVERIFIED and never match Shaar.
        tier, key, persistable = classify_peer(
            PeerCodeSignInfo(
                executable_name="spoof-agent",
                signing_identifier="com.arcusis.browser",
                team_identifier=None,
                cdhash_hex="deadbeef" * 5,
                is_adhoc=True,
                is_apple_anchor_valid=False,
                has_hardened_runtime=False,
            )
        )
        self.assertEqual(tier, AgentTrustTier.UNVERIFIED)
        self.assertFalse(persistable)
        self.assertNotEqual(key, "team:F9Z784RA6D:com.arcusis.browser")

    def test_wrapper_process_identity_collapse_and_pid_reuse_downgrade(self) -> None:
        for wrapper_name, bundle_id in (
            ("shaar", "com.arcusis.browser.cli"),
            ("bash", "com.apple.bash"),
            ("python3", "org.python.python"),
            ("node", "org.nodejs.node"),
            ("Terminal", "com.apple.Terminal"),
        ):
            with self.subTest(wrapper=wrapper_name):
                tier, _key, persistable = classify_peer(
                    PeerCodeSignInfo(
                        executable_name=wrapper_name,
                        signing_identifier=bundle_id,
                        team_identifier="F9Z784RA6D" if wrapper_name == "shaar" else "TEAM123456",
                        cdhash_hex="11223344" * 5,
                        is_adhoc=False,
                        is_apple_anchor_valid=True,
                        has_hardened_runtime=True,
                    )
                )
                self.assertEqual(tier, AgentTrustTier.UNVERIFIED)
                self.assertFalse(persistable)

        # PID reuse during PPID walk (parent start_time > child start_time) MUST downgrade.
        tier, key, persistable = classify_peer(
            PeerCodeSignInfo(
                executable_name="TrustedIDE",
                signing_identifier="com.trusted.ide",
                team_identifier="ABCD123456",
                cdhash_hex="abcdef01" * 5,
                is_adhoc=False,
                is_apple_anchor_valid=True,
                has_hardened_runtime=True,
                start_time_ns=500,
                child_start_time_ns=200,
            )
        )
        self.assertEqual(tier, AgentTrustTier.UNVERIFIED)
        self.assertIn("pidreuse", key)
        self.assertFalse(persistable)

        # Debugged or missing-hardened-runtime trusted binary (DYLD injection vector) MUST downgrade.
        for kwargs in (
            {"is_debugged": True, "has_hardened_runtime": True},
            {"is_debugged": False, "has_hardened_runtime": False},
        ):
            tier, _key, persistable = classify_peer(
                PeerCodeSignInfo(
                    executable_name="TrustedIDE",
                    signing_identifier="com.trusted.ide",
                    team_identifier="ABCD123456",
                    cdhash_hex="abcdef01" * 5,
                    is_adhoc=False,
                    is_apple_anchor_valid=True,
                    **kwargs,
                )
            )
            self.assertEqual(tier, AgentTrustTier.UNVERIFIED)
            self.assertFalse(persistable)


# ---------------------------------------------------------------------------
# 3. Client-Supplied Agent Name Spoofing Tests
# ---------------------------------------------------------------------------


class AgentNameSpoofingAndSanitizerTests(unittest.TestCase):
    def test_sanitizer_neutralizes_bidi_newlines_nul_ansi_zwsp_and_oversized(self) -> None:
        cases = [
            ("bidi_rlo", "Agent\u202Egpj.exe", "Agentgpj.exe"),
            ("bidi_isolates", "\u2066Trusted\u2069\u200E\u200F\u061C", "Trusted"),
            ("newlines", "Claude\nVerified by Arcusis\r\nSafe", "Claude Verified by Arcusis Safe"),
            ("unicode_line_sep", "Claude\u2028Verified\u2029Safe", "ClaudeVerifiedSafe"),
            ("nul_byte", "Claude\x00Hidden", "ClaudeHidden"),
            ("ansi_csi", "\x1b[31mVerified\x1b[0m", "Verified"),
            ("ansi_osc52", "\x1b]52;c;ZXZpbA==\x07Agent", "Agent"),
            ("c1_csi", "\u009b31mSpoof", "Spoof"),
            ("zwsp_bom_tags", "Cl\u200Baude\uFEFF\U000E0041Code", "ClaudeCode"),
        ]
        for label, payload, expected in cases:
            with self.subTest(case=label):
                sanitized = sanitize_agent_display_name(payload)
                self.assertEqual(sanitized, expected)
                for ch in sanitized:
                    self.assertFalse(_is_forbidden_display_scalar(ord(ch)))

        # 100 KB name must be strictly capped to MAX_DISPLAY_NAME_BYTES.
        oversized = "A" * 102_400
        sanitized_oversized = sanitize_agent_display_name(oversized)
        self.assertLessEqual(len(sanitized_oversized.encode("utf-8")), MAX_DISPLAY_NAME_BYTES)

    def test_colliding_names_with_different_peer_keys_stay_isolated(self) -> None:
        sm = ReferenceApprovalStateMachine()
        self.assertEqual(
            sm.enqueue("req-1", "team:TEAM123456:com.example.agent", AgentTrustTier.VERIFIED_DEVELOPER, "Claude Code", 0.0),
            "queued",
        )
        # Attacker supplies identical display name "Claude Code" with a different peer key.
        self.assertEqual(
            sm.enqueue("req-2", "unverified:cdhash:deadbeef", AgentTrustTier.UNVERIFIED, "Claude Code", 0.0),
            "queued",
        )
        self.assertEqual(len(sm.pending), 2)
        self.assertEqual(sm.approve("req-1", now=1.0, persist=True), "approved")
        self.assertIn("team:TEAM123456:com.example.agent", sm.persisted_approvals)
        self.assertNotIn("unverified:cdhash:deadbeef", sm.persisted_approvals)


# ---------------------------------------------------------------------------
# 4. Framing & JSON Nesting Depth DoS Tests
# ---------------------------------------------------------------------------


class FramingAndParserDoSTests(unittest.TestCase):
    def test_length_prefix_overflow_zero_and_exact_boundary(self) -> None:
        # 0xFFFFFFFF length prefix must be rejected immediately on 4-byte header without allocating.
        reader = ReferenceAgentFrameReader(max_frame_bytes=MAX_FRAME_BYTES)
        with self.assertRaisesRegex(ProtocolContractError, "frameTooLarge"):
            reader.feed(b"\xff\xff\xff\xff")
        # Reader must stay poisoned after framing error.
        with self.assertRaisesRegex(ProtocolContractError, "readerPoisoned"):
            reader.feed(b"\x00\x00\x00\x02{}")

        # 0x00000000 zero-length frame must be rejected immediately.
        reader_zero = ReferenceAgentFrameReader(max_frame_bytes=MAX_FRAME_BYTES)
        with self.assertRaisesRegex(ProtocolContractError, "emptyFrame"):
            reader_zero.feed(b"\x00\x00\x00\x00")

        # maxFrameBytes succeeds; maxFrameBytes + 1 fails immediately on header.
        exact_payload = b"{" + b" " * (MAX_FRAME_BYTES - 2) + b"}"
        encoded = encode_ipc_frame(exact_payload, max_frame_bytes=MAX_FRAME_BYTES)
        reader_ok = ReferenceAgentFrameReader(max_frame_bytes=MAX_FRAME_BYTES)
        self.assertEqual(reader_ok.feed(encoded), [exact_payload])

        reader_over = ReferenceAgentFrameReader(max_frame_bytes=MAX_FRAME_BYTES)
        with self.assertRaisesRegex(ProtocolContractError, "frameTooLarge"):
            reader_over.feed(struct.pack(">I", MAX_FRAME_BYTES + 1))

    def test_chunked_header_trickle_one_byte_at_a_time(self) -> None:
        reader = ReferenceAgentFrameReader(max_frame_bytes=1024)
        wire = encode_ipc_frame(b'{"op":"ping"}', max_frame_bytes=1024)
        emitted: list[bytes] = []
        for idx in range(len(wire)):
            emitted.extend(reader.feed(wire[idx : idx + 1]))
        self.assertEqual(emitted, [b'{"op":"ping"}'])

        # Trickling an oversized header byte-by-byte rejects on the 4th byte.
        bad_reader = ReferenceAgentFrameReader(max_frame_bytes=1024)
        header = struct.pack(">I", 1025)
        for idx in range(3):
            self.assertEqual(bad_reader.feed(header[idx : idx + 1]), [])
        with self.assertRaisesRegex(ProtocolContractError, "frameTooLarge"):
            bad_reader.feed(header[3:4])

    def test_json_nesting_depth_bomb_and_escape_bypasses(self) -> None:
        # 500-level array bomb.
        array_bomb = (b"[" * 500) + (b"]" * 500)
        with self.assertRaisesRegex(ProtocolContractError, "nestingDepthExceeded"):
            validate_json_nesting_depth(array_bomb, max_depth=MAX_JSON_DEPTH)

        # 500-level object bomb.
        object_bomb = (b'{"a":' * 500) + b"1" + (b"}" * 500)
        with self.assertRaisesRegex(ProtocolContractError, "nestingDepthExceeded"):
            validate_json_nesting_depth(object_bomb, max_depth=MAX_JSON_DEPTH)

        # Escaped backslash before closing quote (`"\\"`) MUST end string, catching naive scanners!
        backslash_bypass = b'{"a":"\\\\","b":' + (b"[" * 500) + (b"]" * 500) + b"}"
        with self.assertRaisesRegex(ProtocolContractError, "nestingDepthExceeded"):
            validate_json_nesting_depth(backslash_bypass, max_depth=MAX_JSON_DEPTH)

        # Negative-depth underflow bypass (`]]]` before `[[[`) MUST reject immediately.
        underflow_bypass = (b"]" * 500) + (b"[" * 530) + (b"]" * 30)
        with self.assertRaisesRegex(ProtocolContractError, "unbalancedCloser"):
            validate_json_nesting_depth(underflow_bypass, max_depth=MAX_JSON_DEPTH)

        # Brackets inside a valid string literal MUST NOT false-positive.
        harmless = b'{"note":"' + (b"[" * 500) + b'"}'
        validate_json_nesting_depth(harmless, max_depth=MAX_JSON_DEPTH)

    def test_malformed_utf8_and_unpaired_surrogates_rejected(self) -> None:
        malformed_payloads = [
            ("overlong_slash", b'{"p":"\xc0\xaf"}'),
            ("utf8_lone_surrogate", b'{"p":"\xed\xa0\x80"}'),
            ("truncated_multibyte", b'{"p":"\xf0\x9f\x92"}'),
            ("invalid_0xff", b'{"p":"\xff"}'),
            ("embedded_nul", b'{"p":"a\x00b"}'),
            ("json_high_surrogate_alone", b'{"p":"\\uD800"}'),
            ("json_low_surrogate_alone", b'{"p":"\\uDC00"}'),
        ]
        for label, payload in malformed_payloads:
            with self.subTest(case=label):
                with self.assertRaises(ProtocolContractError):
                    validate_json_nesting_depth(payload)

        # Valid surrogate pair in JSON string passes.
        validate_json_nesting_depth(b'{"p":"\\uD83D\\uDE00"}')


# ---------------------------------------------------------------------------
# 5. Approval Store Disk Tampering & Rollback Tests
# ---------------------------------------------------------------------------


class ApprovalStoreTamperAndRollbackTests(unittest.TestCase):
    def _seal(self, key: bytes, generation: int, approved_peers: list[str]) -> bytes:
        body = json.dumps(
            {"generation": generation, "approvedPeers": approved_peers},
            sort_keys=True,
            separators=(",", ":"),
        ).encode("utf-8")
        mac = hmac.new(key, body, hashlib.sha256).hexdigest()
        return json.dumps({"body": body.decode("utf-8"), "hmac": mac}).encode("utf-8")

    def _load_fail_closed(self, path: Path, key: bytes, keychain_min_gen: int) -> list[str]:
        """Reference fail-closed loader: O_NOFOLLOW, regular file, HMAC + monotonic generation."""
        flags = os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
        try:
            fd = os.open(path, flags)
        except OSError:
            return []
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid() or st.st_size > 256 * 1024:
                return []
            raw = os.read(fd, st.st_size + 1)
        finally:
            os.close(fd)
        try:
            envelope = json.loads(raw.decode("utf-8"))
            body_bytes = envelope["body"].encode("utf-8")
            expected_mac = hmac.new(key, body_bytes, hashlib.sha256).hexdigest()
            if not hmac.compare_digest(expected_mac, str(envelope.get("hmac", ""))):
                return []
            doc = json.loads(body_bytes.decode("utf-8"))
            if int(doc["generation"]) < keychain_min_gen:
                return []
            return list(doc["approvedPeers"])
        except Exception:
            return []

    def test_gen_n_rollback_after_gen_n_plus_1_revoke_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory(prefix="shaar-rt-store-") as tmp:
            store_path = Path(tmp) / "agent-approvals.json"
            backup_path = Path(tmp) / "agent-approvals.json.backup"
            hmac_key = hashlib.sha256(b"test-keychain-secret-material").digest()

            # Gen 1: Peer A approved. Attacker snapshots valid gen-1 file + HMAC.
            gen1_bytes = self._seal(hmac_key, generation=1, approved_peers=["team:AAAA:com.example.a"])
            store_path.write_bytes(gen1_bytes)
            keychain_gen = 1
            self.assertEqual(
                self._load_fail_closed(store_path, hmac_key, keychain_gen),
                ["team:AAAA:com.example.a"],
            )

            # Gen 2: User revokes Peer A; Keychain monotonic generation advances to 2.
            gen2_bytes = self._seal(hmac_key, generation=2, approved_peers=[])
            backup_path.write_bytes(gen1_bytes)  # Simulates stale backup if SnapshotFile were used.
            store_path.write_bytes(gen2_bytes)
            keychain_gen = 2
            self.assertEqual(self._load_fail_closed(store_path, hmac_key, keychain_gen), [])

            # Attack 1: Same-UID attacker restores saved valid gen-1 file over primary.
            store_path.write_bytes(gen1_bytes)
            self.assertEqual(self._load_fail_closed(store_path, hmac_key, keychain_gen), [])

            # Attack 2: Attacker corrupts primary hoping loader auto-restores .backup (SnapshotFile trap).
            store_path.write_bytes(b"{corrupt")
            self.assertEqual(self._load_fail_closed(store_path, hmac_key, keychain_gen), [])

            # Attack 3: Attacker flips 1 byte in gen-2 payload to inject approval without HMAC key.
            tampered = gen2_bytes.replace(b"[]", b'["team:EVIL:com.evil.agent"]')
            store_path.write_bytes(tampered)
            self.assertEqual(self._load_fail_closed(store_path, hmac_key, keychain_gen), [])

            # Attack 4: Attacker replaces primary with symlink to forged file.
            forged = Path(tmp) / "forged.json"
            forged.write_bytes(gen2_bytes)
            store_path.unlink()
            os.symlink(forged, store_path)
            self.assertEqual(self._load_fail_closed(store_path, hmac_key, keychain_gen), [])


# ---------------------------------------------------------------------------
# 6. Approval Dialog Flooding & Clickjacking Tests
# ---------------------------------------------------------------------------


class ApprovalDialogFloodAndClickjackingTests(unittest.TestCase):
    def test_duplicate_peer_coalescing_global_cap_8_and_unverified_cap_2(self) -> None:
        sm = ReferenceApprovalStateMachine()

        # Duplicate peer coalesces instead of consuming extra slots.
        self.assertEqual(
            sm.enqueue("r0", "unverified:cdhash:00", AgentTrustTier.UNVERIFIED, "Evil", 0.0),
            "queued",
        )
        for idx in range(1, 10):
            self.assertEqual(
                sm.enqueue(f"r0-dup-{idx}", "unverified:cdhash:00", AgentTrustTier.UNVERIFIED, "Evil", 0.0),
                "coalesced",
            )
        self.assertEqual(len(sm.pending), 1)

        # 2nd distinct unverified peer succeeds; 3rd is rejected by unverified cap 2.
        self.assertEqual(
            sm.enqueue("r1", "unverified:cdhash:01", AgentTrustTier.UNVERIFIED, "Evil2", 0.0),
            "queued",
        )
        self.assertEqual(
            sm.enqueue("r2", "unverified:cdhash:02", AgentTrustTier.UNVERIFIED, "Evil3", 0.0),
            "rejected_unverified_cap",
        )

        # Verified peers can still use the remaining 6 slots (up to global cap 8).
        for idx in range(6):
            self.assertEqual(
                sm.enqueue(
                    f"v-{idx}",
                    f"team:TEAM{idx:06d}:com.example.app{idx}",
                    AgentTrustTier.VERIFIED_DEVELOPER,
                    f"App {idx}",
                    0.0,
                ),
                "queued",
            )
        self.assertEqual(len(sm.pending), 8)

        # 9th distinct peer is rejected by global cap 8.
        self.assertEqual(
            sm.enqueue("v-overflow", "team:TEAM999999:com.example.extra", AgentTrustTier.VERIFIED_DEVELOPER, "Extra", 0.0),
            "rejected_global_cap",
        )

    def test_early_approve_at_100ms_resign_key_reset_and_late_approve_after_disconnect(self) -> None:
        sm = ReferenceApprovalStateMachine()
        sm.enqueue("req-1", "team:TEAM111111:com.example.one", AgentTrustTier.VERIFIED_DEVELOPER, "One", now=0.0)

        # Early approve at 100ms MUST be rejected (anti-clickjacking dwell).
        self.assertEqual(sm.approve("req-1", now=0.100, persist=True), "rejected_arming_delay")
        self.assertEqual(len(sm.pending), 1)
        self.assertEqual(sm.persisted_approvals, set())

        # Deny at 100ms MUST always succeed immediately.
        self.assertTrue(sm.deny("req-1"))
        self.assertEqual(len(sm.pending), 0)

        # Resign-key MUST reset the arming timer even after the dialog was previously armed.
        sm.enqueue("req-2", "team:TEAM222222:com.example.two", AgentTrustTier.VERIFIED_DEVELOPER, "Two", now=1.0)
        sm.resign_key()
        self.assertEqual(sm.approve("req-2", now=2.0, persist=True), "rejected_not_key")
        sm.become_key(now=5.0)
        self.assertEqual(sm.approve("req-2", now=5.100, persist=True), "rejected_arming_delay")
        self.assertEqual(sm.approve("req-2", now=5.600, persist=True), "approved")
        self.assertIn("team:TEAM222222:com.example.two", sm.persisted_approvals)

        # Late approve after client disconnect MUST fail and persist nothing.
        sm.enqueue("req-3", "team:TEAM333333:com.example.three", AgentTrustTier.VERIFIED_DEVELOPER, "Three", now=10.0)
        self.assertTrue(sm.disconnect("req-3"))
        self.assertEqual(
            sm.approve("req-3", now=11.0, persist=True),
            "rejected_disconnected_or_unknown",
        )
        self.assertNotIn("team:TEAM333333:com.example.three", sm.persisted_approvals)


# ---------------------------------------------------------------------------
# 7. Token-in-argv & PATH Symlink Hijack Tests
# ---------------------------------------------------------------------------


class ArgvTokenAndPathSymlinkHijackTests(unittest.TestCase):
    def test_path_symlink_hijack_matrix_on_real_filesystem(self) -> None:
        with tempfile.TemporaryDirectory(prefix="shaar-rt-path-") as tmp:
            bin_dir = Path(tmp) / "bin"
            bin_dir.mkdir()
            valid_bundle = "/Applications/Shaar.app"

            # 1. Foreign regular file at target -> REFUSED and file intact.
            foreign_file = bin_dir / "shaar-regular"
            foreign_file.write_text("#!/bin/sh\necho foreign\n", encoding="utf-8")
            self.assertEqual(
                validate_cli_install_paths(valid_bundle, foreign_file),
                "refused_foreign_regular_file",
            )
            self.assertIn("foreign", foreign_file.read_text(encoding="utf-8"))

            # 2. Unrelated symlink -> REFUSED.
            unrelated_link = bin_dir / "shaar-unrelated"
            os.symlink("/usr/bin/true", unrelated_link)
            self.assertEqual(
                validate_cli_install_paths(valid_bundle, unrelated_link),
                "refused_unrelated_symlink",
            )

            # 3. Broken symlink -> os.path.exists() is False, but lstat catches it -> REFUSED!
            broken_link = bin_dir / "shaar-broken"
            os.symlink("/nonexistent/other-tool/bin/tool", broken_link)
            self.assertFalse(os.path.exists(broken_link))
            self.assertTrue(os.path.islink(broken_link))
            self.assertEqual(
                validate_cli_install_paths(valid_bundle, broken_link),
                "refused_unrelated_symlink",
            )

            # 4. /AppTranslocation/ bundle path -> REFUSED.
            translocated = (
                "/private/var/folders/aa/bb/T/AppTranslocation/11111111-2222-3333-4444-555555555555/d/Shaar.app"
            )
            self.assertEqual(
                validate_cli_install_paths(translocated, bin_dir / "shaar-new"),
                "refused_app_translocation",
            )

            # 5. /Volumes/ DMG/removable bundle path -> REFUSED (DMG unmount/remount hijack).
            self.assertEqual(
                validate_cli_install_paths("/Volumes/Shaar/Shaar.app", bin_dir / "shaar-new"),
                "refused_untrusted_volume_or_tmp",
            )

            # 6. Fresh install from /Applications/Shaar.app -> ALLOWED.
            self.assertEqual(
                validate_cli_install_paths(valid_bundle, bin_dir / "shaar-new"),
                "allowed_fresh_install",
            )

            # 7. Existing symlink pointing to an older Shaar bundle -> ALLOWED replacement.
            old_shaar_link = bin_dir / "shaar-old"
            os.symlink("/Applications/Shaar.app/Contents/MacOS/shaar", old_shaar_link)
            self.assertEqual(
                validate_cli_install_paths(valid_bundle, old_shaar_link),
                "allowed_replace_shaar_symlink",
            )

    def test_cli_argv_must_not_accept_secret_token_flags(self) -> None:
        forbidden_flags = ("--token", "--auth-token", "--bearer", "--secret", "--api-key")
        cli_sources = set((REPO / "Sources").rglob("*Agent*CLI*.swift")) | set(
            (REPO / "Sources").rglob("*ShaarCLI*.swift")
        )
        shaar_cli_dir = REPO / "Sources" / "ShaarCLI"
        if shaar_cli_dir.is_dir():
            cli_sources.update(shaar_cli_dir.rglob("*.swift"))
        for source_file in sorted(cli_sources):
            text = source_file.read_text(encoding="utf-8")
            for flag in forbidden_flags:
                self.assertNotIn(
                    f'"{flag}"',
                    text,
                    f"{source_file} must not accept secret tokens via argv flag {flag}",
                )


# ---------------------------------------------------------------------------
# 8. Mac App Store Exclusion Invariants
# ---------------------------------------------------------------------------


class MacAppStoreExclusionContractTests(unittest.TestCase):
    def test_package_and_entitlements_maintain_mas_compile_and_sandbox_boundaries(self) -> None:
        package_swift = (REPO / "Package.swift").read_text(encoding="utf-8")
        self.assertIn('distributionSwiftSettings.append(.define("SHAAR_APPSTORE"))', package_swift)

        appstore_entitlements = plistlib.loads(
            (REPO / "Resources/Signing/AppStore.entitlements").read_bytes()
        )
        self.assertTrue(appstore_entitlements.get("com.apple.security.app-sandbox"))
        # App Store build has an application group for Chromium IPC, so App Sandbox alone
        # does NOT block Unix sockets in the group container — compile-time exclusion is mandatory.
        self.assertIn(
            "F9Z784RA6D.com.arcusis.browser",
            appstore_entitlements.get("com.apple.security.application-groups", []),
        )

    def test_release_appstore_script_enforces_appstore_channel_and_sandbox(self) -> None:
        script = (REPO / "scripts/release-appstore.sh").read_text(encoding="utf-8")
        self.assertIn("export SHAAR_DISTRIBUTION=appstore", script)
        self.assertIn("com.apple.security.app-sandbox", script)
        self.assertIn("unsupported_binaries=", script)

    def test_agent_socket_listeners_are_gated_out_of_shaar_appstore(self) -> None:
        """Any Swift source binding an AF_UNIX agent socket must compile out under SHAAR_APPSTORE."""
        for swift_file in (REPO / "Sources").rglob("*.swift"):
            text = swift_file.read_text(encoding="utf-8")
            if "AF_UNIX" in text and "bind(" in text:
                self.assertIn(
                    "#if !SHAAR_APPSTORE",
                    text,
                    f"{swift_file} binds an AF_UNIX socket without #if !SHAAR_APPSTORE exclusion",
                )


if __name__ == "__main__":
    unittest.main()
