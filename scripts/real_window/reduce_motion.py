# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The Reduce Motion setting of macOS. Hosted Macs have it on, which switches off the animations of Shaar."""

from __future__ import annotations

from collections.abc import Iterator
import contextlib
import subprocess

from desktop import Desktop, DesktopError, require_hosted_runner, wait_until


SETTING = ("com.apple.universalaccess", "reduceMotion")


def defaults(action: str, *values: str) -> subprocess.CompletedProcess:
    return subprocess.run(["defaults", action, *SETTING, *values], capture_output=True, text=True)


def write(value: str | None) -> None:
    """Without a value the setting goes back to the default of macOS."""
    if value is None:
        defaults("delete")
    else:
        defaults("write", "-bool", "true" if value == "1" else "false")


def system_reports(desktop: Desktop, enabled: bool) -> bool:
    return bool(wait_until(lambda: desktop.reduces_motion() == enabled, 10, 0.5))


@contextlib.contextmanager
def reduce_motion(desktop: Desktop, enabled: bool) -> Iterator[bool]:
    """Changes the setting for apps that start inside the block, and puts the old value back.

    Gives whether macOS reports the new value. Only a hosted runner may be changed like this.
    """
    require_hosted_runner()
    reported = desktop.reduces_motion()
    found = defaults("read")
    saved = found.stdout.strip() if found.returncode == 0 else None
    try:
        write("1" if enabled else "0")
        yield system_reports(desktop, enabled)
    finally:
        write(saved)
        if not system_reports(desktop, reported):
            raise DesktopError("Reduce Motion did not go back to its old value")
