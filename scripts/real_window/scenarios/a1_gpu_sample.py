# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Sample the Shaar GPU Helper process (1 ms, 15 s) across the first floating video (A1)."""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
from pathlib import Path
import subprocess
import time

from browser import Browser, BrowserError
from evidence import Evidence
from scenarios.departures import VIDEO, open_editor_behind
from scenarios.fullscreen_rounds import Place, open_player
from scenarios.own_fullscreen_window import OwnWindowDeparture, command_tab, playing
from steps import Case, run_cases, with_new_profile


def find_gpu_helper_pid(browser: Browser) -> int:
    """Locate the Shaar GPU Helper (--type=gpu-process) belonging to this app bundle."""
    out = subprocess.check_output(["ps", "-axo", "pid=,command="], text=True)
    app_prefix = str(browser.app.resolve())
    for line in out.splitlines():
        line = line.strip()
        if not line or "--type=gpu-process" not in line:
            continue
        if app_prefix in line or "Shaar Helper (GPU)" in line:
            return int(line.split(None, 1)[0])
    raise BrowserError("Shaar GPU Helper (--type=gpu-process) not found")


def sample_first_floating_video(case: Case) -> None:
    place = Place(case.name, VIDEO, "")
    departure = OwnWindowDeparture(case.browser, case.evidence, case.name, place.video, True)
    open_editor_behind(case.browser)
    open_player(case.browser, place)
    playing(departure.view)

    sample_holder: dict[str, object] = {}

    @contextlib.contextmanager
    def sampled_command_tab(browser: Browser) -> Iterator[Callable]:
        gpu_pid = find_gpu_helper_pid(browser)
        sample_file = case.path("gpu-sample-round1.txt")
        sample_file.parent.mkdir(parents=True, exist_ok=True)
        proc = subprocess.Popen(
            ["/usr/bin/sample", str(gpu_pid), "15", "1", "-file", str(sample_file)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        sample_holder["proc"] = proc
        sample_holder["file"] = sample_file
        sample_holder["pid"] = gpu_pid
        # Wait 2s so /usr/bin/sample has attached cleanly BEFORE Command-Tab starts!
        time.sleep(2.0)
        with command_tab(browser) as come_back:
            yield come_back

    departure.round(1, sampled_command_tab)

    proc = sample_holder.get("proc")
    sample_file = sample_holder.get("file")
    gpu_pid = sample_holder.get("pid")
    if isinstance(proc, subprocess.Popen) and isinstance(sample_file, Path):
        out, err = proc.communicate(timeout=30)
        exists = sample_file.is_file() and sample_file.stat().st_size > 1000
        case.check(
            "GPU process 1ms sample captured",
            exists,
            {
                "gpu_pid": gpu_pid,
                "returncode": proc.returncode,
                "bytes": sample_file.stat().st_size if sample_file.is_file() else 0,
                "stderr": (err or "")[:400],
            },
        )


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(
        browser,
        evidence,
        {"A1 GPU sample, Command-Tab round 1": with_new_profile(sample_first_floating_video)},
    )
