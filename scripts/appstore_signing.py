#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Check a Mac App Store provisioning profile and build the App Sandbox entitlements.

release-appstore.sh calls this before it builds anything and again while it signs.
The profile is a credential-adjacent file: it stays outside the repository.
"""

from __future__ import annotations

import argparse
import sys
from datetime import datetime, timezone
from pathlib import Path

from passkey_signing import (
    APPLICATION_IDENTIFIER,
    TEAM_ID,
    add_profile_arguments,
    expiration_is_future,
    load_plist,
    load_profile,
    reject,
    write_plist,
)


APPLICATION_IDENTIFIER_KEY = "com.apple.application-identifier"
TEAM_IDENTIFIER_KEY = "com.apple.developer.team-identifier"
SANDBOX_KEY = "com.apple.security.app-sandbox"
INHERIT_KEY = "com.apple.security.inherit"
ALLOW_JIT_KEY = "com.apple.security.cs.allow-jit"
# A helper that inherits the app's sandbox may keep only the JIT grant V8 needs from upstream.
INHERITED_UPSTREAM_KEYS = (ALLOW_JIT_KEY,)


def profile_problems(profile: dict, now: datetime | None = None) -> list[str]:
    problems = []
    moment = now or datetime.now(timezone.utc)
    if profile.get("TeamIdentifier") != [TEAM_ID]:
        problems.append(f"profile team is not {TEAM_ID}")
    if profile.get("ApplicationIdentifierPrefix") != [TEAM_ID]:
        problems.append(f"profile application identifier prefix is not {TEAM_ID}")
    if "ProvisionsAllDevices" in profile:
        problems.append("profile is a Developer ID profile, not a Mac App Store profile")
    if "ProvisionedDevices" in profile:
        problems.append("profile is a development or ad hoc profile, not a Mac App Store profile")
    platform = profile.get("Platform")
    if not isinstance(platform, list) or "OSX" not in platform:
        problems.append("profile is not a macOS profile")
    if not expiration_is_future(profile.get("ExpirationDate"), moment):
        problems.append("profile is expired")
    entitlements = profile.get("Entitlements")
    if not isinstance(entitlements, dict):
        problems.append("profile has no entitlements")
        return problems
    if entitlements.get("com.apple.security.get-task-allow", False) is not False:
        problems.append("profile allows a debugger")
    if entitlements.get(APPLICATION_IDENTIFIER_KEY) != APPLICATION_IDENTIFIER:
        problems.append(f"profile application identifier is not {APPLICATION_IDENTIFIER}")
    if entitlements.get(TEAM_IDENTIFIER_KEY) != TEAM_ID:
        problems.append(f"profile team identifier entitlement is not {TEAM_ID}")
    return problems


def app_entitlements(base: dict, profile: dict) -> dict:
    """The sandboxed app's entitlements plus the identifiers the profile authorizes."""
    granted = profile["Entitlements"]
    identifiers = {
        APPLICATION_IDENTIFIER_KEY: granted[APPLICATION_IDENTIFIER_KEY],
        TEAM_IDENTIFIER_KEY: granted[TEAM_IDENTIFIER_KEY],
    }
    overlap = [key for key in identifiers if key in base]
    if overlap:
        raise ValueError("base entitlements already contain " + ", ".join(overlap))
    if base.get(SANDBOX_KEY) is not True:
        raise ValueError(f"base entitlements must enable {SANDBOX_KEY}")
    if INHERIT_KEY in base:
        raise ValueError(f"the app entitlements must not contain {INHERIT_KEY}")
    return base | identifiers


def inherited_entitlements(base: dict, upstream: dict) -> tuple[dict, list[str]]:
    """Sandbox-inheriting helper entitlements: the base plus any upstream JIT grant.

    Returns the entitlements and the sorted upstream keys that were not carried over.
    """
    if base.get(SANDBOX_KEY) is not True or base.get(INHERIT_KEY) is not True:
        raise ValueError(f"base entitlements must enable {SANDBOX_KEY} and {INHERIT_KEY}")
    carried = {key: True for key in INHERITED_UPSTREAM_KEYS if upstream.get(key) is True}
    dropped = sorted(key for key in upstream if key not in carried)
    return base | carried, dropped


def load_upstream(path: Path | None) -> dict:
    """Unsigned upstream helpers have no entitlements: an absent or empty file means none."""
    if path is None or not path.is_file() or not path.read_bytes().strip():
        return {}
    return load_plist(path)


def command_check(profile: dict) -> None:
    reject(profile_problems(profile))


def command_app_entitlements(base_path: Path, profile: dict, output: Path) -> None:
    reject(profile_problems(profile))
    try:
        entitlements = app_entitlements(load_plist(base_path), profile)
    except ValueError as error:
        reject([str(error)])
        return
    write_plist(output, entitlements)


def command_inherit(base_path: Path, upstream_path: Path | None, output: Path) -> None:
    try:
        entitlements, dropped = inherited_entitlements(load_plist(base_path), load_upstream(upstream_path))
    except ValueError as error:
        reject([str(error)])
        return
    if dropped:
        print(f"note: not inherited from upstream: {', '.join(dropped)}", file=sys.stderr)
    write_plist(output, entitlements)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    check = commands.add_parser("check")
    add_profile_arguments(check)
    app = commands.add_parser("app-entitlements")
    app.add_argument("--base", type=Path, required=True)
    app.add_argument("--output", type=Path, required=True)
    add_profile_arguments(app)
    inherit = commands.add_parser("inherit-entitlements")
    inherit.add_argument("--base", type=Path, required=True)
    inherit.add_argument("--upstream", type=Path)
    inherit.add_argument("--output", type=Path, required=True)
    return parser


def main() -> None:
    options = build_parser().parse_args()
    if options.command == "inherit-entitlements":
        command_inherit(options.base, options.upstream, options.output)
        return
    try:
        profile = load_profile(options.profile, options.profile_plist)
    except ValueError as error:
        reject([str(error)])
        return
    if options.command == "check":
        command_check(profile)
        return
    command_app_entitlements(options.base, profile, options.output)


if __name__ == "__main__":
    main()
