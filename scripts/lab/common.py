# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Shared SSH, rsync, safety-guard, telemetry, and statistics helpers for scripts/lab."""

from __future__ import annotations

from dataclasses import asdict, dataclass
import math
import os
from pathlib import Path
import plistlib
import re
import shlex
import socket
import statistics
import subprocess
import sys
from typing import Sequence


DEFAULT_HOST_ENV = "SHAAR_LAB_HOST"
ALLOWED_HOSTS_ENV = "SHAAR_LAB_ALLOWED_HOSTS"
AUTHORIZED_MARKER_PATH = "$HOME/.config/shaar-lab/authorized-test-machine"
DEFAULT_PERSISTENT_ROOT = "$HOME/Library/Caches/shaar-lab"
ALLOWED_RSYNC_ROOT_PARTS = ("Library", "Caches", "shaar-lab")
DEFAULT_MAIN_VENV = "$HOME/Code/arcusis/shaar/.venv/bin/python"
HIGH_LOAD_THRESHOLD = 12.0

RSYNC_EXCLUDES = (
    ".git",
    ".build",
    "build",
    ".venv",
    "__pycache__",
    "*.pyc",
    ".DS_Store",
    "DerivedData",
)

BLUETOOTH_AUDIO_KEYWORDS = (
    "airpods",
    "beats",
    "headphone",
    "headset",
    "earbuds",
    "speaker",
    "bose",
    "sony wh-",
    "sony wf-",
    "jabra",
)


class LabError(RuntimeError):
    """Base error for test lab operational failures."""


class LabSafetyError(LabError):
    """Raised when a safety guard blocks an unsafe host, audio device, or scenario."""


@dataclass(frozen=True)
class LoadAverage:
    """1-, 5-, and 15-minute POSIX load averages."""

    one: float
    five: float
    fifteen: float

    def to_dict(self) -> dict[str, float]:
        return {"1m": self.one, "5m": self.five, "15m": self.fifteen}


@dataclass(frozen=True)
class MachineSnapshot:
    """Point-in-time safety and resource snapshot of the target Mac."""

    hostname: str
    authorized_marker: bool
    load: LoadAverage | None
    cpu_count: int | None
    free_disk_gb: float | None
    screen_locked: bool | None
    on_console: bool | None
    connected_audio_devices: tuple[str, ...]

    def to_dict(self) -> dict[str, object]:
        data = asdict(self)
        if self.load is not None:
            data["load"] = self.load.to_dict()
        data["connected_audio_devices"] = list(self.connected_audio_devices)
        return data


@dataclass(frozen=True)
class TimingSummary:
    """Summary statistics over a sequence of elapsed durations in seconds."""

    count: int
    best: float
    median: float
    mean: float
    p95: float
    worst: float
    stdev: float

    def to_dict(self) -> dict[str, float | int]:
        return asdict(self)


def default_host() -> str:
    """Return the configured lab SSH host from `SHAAR_LAB_HOST`, or 'local' if unset."""
    return os.environ.get(DEFAULT_HOST_ENV, "").strip() or "local"


def env_allowed_hosts() -> tuple[str, ...]:
    """Parse comma-separated authorized test-machine hostnames from `SHAAR_LAB_ALLOWED_HOSTS`."""
    raw = os.environ.get(ALLOWED_HOSTS_ENV, "")
    return tuple(item.strip() for item in raw.split(",") if item.strip())


def is_local_host(host: str | None) -> bool:
    """Return True when the command targets the current machine directly."""
    return host is None or host.strip().lower() in ("", "local", "localhost")


def normalize_hostname(name: str) -> str:
    return name.strip().lower().rstrip(".")


def remote_shell_path(path: str) -> str:
    """Format a remote path so leading `~` expands safely inside double quotes via `$HOME`."""
    if path == "~":
        return '"$HOME"'
    if path.startswith("~/"):
        rest = path[2:].replace("\\", "\\\\").replace('"', '\\"').replace("`", "\\`")
        return f'"$HOME/{rest}"'
    if path.startswith("$HOME/") or path == "$HOME":
        rest = path.replace("\\", "\\\\").replace('"', '\\"').replace("`", "\\`")
        return f'"{rest}"'
    return shlex.quote(path)


def rsync_remote_path(path: str) -> str:
    """Format a remote path for `rsync host:path` (home-relative for `~/` or `$HOME/`)."""
    if path.startswith("~/"):
        return path[2:]
    if path.startswith("$HOME/"):
        return path[len("$HOME/"):]
    return path


def assert_test_machine(
    hostname: str,
    *,
    allowed_hosts: Sequence[str] = (),
    authorized_marker: bool = False,
) -> None:
    """Fail closed unless the target Mac is explicitly authorized as a dedicated test machine.

    Authorization requires either:
    - the local marker file `~/.config/shaar-lab/authorized-test-machine` on the test Mac, or
    - `hostname` listed in `allowed_hosts` (typically populated from `SHAAR_LAB_ALLOWED_HOSTS`).
    """
    if authorized_marker:
        return
    normalized = normalize_hostname(hostname)
    allowed = {normalize_hostname(item) for item in allowed_hosts if item.strip()}
    if normalized and normalized in allowed:
        return
    raise LabSafetyError(
        f"Refusing to run on host {hostname!r}: not authorized as a dedicated test Mac. "
        f"Personal Macs are blocked by default. Authorize a dedicated test Mac by creating "
        f"~/.config/shaar-lab/authorized-test-machine on it or setting {ALLOWED_HOSTS_ENV}."
    )


def assert_no_bluetooth_audio(connected_audio: Sequence[str]) -> None:
    """Refuse to run when AirPods or Bluetooth audio devices are connected."""
    if connected_audio:
        devices = ", ".join(connected_audio)
        raise LabSafetyError(
            f"Refusing to run: Bluetooth audio device(s) connected on test Mac ({devices}). "
            "Disconnect Bluetooth audio before running tests."
        )


def parse_uptime_load(output: str) -> LoadAverage | None:
    """Parse 1m, 5m, 15m load averages from `uptime` or `sysctl -n vm.loadavg`."""
    match = re.search(
        r"(?:load averages?:\s*|\{\s*)([0-9]+(?:\.[0-9]+)?)[,\s]+([0-9]+(?:\.[0-9]+)?)[,\s]+([0-9]+(?:\.[0-9]+)?)",
        output,
    )
    if not match:
        return None
    return LoadAverage(
        one=float(match.group(1)),
        five=float(match.group(2)),
        fifteen=float(match.group(3)),
    )


def parse_df_free_gb(output: str) -> float | None:
    """Parse available gigabytes from `df -k /` output."""
    lines = [line.strip() for line in output.splitlines() if line.strip()]
    if len(lines) < 2:
        return None
    fields = lines[-1].split()
    if len(fields) < 4:
        return None
    try:
        avail_kb = int(fields[3])
    except ValueError:
        return None
    return round(avail_kb / (1024 * 1024), 2)


def parse_ioreg_screen_state(plist_bytes: bytes) -> tuple[bool | None, bool | None]:
    """Return (screen_locked, on_console) from `ioreg -n Root -d1 -a` XML plist output."""
    if not plist_bytes.strip():
        return None, None
    data = plistlib.loads(plist_bytes)
    if not isinstance(data, dict):
        return None, None
    locked = data.get("IOConsoleLocked")
    on_console: bool | None = None
    users = data.get("IOConsoleUsers")
    if isinstance(users, list) and users:
        first = users[0]
        if isinstance(first, dict):
            if "CGSSessionScreenIsLocked" in first:
                locked = bool(first["CGSSessionScreenIsLocked"])
            if "kCGSSessionOnConsoleKey" in first:
                on_console = bool(first["kCGSSessionOnConsoleKey"])
    return (bool(locked) if locked is not None else None), on_console


def parse_bluetooth_audio(sp_output: str) -> tuple[str, ...]:
    """Extract connected Bluetooth audio devices from `system_profiler SPBluetoothDataType`."""
    connected: list[str] = []
    in_connected = False
    section_indent: int | None = None
    device_indent: int | None = None

    for raw_line in sp_output.splitlines():
        stripped = raw_line.strip()
        if not stripped:
            continue
        indent = len(raw_line) - len(raw_line.lstrip(" "))
        if stripped == "Connected:":
            in_connected = True
            section_indent = indent
            device_indent = None
            continue
        if in_connected and section_indent is not None and indent <= section_indent:
            in_connected = False
            device_indent = None
            continue
        if not in_connected:
            continue
        if stripped.endswith(":"):
            if device_indent is None or indent <= device_indent:
                device_indent = indent
                device_name = stripped[:-1].strip()
                lowered = device_name.lower()
                if any(keyword in lowered for keyword in BLUETOOTH_AUDIO_KEYWORDS):
                    connected.append(device_name)
    return tuple(connected)


def summarize_timings(samples: Sequence[float]) -> TimingSummary:
    """Compute summary statistics (median, worst, p95, mean, stdev) for positive durations."""
    if not samples:
        raise ValueError("Cannot summarize an empty sequence of timing samples")
    ordered = sorted(float(value) for value in samples)
    count = len(ordered)
    p95_index = min(count - 1, max(0, math.ceil(0.95 * count) - 1))
    return TimingSummary(
        count=count,
        best=ordered[0],
        median=statistics.median(ordered),
        mean=statistics.fmean(ordered),
        p95=ordered[p95_index],
        worst=ordered[-1],
        stdev=statistics.stdev(ordered) if count > 1 else 0.0,
    )


def build_ssh_command(host: str, remote_command: str) -> list[str]:
    """Build a non-interactive SSH command targeting `host`."""
    return [
        "ssh",
        "-o",
        "BatchMode=yes",
        "-o",
        "ConnectTimeout=10",
        host,
        remote_command,
    ]


def assert_safe_rsync_target(remote_dir: str) -> str:
    """Validate that an `rsync --delete` target lies strictly inside `~/Library/Caches/shaar-lab`.

    Returns the normalized home-relative path (e.g. `Library/Caches/shaar-lab/worktrees/foo/src`)
    or raises `LabSafetyError` for any empty, root, home, traversal, or outside-root target.
    """
    if not isinstance(remote_dir, str) or not remote_dir or remote_dir != remote_dir.strip():
        raise LabSafetyError(
            f"Refusing rsync --delete target {remote_dir!r}: target must be a non-empty path inside "
            "~/Library/Caches/shaar-lab."
        )
    if any(ch in remote_dir for ch in ("\\", "\x00", "\n", "\r")):
        raise LabSafetyError(
            f"Refusing rsync --delete target {remote_dir!r}: target contains disallowed control or escape characters."
        )
    if remote_dir.startswith("~/"):
        rel = remote_dir[2:]
    elif remote_dir.startswith("$HOME/"):
        rel = remote_dir[len("$HOME/"):]
    else:
        raise LabSafetyError(
            f"Refusing rsync --delete target {remote_dir!r}: target must start with "
            "'~/Library/Caches/shaar-lab/' or '$HOME/Library/Caches/shaar-lab/'."
        )
    raw_parts = rel.split("/")
    if any(part == ".." for part in raw_parts):
        raise LabSafetyError(
            f"Refusing rsync --delete target {remote_dir!r}: path traversal ('..') is forbidden."
        )
    parts = [part for part in raw_parts if part and part != "."]
    root_len = len(ALLOWED_RSYNC_ROOT_PARTS)
    if tuple(parts[:root_len]) != ALLOWED_RSYNC_ROOT_PARTS or len(parts) <= root_len:
        raise LabSafetyError(
            f"Refusing rsync --delete target {remote_dir!r}: target must be a subdirectory strictly inside "
            "~/Library/Caches/shaar-lab."
        )
    return "/".join(parts)


def build_rsync_command(
    source_dir: Path,
    host: str,
    remote_dir: str,
    *,
    excludes: Sequence[str] = RSYNC_EXCLUDES,
) -> list[str]:
    """Build an incremental `rsync` command mirroring `source_dir` into `host:remote_dir`."""
    safe_dest = assert_safe_rsync_target(remote_dir)
    src = str(source_dir.resolve()).rstrip("/") + "/"
    dest = f"{host}:{safe_dest}/"
    command = ["rsync", "--archive", "--delete", "--compress"]
    for pattern in excludes:
        command.extend(["--exclude", pattern])
    command.extend([src, dest])
    return command


def remote_python_shell_snippet(repo_dir: str) -> str:
    """Return a POSIX shell snippet selecting the best Python interpreter on the test Mac."""
    repo_venv = remote_shell_path(f"{repo_dir.rstrip('/')}/.venv/bin/python")
    main_venv = remote_shell_path(DEFAULT_MAIN_VENV)
    return (
        f"if [ -x {repo_venv} ]; then PY={repo_venv}; "
        f"elif [ -x {main_venv} ]; then PY={main_venv}; "
        'else PY="python3"; fi'
    )


def run_shell(
    command: Sequence[str],
    *,
    cwd: Path | None = None,
    env: dict[str, str] | None = None,
    capture: bool = False,
    check: bool = True,
) -> subprocess.CompletedProcess[str]:
    """Execute a subprocess with consistent UTF-8 text handling."""
    return subprocess.run(
        list(command),
        cwd=str(cwd) if cwd is not None else None,
        env=env,
        text=True,
        capture_output=capture,
        check=check,
    )


def run_target_shell(
    host: str | None,
    shell_command: str,
    *,
    capture: bool = True,
    check: bool = True,
) -> subprocess.CompletedProcess[str]:
    """Run a shell command locally or over SSH depending on `host`."""
    if is_local_host(host):
        return run_shell(["/bin/zsh", "-lc", shell_command], capture=capture, check=check)
    assert host is not None
    return run_shell(build_ssh_command(host, shell_command), capture=capture, check=check)


def query_machine_snapshot(host: str | None) -> MachineSnapshot:
    """Inspect hostname, authorization marker, load, CPU count, disk space, screen lock, and Bluetooth audio."""
    marker_q = remote_shell_path(AUTHORIZED_MARKER_PATH)
    probe_script = (
        "hostname; "
        f"echo '---MARKER---'; if [ -f {marker_q} ]; then echo yes; else echo no; fi; "
        "echo '---LOAD---'; uptime; "
        "echo '---CPU---'; sysctl -n hw.ncpu; "
        "echo '---DISK---'; df -k /; "
        "echo '---BT---'; system_profiler SPBluetoothDataType 2>/dev/null || true; "
        "echo '---IOREG---'; ioreg -n Root -d1 -a 2>/dev/null || true"
    )
    result = run_target_shell(host, probe_script, capture=True, check=True)
    raw = result.stdout
    sections: dict[str, str] = {}
    current = "HOST"
    buffer: list[str] = []
    markers = {"---MARKER---", "---LOAD---", "---CPU---", "---DISK---", "---BT---", "---IOREG---"}
    for line in raw.splitlines():
        if line.strip() in markers:
            sections[current] = "\n".join(buffer)
            current = line.strip().strip("-")
            buffer = []
        else:
            buffer.append(line)
    sections[current] = "\n".join(buffer)

    hostname = sections.get("HOST", "").strip() or socket.gethostname()
    authorized_marker = sections.get("MARKER", "").strip().lower() == "yes"
    load = parse_uptime_load(sections.get("LOAD", ""))
    cpu_raw = sections.get("CPU", "").strip()
    cpu_count = int(cpu_raw) if cpu_raw.isdigit() else None
    free_disk_gb = parse_df_free_gb(sections.get("DISK", ""))
    connected_audio = parse_bluetooth_audio(sections.get("BT", ""))
    ioreg_text = sections.get("IOREG", "").strip()
    screen_locked, on_console = parse_ioreg_screen_state(ioreg_text.encode("utf-8")) if ioreg_text else (None, None)

    return MachineSnapshot(
        hostname=hostname,
        authorized_marker=authorized_marker,
        load=load,
        cpu_count=cpu_count,
        free_disk_gb=free_disk_gb,
        screen_locked=screen_locked,
        on_console=on_console,
        connected_audio_devices=connected_audio,
    )


def changed_files_in_worktree(repo_root: Path, base_ref: str = "HEAD") -> list[str]:
    """Return sorted repo-relative paths modified vs `base_ref` plus untracked non-ignored files."""
    diff_result = run_shell(
        ["git", "diff", "--name-only", base_ref],
        cwd=repo_root,
        capture=True,
        check=True,
    )
    untracked_result = run_shell(
        ["git", "ls-files", "--others", "--exclude-standard"],
        cwd=repo_root,
        capture=True,
        check=True,
    )
    paths = {
        line.strip()
        for line in (*diff_result.stdout.splitlines(), *untracked_result.stdout.splitlines())
        if line.strip()
    }
    return sorted(paths)


def sanitize_slot_name(name: str) -> str:
    """Convert an arbitrary worktree/branch name into a safe filesystem slot identifier."""
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "-", name.strip()).strip("-.")
    return cleaned or "default"


def format_command(command: Sequence[str]) -> str:
    return " ".join(shlex.quote(part) for part in command)


def print_stderr(message: str) -> None:
    print(message, file=sys.stderr)
