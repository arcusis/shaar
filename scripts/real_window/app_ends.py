# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the app ended, by the system log of macOS: normally, by force, or by a signal of its own.

macOS writes one line for every end of an app, sometimes twice. A round without such a line proves nothing.
"""

from __future__ import annotations

from datetime import datetime
import re
import subprocess

from desktop import wait_until


NORMAL = "0, 0"
PREDICATE = ('process == "runningboardd" AND eventMessage CONTAINS "termination reported by launchd" '
             'AND eventMessage CONTAINS "{identifier}"')
# The services of macOS that belong to an app end too. Only a line that starts with the app itself counts.
LINE = re.compile(r"\[app<application\.(?P<app>[\w.\-]+?)\.\d+\.\d+[^>]*>:(?P<pid>\d+)\] "
                  r"termination reported by launchd \((?P<kind>\d+), (?P<code>\d+), \d+\)")
PATIENCE = 12  # The line comes a moment after the end.


def ends_in(text: str, identifier: str, pid: int) -> list[str]:
    """The kind of the end and its code, once for each different line about this process."""
    found = (LINE.search(line) for line in text.splitlines())
    return list(dict.fromkeys(f"{line['kind']}, {line['code']}" for line in found
                              if line and line["app"] == identifier and int(line["pid"]) == pid))


def ends_of(identifier: str, pid: int, since: datetime) -> list[str]:
    command = ["log", "show", "--start", since.strftime("%Y-%m-%d %H:%M:%S"), "--style", "compact",
               "--predicate", PREDICATE.format(identifier=identifier)]
    return wait_until(lambda: ends_in(subprocess.run(command, capture_output=True, text=True, timeout=120).stdout,
                                      identifier, pid), PATIENCE, 0.5)


def ended_normally(ends: list[str]) -> bool:
    return ends == [NORMAL]
