# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What AppKit tells the running app, read from outside with dtrace.

The shipping app is not changed and has no hook for this. dtrace needs root and System Integrity
Protection switched off, which is how GitHub's macOS runners are set up. Tracing slows the app, so
checks run without it and only the order of events is read from a trace.
"""

from __future__ import annotations

from collections.abc import Iterator
import contextlib
from pathlib import Path
import signal
import subprocess

from desktop import DesktopError, wait_until


# A constant NSString keeps its C string 16 bytes in. Names built at run time are skipped with an
# error line from dtrace, which is harmless.
SCRIPT = r"""
#pragma D option quiet
#pragma D option switchrate=20hz
BEGIN { printf("0 ready\n"); }
objc$target:NSNotificationCenter:-postNotificationName?object?userInfo?:entry
{ printf("%d post %p %s\n", walltimestamp / 1000000, arg3, copyinstr(*(user_addr_t *)copyin(arg2 + 16, 8))); }
objc$target:NSWindow:-toggleFullScreen?:entry
{ printf("%d call %p toggleFullScreen\n", walltimestamp / 1000000, arg0); }
objc$target:NSWindow:-occlusionState:entry { self->occlusion = arg0; }
objc$target:NSWindow:-occlusionState:return
{ printf("%d read %p occlusionState=%d\n", walltimestamp / 1000000, self->occlusion, arg1); }
objc$target:NSWindow:-isOnActiveSpace:entry { self->space = arg0; }
objc$target:NSWindow:-isOnActiveSpace:return
{ printf("%d read %p isOnActiveSpace=%d\n", walltimestamp / 1000000, self->space, arg1 & 1); }
"""
WANTED = ("FullScreen", "OcclusionState", "KeyNotification", "MainNotification", "SpaceDidChange",
          "occlusionState", "isOnActiveSpace", "BecomeVisible", "WindowDidOrder", "WindowWillClose",
          "DidBecomeActive", "DidResignActive")


def wanted_lines(text: str) -> list[str]:
    """The window and Space events, without immediate repeats of the same reading."""
    lines: list[str] = []
    for line in text.splitlines():
        fields = line.split(maxsplit=1)
        if len(fields) < 2 or not any(word in fields[1] for word in WANTED):
            continue
        if not lines or lines[-1].split(maxsplit=1)[1] != fields[1]:
            lines.append(line)
    return lines


@contextlib.contextmanager
def trace(pid: int, output: Path) -> Iterator[None]:
    """Writes the window and Space events that reached the app while the block ran."""
    output.parent.mkdir(parents=True, exist_ok=True)
    script, raw = output.with_suffix(".d"), output.with_suffix(".raw")
    script.write_text(SCRIPT)
    raw.touch()
    with output.with_suffix(".err").open("w") as errors:
        tracer = subprocess.Popen(
            ["sudo", "-n", "dtrace", "-Z", "-p", str(pid), "-s", script, "-o", raw], stderr=errors)
        try:
            if not wait_until(lambda: tracer.poll() is not None or raw.stat().st_size > 0, 60):
                raise DesktopError("dtrace did not start")
            if tracer.poll() is not None:
                raise DesktopError(f"dtrace stopped: {output.with_suffix('.err').read_text()[-300:]}")
            yield
        finally:
            # sudo passes the signal on; dtrace then detaches and leaves the app running.
            subprocess.run(["sudo", "-n", "kill", f"-{signal.SIGINT.value}", str(tracer.pid)], check=False)
            with contextlib.suppress(subprocess.TimeoutExpired):
                tracer.wait(30)
            output.write_text("\n".join(wanted_lines(raw.read_text(errors="replace"))) + "\n")
            raw.unlink()
            script.unlink()
