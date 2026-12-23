# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Requests of an app for access to the screen, from the log of macOS.

macOS asks a person only once and remembers the answer, so a question that does not come proves nothing. The log
has every request, also one that is answered from memory. An app that only looks up the state makes no request.
"""

from __future__ import annotations

import re
import subprocess
import time

WANTED = 'process == "tccd" AND (eventMessage CONTAINS "AUTHREQ_CTX" OR eventMessage CONTAINS "AUTHREQ_SUBJECT")'
LINE = re.compile(r"^\S+ (?P<time>\S+) .*?(?P<kind>AUTHREQ_\w+): msgID=(?P<message>[\d.]+), (?P<text>.*)$")
SETTLE_SECONDS = 2  # The log is written a moment later.


def log_lines(since: float) -> list[str]:
    start = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(since))
    done = subprocess.run(["/usr/bin/log", "show", "--start", start, "--info", "--debug", "--style", "compact",
                           "--predicate", WANTED], capture_output=True, text=True, check=True, timeout=60)
    return done.stdout.splitlines()


def requests_in(lines: list[str], identifier: str) -> list[str]:
    """The times of the requests. What is asked and who asks stand in two lines with one message number."""
    for_screen, found = set(), []
    for line in filter(None, map(LINE.match, lines)):
        message, text = line["message"], line["text"]
        if "service=kTCCServiceScreenCapture," in text and "preflight=no" in text:
            for_screen.add(message)
        elif message in for_screen and f"subject={identifier}," in text:
            found.append(line["time"])
    return found


def screen_requests(since: float, identifier: str) -> list[str]:
    """What the app asked for after `since`, a time of time.time()."""
    time.sleep(SETTLE_SECONDS)
    return requests_in(log_lines(since), identifier)
