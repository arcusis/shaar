# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Save new macOS crash reports from a CI job as evidence that is safe to publish.

CI artifacts of a public repository are public. A raw .ips file names the user's home folder
(procPath, image paths), identifies the machine (crashReporterKey, boot and sleep UUIDs, device
identifier, model) and dumps registers and memory. Only the fields listed here are copied; a field
macOS adds later stays out until someone adds it. See Notebook/Verification/Engine_Test_Strategy.md.

Engine shards and Swift test stages use the collector from ci-stage.py. A workflow step that runs
its own command calls this file with the time the command started.
"""

import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import time

from ci_support import output_file
from probe_runner import DEFAULT_CRASH_PREFIXES, DEFAULT_CRASHES_DIR, crash_paths


# ReportCrash can write a report well after the process died. The probe runners wait as long.
SETTLE_SECONDS = 30
MAXIMUM_REPORTS = 20
MAXIMUM_HEADER_BYTES = 64 * 1024
MAXIMUM_REPORT_BYTES = 20_000_000
MAXIMUM_FRAMES = 60
MAXIMUM_TEXT = 500
EVIDENCE_LABEL = "crash-report"
INDEX_NAME = f"{EVIDENCE_LABEL}s.json"

PROCESS_FIELDS = ("procName", "pid", "parentProc", "parentPid", "procRole", "cpuType", "translated",
                  "faultingThread")
EXCEPTION_FIELDS = ("type", "signal", "codes", "subtype", "message")
TERMINATION_FIELDS = ("namespace", "code", "flags", "indicator", "byProc", "reasons", "details")
EXCEPTION_REASON_FIELDS = ("name", "type", "class", "composed_message")
FRAME_FIELDS = ("imageOffset", "symbol", "symbolLocation")
IMAGE_FIELDS = ("name", "uuid", "arch", "base", "size", "CFBundleShortVersionString")

URL = re.compile(r"\b[A-Za-z][A-Za-z0-9+.-]*://\S+")
EMAIL = re.compile(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+")
# A folder name can contain spaces, so everything from the first slash of a path is dropped.
PATH = re.compile(r"(?<![\w.])~?/[^\s/][^\n]*")


def public_text(value: str) -> str:
    text = PATH.sub("<path>", EMAIL.sub("<email>", URL.sub("<url>", value)))
    return text[:MAXIMUM_TEXT]


def public_value(value):
    if isinstance(value, str):
        return public_text(value)
    if isinstance(value, list):
        return [public_value(item) for item in value if isinstance(item, (str, int, float))][:20]
    return value if isinstance(value, (bool, int, float)) else None


def pick(source, fields: tuple[str, ...]) -> dict:
    if not isinstance(source, dict):
        return {}
    return {name: public_value(source[name]) for name in fields if source.get(name) is not None}


def dict_items(value) -> list[dict]:
    return [item for item in value if isinstance(item, dict)] if isinstance(value, list) else []


def report_time(value) -> float | None:
    try:
        return datetime.strptime(value, "%Y-%m-%d %H:%M:%S.%f %z").timestamp()
    except (TypeError, ValueError):
        return None


def utc(moment: float | None) -> str | None:
    return None if moment is None else datetime.fromtimestamp(moment, timezone.utc).isoformat(
        timespec="milliseconds")


def public_frames(value, images: list, used: set[int]) -> list[dict]:
    frames = []
    for frame in dict_items(value)[:MAXIMUM_FRAMES]:
        index = frame.get("imageIndex")
        entry = pick(frame, FRAME_FIELDS)
        if type(index) is int and 0 <= index < len(images) and isinstance(images[index], dict):
            used.add(index)
            entry["image"] = public_value(images[index].get("name"))
        frames.append(entry)
    return frames


def public_return_address(thread: dict, images: list, used: set[int]) -> dict:
    """The last call the crashed function made. It tells apart checks that end at one shared trap.

    Only a position inside a listed image is kept, never the register value itself.
    """
    state = thread.get("threadState")
    register = state.get("lr") if isinstance(state, dict) else None
    address = register.get("value") if isinstance(register, dict) else None
    if not thread.get("triggered") or type(address) is not int:
        return {}
    for index, image in enumerate(images):
        base, size = (image.get("base"), image.get("size")) if isinstance(image, dict) else (None, None)
        if type(base) is int and type(size) is int and base <= address < base + size:
            used.add(index)
            return {"returnAddress": {"imageOffset": address - base, "image": public_value(image.get("name"))}}
    return {}


def public_report(body: dict) -> dict:
    """The process, exception and stacks of a parsed .ips body, without machine or user details."""
    images = body.get("usedImages") if isinstance(body.get("usedImages"), list) else []
    used: set[int] = set()
    threads = [{**pick(thread, ("name", "queue", "triggered")),
                **public_return_address(thread, images, used),
                "frames": public_frames(thread.get("frames"), images, used)}
               for thread in dict_items(body.get("threads"))]
    specific = body.get("asi") if isinstance(body.get("asi"), dict) else {}
    os_version = pick(body.get("osVersion"), ("train", "build"))
    return {
        **pick(body, PROCESS_FIELDS),
        "launchedAt": utc(report_time(body.get("procLaunch"))),
        "crashedAt": utc(report_time(body.get("captureTime"))),
        "osVersion": os_version,
        "bundleInfo": pick(body.get("bundleInfo"), ("CFBundleIdentifier", "CFBundleShortVersionString",
                                                    "CFBundleVersion")),
        "exception": pick(body.get("exception"), EXCEPTION_FIELDS),
        "termination": pick(body.get("termination"), TERMINATION_FIELDS),
        "exceptionReason": pick(body.get("exceptionReason"), EXCEPTION_REASON_FIELDS),
        "applicationSpecificInformation": {
            public_text(library): public_value(lines) for library, lines in specific.items()},
        "lastExceptionBacktrace": public_frames(body.get("lastExceptionBacktrace"), images, used),
        "threads": threads,
        "images": [pick(images[index], IMAGE_FIELDS) for index in sorted(used)],
    }


def read_report(path: Path) -> dict | None:
    """The JSON body after an .ips header line, or None while it is unreadable or incomplete."""
    try:
        if path.is_symlink() or path.stat().st_size > MAXIMUM_REPORT_BYTES:
            return None
        body = json.loads(path.read_text(errors="replace").split("\n", 1)[1])
    except (OSError, ValueError, IndexError):
        return None
    return body if isinstance(body, dict) else None


def crashed_program_uuid(path: Path) -> str | None:
    """The identifier in the .ips header line: that of the program that crashed, not of a library."""
    try:
        with path.open(errors="replace") as report:
            uuid = json.loads(report.readline(MAXIMUM_HEADER_BYTES)).get("slice_uuid")
    except (OSError, ValueError, AttributeError):
        return None
    return uuid.upper() if isinstance(uuid, str) else None


def public_evidence(path: Path, body: dict) -> dict:
    return {"report": path.name, **public_report(body)}


def write_json(path: Path, value) -> None:
    output_file(path).write_text(json.dumps(value, indent=2) + "\n")


def save_public_report(source: Path, destination: Path) -> bool:
    """Write the publishable part of one report. False when the report is unreadable or incomplete."""
    body = read_report(source)
    if body is None:
        return False
    write_json(destination, public_evidence(source, body))
    return True


def modified_since(path: Path, since: float) -> bool:
    try:
        return path.stat().st_mtime >= since
    except OSError:
        return False


def probe_at(commands: list[dict], moment: float | None) -> str | None:
    """The command running at a moment, or the last one that had finished by then."""
    if moment is None:
        return None
    earlier = None
    for command in commands:
        started = command.get("startedAt")
        if started is None or started > moment:
            continue
        if moment <= started + command["seconds"]:
            return command["name"]
        earlier = command["name"]
    return f"after {earlier}" if earlier else "before the first command"


class CrashReportCollector:
    """Copies reports that appear while a job runs and names the probes involved in each.

    A helper can die while its probe shuts down and be reported while the next probe runs, so the
    index keeps three answers apart: which probe was running when the process launched, when it
    crashed, and when macOS wrote the report. The launch time identifies the owner.

    Reports that exist when the collector is created are old. A caller that can only look after its
    command failed passes `since`, the time the command started.
    """

    def __init__(self, directory: Path, source: Path = DEFAULT_CRASHES_DIR, *,
                 prefixes: tuple[str, ...] = DEFAULT_CRASH_PREFIXES, since: float | None = None,
                 label: str = EVIDENCE_LABEL):
        self.directory = directory
        self.source = source
        self.prefixes = prefixes
        self.label = label
        self.index_name = f"{label}s.json"
        self.seen = {path.name for path in self.reports()
                     if since is None or not modified_since(path, since)}
        self.entries: list[dict] = []

    def reports(self) -> list[Path]:
        return crash_paths(self.source, self.prefixes)

    def collect(self, commands: list[dict], *, final: bool = False) -> int:
        """Save reports not seen before. One still being written is left for the next call."""
        saved = 0
        for path in sorted(self.reports(), key=lambda item: item.name):
            if path.name in self.seen:
                continue
            body = read_report(path)
            if body is None and not final:
                continue
            self.seen.add(path.name)
            self.save(path, body, commands)
            saved += 1
        return saved

    def settle(self, commands: list[dict], seconds: float = SETTLE_SECONDS) -> None:
        """Wait for a report from the last probe's shutdown, then record even unreadable ones."""
        deadline = time.monotonic() + seconds
        while not self.collect(commands) and time.monotonic() < deadline:
            time.sleep(1)
        self.collect(commands, final=True)

    def save(self, path: Path, body: dict | None, commands: list[dict]) -> None:
        try:
            written = path.stat().st_mtime
        except OSError:
            written = None
        body = body or {}
        launched, crashed = report_time(body.get("procLaunch")), report_time(body.get("captureTime"))
        entry = {
            "report": path.name, "evidence": None, "readable": bool(body),
            "launchedAt": utc(launched), "launchedDuring": probe_at(commands, launched),
            "crashedAt": utc(crashed), "crashedDuring": probe_at(commands, crashed),
            "writtenAt": utc(written), "writtenDuring": probe_at(commands, written),
        }
        if body and len(self.entries) < MAXIMUM_REPORTS:
            entry["evidence"] = f"{self.label}-{len(self.entries) + 1}.json"
            write_json(self.directory / entry["evidence"], public_evidence(path, body))
        self.entries.append(entry)
        write_json(self.directory / self.index_name, self.entries)
        print(f"::warning::New crash report {path.name}: process launched during "
              f"{entry['launchedDuring'] or 'unknown'}, crashed during {entry['crashedDuring'] or 'unknown'}, "
              f"report written during {entry['writtenDuring'] or 'unknown'}; "
              f"see {entry['evidence'] or self.index_name}", flush=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--directory", type=Path, required=True, help="existing evidence directory")
    parser.add_argument("--since", type=float, required=True,
                        help="Unix time the command started; older reports are ignored")
    parser.add_argument("--seconds", type=float, default=SETTLE_SECONDS,
                        help="how long to wait for a late report")
    options = parser.parse_args()
    if not options.directory.is_dir():
        parser.error(f"evidence directory does not exist: {options.directory}")
    collector = CrashReportCollector(options.directory, since=options.since)
    collector.settle([], options.seconds)
    print(f"Crash reports captured: {len(collector.entries)}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
