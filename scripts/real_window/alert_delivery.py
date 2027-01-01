# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Request evidence for a temporary banner on an ad hoc build."""

from __future__ import annotations

from datetime import datetime
import re
import subprocess
from typing import TYPE_CHECKING

import toolchain

if TYPE_CHECKING:
    from scenarios.dialogs import PromptCase


HELPER = "com.arcusis.shaar.helper.aperitif.alerts"
DURATION = "the persistent alert is still on screen after 60 seconds"
CLICK_CHECKS = ("the site learns of the click", "the click brings the sending tab to the front",
                "the tab has the keyboard once the banner is gone")


def helper_rejected(lines: list[str], origin: str, signing: str) -> bool:
    """Require one validation error, a failed request by that process and one subsequent app delivery."""
    if signing != "adhoc":
        return False
    failures = [(index, match[1]) for index, line in enumerate(lines)
                if "usernoted[" in line and f"Failed to find or validate client of identifier {HELPER} " in line
                and (match := re.search(r"PID: (\d+);", line))]
    if len(failures) != 1:
        return False
    start, pid = failures[0]
    denied = [index for index, line in enumerate(lines)
              if f"Shaar Helper (Aperitif Alerts)[{pid}:" in line and f"[{HELPER}]" in line
              and "Requested authorization [ didGrant: 0 hasError: 1 " in line]
    delivered = [index for index, line in enumerate(lines)
                 if "usernoted[" in line and 'Added request <NotificationRecord app:"com.arcusis.browser"' in line
                 and f"#{origin}#" in line]
    return len(denied) == len(delivered) == 1 and start < denied[0] < delivered[0]


def alert_evidence(case: PromptCase, sent: datetime, appeared: datetime) -> dict | None:
    """Keep the request interval before waiting a minute. Missing evidence must never excuse a failure."""
    try:
        signature = subprocess.run(["codesign", "-dvv", str(case.browser.app)], capture_output=True,
                                   text=True, timeout=5, check=True)
        signing = toolchain.parse_codesign(signature.stderr or signature.stdout)
        if signing != "adhoc":
            return None
        query = '(process == "usernoted" OR process BEGINSWITH "Shaar Helper") AND eventMessage CONTAINS "arcusis"'
        query = f'({query}) OR (process BEGINSWITH "Shaar Helper" AND eventMessage CONTAINS "Requested authorization")'
        log = subprocess.run(["log", "show", "--last", "1m", "--info", "--debug", "--style", "compact",
                              "--predicate", query], capture_output=True, text=True, timeout=15, check=True)
    except (OSError, subprocess.SubprocessError) as error:
        case.save("alert-request.json", {"error": str(error)})
        return None
    lower, upper = (stamp.isoformat(" ", timespec="milliseconds") for stamp in (sent, appeared))
    lines = [line for line in log.stdout.splitlines() if lower <= line[:23] <= upper]
    case.save("alert-request.json", {"signing": signing, "start": lower, "end": upper, "lines": lines})
    if not helper_rejected(lines, case.site.origin, signing):
        return None
    evidence = [line for line in lines if "Failed to find or validate client" in line
                or "Requested authorization [" in line or "Added request <NotificationRecord" in line]
    return {"case": case.name, "origin": case.site.origin, "signing": signing,
            "start": lower, "end": upper, "lines": evidence}
