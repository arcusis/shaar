#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Run safe real-window scenarios on a dedicated test Mac with strict host, audio, and scenario guards."""

from __future__ import annotations

import argparse
from dataclasses import dataclass, field
from pathlib import Path
import shlex
import sys
from typing import Callable, Sequence

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    from lab.common import (  # type: ignore[no-redef]
        LabError,
        LabSafetyError,
        MachineSnapshot,
        assert_no_bluetooth_audio,
        assert_test_machine,
        default_host,
        env_allowed_hosts,
        print_stderr,
        query_machine_snapshot,
        remote_python_shell_snippet,
        remote_shell_path,
        run_target_shell,
    )
else:
    from .common import (
        LabError,
        LabSafetyError,
        MachineSnapshot,
        assert_no_bluetooth_audio,
        assert_test_machine,
        default_host,
        env_allowed_hosts,
        print_stderr,
        query_machine_snapshot,
        remote_python_shell_snippet,
        remote_shell_path,
        run_target_shell,
    )


DEFAULT_REMOTE_REPO = "$HOME/Code/arcusis/shaar"
DEFAULT_APP_PATH = "/Applications/Shaar.app"

FORBIDDEN_REASONS: dict[str, str] = {
    "permissions": "modifies macOS TCC/keychain permission state",
    "location_answers": "triggers macOS Location Services system prompts",
    "screen_sharing": "triggers macOS Screen Recording system prompts",
    "call_with_sharing": "opens audio/media and macOS screen sharing prompts",
    "notifications": "modifies macOS notification permissions",
    "notifications_late": "modifies macOS notification permissions",
    "notifications_refused": "modifies macOS notification permissions",
    "bluetooth_question": "triggers macOS Bluetooth system prompts",
    "certificate_choice": "modifies macOS keychain certificates",
    "certificate_and_media": "modifies keychain certificates and opens media/audio",
    "payments": "exercises payment sheets / system wallet prompts",
    "update": "replaces installed app via Sparkle updater",
    "update_window": "replaces installed app via Sparkle updater",
    "public_update": "replaces installed app via Sparkle updater",
    "signed_update": "replaces installed app via Sparkle updater",
    "upgrade_retention": "replaces installed app and mutates upgrade state",
    "large_upgrade": "replaces installed app and mutates upgrade state",
    "muted_tabs": "plays audio to verify mute state (blocked on test Mac)",
    "launch_shortcuts": "mutates macOS Launch Services / global shortcuts",
    "own_fullscreen_window": "takes over macOS fullscreen Spaces state",
    "agent_start": "launches external agent processes / global state",
    "public_sites": "hits external public websites (media/sound/flaky network)",
}

FORBIDDEN_PREFIXES: dict[str, str] = {
    "webkit_": "WebKit media/engine scenarios may play sound or hit public media sites",
}


@dataclass(frozen=True)
class RealWindowConfig:
    """Configuration for running safe real-window scenarios on a dedicated test Mac."""

    host: str = field(default_factory=default_host)
    repo_dir: str = DEFAULT_REMOTE_REPO
    local_repo: Path = Path(__file__).resolve().parents[2]
    build: str = "candidate"
    app: str = DEFAULT_APP_PATH
    output: str = "build/real-window-lab"
    scenarios: tuple[str, ...] = ()
    release: bool = False
    dry_run: bool = False
    preflight_only: bool = False
    allowed_hosts: tuple[str, ...] = field(default_factory=env_allowed_hosts)


def forbidden_reason(name: str) -> str | None:
    """Return a human-readable block reason if `name` is disallowed on the test Mac."""
    cleaned = name.strip()
    if cleaned in FORBIDDEN_REASONS:
        return FORBIDDEN_REASONS[cleaned]
    for prefix, reason in FORBIDDEN_PREFIXES.items():
        if cleaned.startswith(prefix):
            return reason
    return None


def discover_scenarios(repo_root: Path) -> list[str]:
    """Return sorted scenario names under `scripts/real_window/scenarios/`."""
    scenarios_dir = repo_root / "scripts" / "real_window" / "scenarios"
    if not scenarios_dir.is_dir():
        raise LabError(f"Missing real_window scenarios directory: {scenarios_dir}")
    return sorted(path.stem for path in scenarios_dir.glob("*.py") if not path.name.startswith("_"))


def partition_scenarios(available: Sequence[str]) -> tuple[list[str], dict[str, str]]:
    """Split scenario names into `(safe_scenarios, blocked_scenarios_with_reasons)`."""
    safe: list[str] = []
    blocked: dict[str, str] = {}
    for name in available:
        reason = forbidden_reason(name)
        if reason is not None:
            blocked[name] = reason
        else:
            safe.append(name)
    return safe, blocked


def validate_requested_scenarios(requested: Sequence[str], available: Sequence[str]) -> list[str]:
    """Validate requested scenarios: reject unknown names and strictly block unsafe scenarios."""
    available_set = set(available)
    if not requested:
        safe, _ = partition_scenarios(available)
        return safe

    unknown = sorted(set(requested) - available_set)
    if unknown:
        raise ValueError(f"Unknown real_window scenario(s): {', '.join(unknown)}")

    blocked = {name: reason for name in requested if (reason := forbidden_reason(name)) is not None}
    if blocked:
        details = "; ".join(f"{name} ({reason})" for name, reason in sorted(blocked.items()))
        raise LabSafetyError(
            f"Refusing to run unsafe scenario(s) on test Mac: {details}."
        )
    return list(requested)


def check_screen_readiness(snapshot: MachineSnapshot) -> list[str]:
    """Return blocking screen-session issues with actionable unlock and VM guidance."""
    issues: list[str] = []
    if snapshot.screen_locked is True:
        disk_note = (
            f"{snapshot.free_disk_gb:.1f} GB free on /"
            if snapshot.free_disk_gb is not None
            else "disk space unknown"
        )
        issues.append(
            f"Test Mac ({snapshot.hostname}) screen is locked (IOConsoleLocked / CGSSessionScreenIsLocked = True). "
            "macOS drops synthetic CGEvent clicks/keys and blocks screencapture while locked. "
            "Unlock via Screen Sharing (VNC) or at the desk before running real-window scenarios. "
            f"Headless VM note: {disk_note}; a dedicated Virtualization.framework/Tart macOS VM "
            "(~35-50 GB image, unlocked GUI session) is viable if unattended runs are needed."
        )
    if snapshot.on_console is False:
        issues.append(
            f"Test Mac ({snapshot.hostname}) GUI user is not on the active console (kCGSSessionOnConsoleKey = False)."
        )
    return issues


def enforce_test_mac_safety(
    snapshot: MachineSnapshot,
    *,
    allowed_hosts: Sequence[str] = (),
) -> None:
    """Enforce all hard safety guards before running any real-window scenario."""
    assert_test_machine(
        snapshot.hostname,
        allowed_hosts=allowed_hosts,
        authorized_marker=snapshot.authorized_marker,
    )
    assert_no_bluetooth_audio(snapshot.connected_audio_devices)
    screen_issues = check_screen_readiness(snapshot)
    if screen_issues:
        raise LabSafetyError(" ".join(screen_issues))


def build_remote_run_command(config: RealWindowConfig, scenarios: Sequence[str]) -> str:
    """Build the test Mac shell command invoking `scripts/real_window/run.py` for safe scenarios."""
    repo_q = remote_shell_path(config.repo_dir)
    py_select = remote_python_shell_snippet(config.repo_dir)
    scenarios_csv = ",".join(scenarios)
    release_arg = " --release true" if config.release else ""
    return (
        f"cd {repo_q} && {py_select} && "
        f'GITHUB_ACTIONS=true "$PY" scripts/real_window/run.py '
        f"--build {shlex.quote(config.build)} "
        f"--app {remote_shell_path(config.app)} "
        f"--output {remote_shell_path(config.output)} "
        f"--scenarios {shlex.quote(scenarios_csv)}{release_arg}"
    )


def run_real_window(
    config: RealWindowConfig,
    *,
    snapshot_fn: Callable[[str | None], MachineSnapshot] = query_machine_snapshot,
    exec_fn: Callable[..., object] = run_target_shell,
) -> int:
    """Validate scenarios, run test Mac safety preflight, and execute safe real-window tests."""
    available = discover_scenarios(config.local_repo)
    chosen = validate_requested_scenarios(config.scenarios, available)
    command = build_remote_run_command(config, chosen)

    if config.dry_run:
        print(
            f"Lab real-window dry-run (host={config.host}, scenarios={len(chosen)})\n"
            f"  Scenarios: {', '.join(chosen)}\n"
            f"  Command  : {command}"
        )
        return 0

    snapshot = snapshot_fn(config.host)
    if config.preflight_only:
        assert_test_machine(
            snapshot.hostname,
            allowed_hosts=config.allowed_hosts,
            authorized_marker=snapshot.authorized_marker,
        )
        assert_no_bluetooth_audio(snapshot.connected_audio_devices)
        issues = check_screen_readiness(snapshot)
        print(
            f"Test Mac preflight ({snapshot.hostname}):\n"
            f"  Test machine    : OK (marker={snapshot.authorized_marker})\n"
            f"  Bluetooth audio : OK (none connected)\n"
            f"  Screen locked   : {snapshot.screen_locked}\n"
            f"  On console      : {snapshot.on_console}\n"
            f"  Free disk       : {snapshot.free_disk_gb} GB\n"
            f"  Safe scenarios  : {len(chosen)}"
        )
        if issues:
            for issue in issues:
                print_stderr(f"BLOCKED: {issue}")
            return 3
        print("Preflight ready: real-window scenarios can run.")
        return 0

    enforce_test_mac_safety(snapshot, allowed_hosts=config.allowed_hosts)
    result = exec_fn(config.host, command, capture=False, check=False)
    return int(result.returncode)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default=default_host(), help="Target test Mac SSH host or 'local' (env: SHAAR_LAB_HOST)")
    parser.add_argument("--repo-dir", default=DEFAULT_REMOTE_REPO, help="Repo/worktree path on test Mac")
    parser.add_argument("--build", default="candidate", help="Build entry in Tests/RealWindowTests/builds.json")
    parser.add_argument("--app", default=DEFAULT_APP_PATH, help="Installed Shaar.app path on test Mac")
    parser.add_argument("--output", default="build/real-window-lab", help="Output folder on test Mac")
    parser.add_argument("--scenarios", default="", help="Comma-separated safe scenario names (empty = all safe)")
    parser.add_argument("--release", action="store_true", help="Pass --release true to real_window/run.py")
    parser.add_argument("--list-safe", action="store_true", help="Print safe scenarios allowed on test Mac and exit")
    parser.add_argument("--list-blocked", action="store_true", help="Print blocked scenarios with reasons and exit")
    parser.add_argument("--preflight", action="store_true", help="Check test Mac host, audio, and screen-lock status")
    parser.add_argument("--dry-run", action="store_true", help="Validate scenarios and print command without running")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    options = build_parser().parse_args(argv)
    local_repo = Path(__file__).resolve().parents[2]
    try:
        available = discover_scenarios(local_repo)
        safe, blocked = partition_scenarios(available)
        if options.list_safe:
            print("\n".join(safe))
            return 0
        if options.list_blocked:
            for name, reason in sorted(blocked.items()):
                print(f"{name}: {reason}")
            return 0

        requested = tuple(part.strip() for part in options.scenarios.split(",") if part.strip())
        config = RealWindowConfig(
            host=options.host,
            repo_dir=options.repo_dir,
            local_repo=local_repo,
            build=options.build,
            app=options.app,
            output=options.output,
            scenarios=requested,
            release=options.release,
            dry_run=options.dry_run,
            preflight_only=options.preflight,
        )
        return run_real_window(config)
    except (LabError, ValueError) as error:
        print_stderr(f"Error: {error}")
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
