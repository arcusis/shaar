# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How long a window takes to close, and a quit to ask, with one open page, with 100 and with 300.

The user must not wait for the pages, so the window has to be off the screen in time also with many of them. The budget
is half a second (#4277). Every page says when it ends, because the pages end behind the screen.

A quit asks every page first. The app ends itself after 3.5 seconds in which nothing happens, so the question of the
last page has to come before that, or its text would be gone.
"""

from __future__ import annotations

from collections import deque
from collections.abc import Callable
import json
import re
import subprocess
import time
from urllib.parse import quote

from browser import Browser, BrowserError
from desktop import KEYS, wait_until
from evidence import Evidence
from scenarios.close_window_question import QUESTION, STAY, TEXT, has_text, write
from scenarios.dialogs import PromptCase
from site_server import Site
from steps import Case, run_cases, with_new_profile
from tabs import comes_on_screen, open_page
from two_spaces import with_two_spaces


SHORT_ROUNDS, MANY = 5, (100, 300)
LINKS = "links"
COLUMNS, CELL = 25, 30  # As in many.html.
LIMIT_MS = 500
# Chromium lets a page that is long behind report only once a minute.
LONGEST_SILENCE = 65
ASKS = "asks"
TITLED = "/titled.html?"
# The pages of each quit, and how many milliseconds each of the others thinks when it is asked. With 300 pages the page
# with the text is then reached long after 3.5 seconds, on a fast Mac too.
QUITS = {1: 0, 100: 1, 300: 30}
AFTER_CANCEL = 5  # Longer than the time after which a quit without progress ends the app.
TRIES = 3  # A click can get lost while the app is busy with the pages before.


def open_pages(site: Site) -> set[str]:
    """The pages that have loaded and have not ended."""
    loaded, ended = site.latest("load"), site.latest("pagehide")
    return {page for page, when in loaded.items() if ended.get(page, 0) < when}


def open_many(case: Case, count: int, kind: str = TITLED) -> None:
    """One page in front with a link to each of the others. A Command-click opens one behind, without waiting for it."""
    open_page(case, f"/many.html?name={LINKS}&count={count - 1}&link={quote(kind, safe='')}", LINKS, "l")
    links = case.browser.box(LINKS, "links")
    wanted = {f"open-{number}": number for number in range(count - 1)}
    for _ in range(TRIES):
        for page in [page for page in wanted if page not in open_pages(case.site)]:
            row, column = divmod(wanted[page], COLUMNS)
            case.desktop.command_click(links["x"] + CELL * (column + 0.5), links["y"] + CELL * (row + 0.5))
        if wait_until(lambda: len(open_pages(case.site)) == count, 60, 0.5):
            return
    raise BrowserError(f"{len(open_pages(case.site))} of {count} pages are open")


def close_phases(window: int, timing: dict, lines: str) -> dict:
    """Use only this close. Window numbers can be reused within the same app process."""
    start, gone = timing["started"], timing["gone"]
    for line in lines.splitlines():
        _, marker, fields = line.partition(f"Hide window {window} uptime ")
        if not marker:
            continue
        try:
            entry, before, after, *flush = map(float, fields.split())
        except ValueError:
            continue
        if len(flush) > 1:
            continue
        end = flush[0] if flush else after
        if start <= entry <= before <= after <= end and entry <= gone:
            # WindowServer can report removal while orderOut is still on the stack.
            phases = {"shortcut to entry": (entry - start) * 1000, "entry to orderOut end": (after - entry) * 1000,
                      "orderOut end to gone": (gone - after) * 1000, "prepare": (before - entry) * 1000,
                      "orderOut": (after - before) * 1000,
                      "uptime": [start, entry, before, after, *flush, gone]}
            if flush:
                phases.update({"entry to flush": (end - entry) * 1000, "flush": (end - after) * 1000,
                               "flush to gone": (gone - end) * 1000})
            return phases
    return {"error": "No matching window-close record"}


def measure_phases(pid: int, window: int, timing: dict) -> dict:
    predicate = f'processID == {pid} AND subsystem == "com.arcusis.browser" AND category == "window-close"'
    try:
        done = subprocess.run(["/usr/bin/log", "show", "--last", "2m", "--style", "compact", "--predicate", predicate],
                              capture_output=True, text=True, check=True, timeout=30)
    except (subprocess.SubprocessError, OSError) as error:
        return {"error": str(error)}
    return close_phases(window, timing, done.stdout)


def closing_time(case: Case) -> dict:
    """Milliseconds from Shift-Command-W: until the first and the last page ended, and until the window is off the
    screen, or None for a window that is still there after 60 seconds."""
    window = case.browser.window()["id"]
    case.desktop.before_key()
    timing = case.desktop.call("time-window-close", window, KEYS["w"], "cmd+shift", timeout=65)
    started, closed = timing["started"], timing["window"]
    wait_until(lambda: not open_pages(case.site), 15, 0.2)  # They can end after their window is gone.
    ends = [round((when - started) * 1000) for when in case.site.latest("pagehide", since=started).values()]
    result = {"window": closed, "pages": len(ends), "first page": min(ends, default=None),
              "last page": max(ends, default=None)}
    if "gone" in timing:
        result["phases ms"] = measure_phases(case.browser.pid, window, timing)
        result["probe"] = timing
        print(f"Window close {case.name} {result}", flush=True)
    return result


def is_in_time(taken: dict) -> bool:
    return taken["window"] is not None and taken["window"] < LIMIT_MS


def pages_that_run_on(site: Site) -> list[str]:
    """The report of an end can get lost when hundreds of pages end at once. A page that runs on reports again."""
    silent, since = open_pages(site), time.monotonic()

    def reporting() -> list[str]:
        return sorted(silent & site.latest("state", since).keys())

    return wait_until(reporting, LONGEST_SILENCE, 0.5) if silent else []


def check_pages_end(case: Case) -> None:
    left = pages_that_run_on(case.site)
    case.check("no page runs on without its window", not left, left)


_SIZE_RE = re.compile(r"^(\d+(?:\.\d+)?)\s*([BKMGT]?)$", re.IGNORECASE)
_SIZE_FACTORS = {"B": 1 / (1024 * 1024), "K": 1 / 1024, "M": 1.0, "G": 1024.0, "T": 1024.0 * 1024.0}
_SWAP_RE = re.compile(r"(total|used|free)\s*=\s*([0-9.]+)([BKMGT])", re.IGNORECASE)
_VM_PAGE_SIZE_RE = re.compile(r"page size of (\d+) bytes")
_MEM_PRESSURE_RE = re.compile(r"free percentage:\s*(\d+)%")


def parse_size_mb(raw: str) -> float | None:
    cleaned = raw.strip().rstrip("+-")
    match = _SIZE_RE.match(cleaned)
    if not match:
        return None
    unit = (match.group(2) or "B").upper()
    return float(match.group(1)) * _SIZE_FACTORS[unit]


def classify_process(pid: int, root_pid: int, args: str) -> str:
    if pid == root_pid:
        return "main"
    if "--type=renderer" in args:
        return "renderer"
    if "--type=gpu-process" in args:
        return "gpu"
    if "--type=utility" in args:
        if "NetworkService" in args:
            return "network"
        return "utility"
    marker = "--type="
    if marker in args:
        return args.split(marker, 1)[1].split(None, 1)[0] or "other"
    return "other"


def parse_ps_processes(output: str, root_pid: int) -> list[dict]:
    rows: dict[int, tuple[int, int, int, str]] = {}
    children: dict[int, list[int]] = {}
    for line in output.splitlines():
        parts = line.strip().split(None, 4)
        if len(parts) < 5:
            continue
        try:
            pid, ppid, rss_kb, vsz_kb = int(parts[0]), int(parts[1]), int(parts[2]), int(parts[3])
        except ValueError:
            continue
        args = parts[4]
        rows[pid] = (ppid, rss_kb, vsz_kb, args)
        children.setdefault(ppid, []).append(pid)
    matched: set[int] = set()
    queue = deque([root_pid]) if root_pid in rows else deque()
    while queue:
        current = queue.popleft()
        if current in matched:
            continue
        matched.add(current)
        queue.extend(children.get(current, ()))
    for pid, (_, _, _, args) in rows.items():
        if "Shaar.app/" in args:
            matched.add(pid)
    result = []
    for pid in sorted(matched):
        _, rss_kb, vsz_kb, args = rows[pid]
        result.append({
            "pid": pid,
            "kind": classify_process(pid, root_pid, args),
            "rss_mb": rss_kb / 1024.0,
            "vsz_mb": vsz_kb / 1024.0,
        })
    return result


def parse_top_memory(output: str) -> tuple[dict[int, tuple[float | None, float | None]], str | None]:
    per_pid: dict[int, tuple[float | None, float | None]] = {}
    phys_mem: str | None = None
    in_table = False
    for line in output.splitlines():
        stripped = line.strip()
        if stripped.startswith("PhysMem:"):
            phys_mem = stripped.removeprefix("PhysMem:").strip()
            continue
        if stripped.startswith("PID "):
            in_table = True
            continue
        if not in_table or not stripped:
            continue
        parts = stripped.split()
        if len(parts) < 3:
            continue
        try:
            pid = int(parts[0])
        except ValueError:
            continue
        per_pid[pid] = (parse_size_mb(parts[1]), parse_size_mb(parts[2]))
    return per_pid, phys_mem


def parse_vm_stat(output: str) -> dict:
    page_size = 16384
    if match := _VM_PAGE_SIZE_RE.search(output):
        page_size = int(match.group(1))
    raw: dict[str, int] = {}
    for line in output.splitlines()[1:]:
        if ":" not in line:
            continue
        key, value = line.split(":", 1)
        digits = value.strip().rstrip(".")
        if digits.isdigit():
            raw[key.strip().strip('"')] = int(digits)

    def to_mb(key: str) -> float | None:
        pages = raw.get(key)
        return round(pages * page_size / (1024 * 1024), 1) if pages is not None else None

    return {
        "page_size": page_size,
        "free_mb": to_mb("Pages free"),
        "active_mb": to_mb("Pages active"),
        "inactive_mb": to_mb("Pages inactive"),
        "speculative_mb": to_mb("Pages speculative"),
        "wired_mb": to_mb("Pages wired down"),
        "purgeable_mb": to_mb("Pages purgeable"),
        "stored_in_compressor_mb": to_mb("Pages stored in compressor"),
        "occupied_by_compressor_mb": to_mb("Pages occupied by compressor"),
        "pageins": raw.get("Pageins"),
        "pageouts": raw.get("Pageouts"),
        "swapins": raw.get("Swapins"),
        "swapouts": raw.get("Swapouts"),
        "compressions": raw.get("Compressions"),
        "decompressions": raw.get("Decompressions"),
    }


def parse_swapusage(output: str) -> dict:
    swap: dict[str, float] = {}
    for key, number, unit in _SWAP_RE.findall(output):
        value = parse_size_mb(f"{number}{unit}")
        if value is not None:
            swap[f"{key.lower()}_mb"] = round(value, 1)
    return swap


def _run_cmd(args: list[str], timeout: float = 10) -> str:
    try:
        done = subprocess.run(args, capture_output=True, text=True, check=True, timeout=timeout)
        return done.stdout
    except (subprocess.SubprocessError, OSError):
        return ""


def memory_snapshot(root_pid: int, label: str) -> dict:
    started = time.monotonic()
    ps_out = _run_cmd(["ps", "-axo", "pid=,ppid=,rss=,vsz=,args="])
    top_out = _run_cmd(["top", "-l", "1", "-s", "0", "-stats", "pid,mem,cmprs"])
    vm_out = _run_cmd(["vm_stat"])
    sysctl_out = _run_cmd(["sysctl", "hw.memsize", "vm.swapusage"])
    pressure_out = _run_cmd(["memory_pressure", "-Q"])

    procs = parse_ps_processes(ps_out, root_pid)
    top_mem, phys_mem = parse_top_memory(top_out)

    by_kind: dict[str, dict[str, float | int]] = {}
    total_rss = total_vsz = total_fp = total_cmprs = 0.0
    have_top = bool(top_mem)
    for proc in procs:
        kind = proc["kind"]
        bucket = by_kind.setdefault(kind, {"count": 0, "rss_mb": 0.0, "vsz_mb": 0.0,
                                           "footprint_mb": 0.0, "compressed_mb": 0.0})
        bucket["count"] = int(bucket["count"]) + 1
        bucket["rss_mb"] = float(bucket["rss_mb"]) + proc["rss_mb"]
        bucket["vsz_mb"] = float(bucket["vsz_mb"]) + proc["vsz_mb"]
        total_rss += proc["rss_mb"]
        total_vsz += proc["vsz_mb"]
        fp, cmprs = top_mem.get(proc["pid"], (None, None))
        if fp is not None:
            bucket["footprint_mb"] = float(bucket["footprint_mb"]) + fp
            total_fp += fp
        if cmprs is not None:
            bucket["compressed_mb"] = float(bucket["compressed_mb"]) + cmprs
            total_cmprs += cmprs

    for bucket in by_kind.values():
        for metric in ("rss_mb", "vsz_mb", "footprint_mb", "compressed_mb"):
            bucket[metric] = round(float(bucket[metric]), 1)

    totals: dict[str, float | int | None] = {
        "count": len(procs),
        "rss_mb": round(total_rss, 1),
        "vsz_mb": round(total_vsz, 1),
        "footprint_mb": round(total_fp, 1) if have_top else None,
        "compressed_mb": round(total_cmprs, 1) if have_top else None,
    }
    renderer = by_kind.get("renderer")
    if renderer and int(renderer["count"]) > 0:
        rcount = int(renderer["count"])
        totals["renderer_avg_rss_mb"] = round(float(renderer["rss_mb"]) / rcount, 1)
        if have_top:
            totals["renderer_avg_footprint_mb"] = round(float(renderer["footprint_mb"]) / rcount, 1)

    ram_total_mb = None
    for line in sysctl_out.splitlines():
        if line.startswith("hw.memsize:"):
            raw_bytes = line.split(":", 1)[1].strip()
            if raw_bytes.isdigit():
                ram_total_mb = round(int(raw_bytes) / (1024 * 1024), 1)
    free_pct = None
    if match := _MEM_PRESSURE_RE.search(pressure_out):
        free_pct = int(match.group(1))

    return {
        "label": label,
        "collect_ms": round((time.monotonic() - started) * 1000, 1),
        "processes": by_kind,
        "totals": totals,
        "machine": {
            "ram_total_mb": ram_total_mb,
            "free_pct": free_pct,
            "phys_mem": phys_mem,
            "swap": parse_swapusage(sysctl_out),
            "vm_stat": parse_vm_stat(vm_out),
        },
    }


def record_memory(case: Case, label: str) -> dict | None:
    pid = getattr(case.browser, "pid", None)
    if not (isinstance(pid, int) and not isinstance(pid, bool) and pid > 0):
        return None
    snap = memory_snapshot(pid, label)
    case.save("memory-before-close.json", snap)
    print(f"MEMORY_PROBE {json.dumps(snap, separators=(',', ':'))}", flush=True)
    return snap

def one_page(case: Case) -> None:
    times = []
    for number in range(SHORT_ROUNDS):
        if number:
            case.browser.window_id = None
            case.browser.open_window("cmd")
        open_page(case, f"/titled.html?name=open-{number}", f"open-{number}", "l")
        if number == 0:
            record_memory(case, "1 page")
        times.append(closing_time(case))
    case.save("times.json", times)
    case.check(f"every window is gone in {LIMIT_MS} ms", all(map(is_in_time, times)), times)
    check_pages_end(case)


def many_pages(count: int) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        open_many(case, count)
        case.look("before")
        record_memory(case, f"{count} pages")
        taken = closing_time(case)
        case.save("times.json", taken)
        case.look("after")
        case.check(f"the window is gone in {LIMIT_MS} ms", is_in_time(taken), taken)
        check_pages_end(case)
    return action


# Command-Q

def go_to_other_space(case: PromptCase) -> None:
    """There are two Spaces, and the last one comes before the first."""
    case.desktop.key("[", "ctrl+alt")
    time.sleep(1)


def open_page_that_asks(case: PromptCase) -> None:
    """The last page of all, with text, in the other Space. Then the Space of the others is in front again.

    The other Space has a profile of its own. Chromium asks the pages of the profile that was used first before those
    of the next one. Within a profile the order is chance.
    """
    go_to_other_space(case)
    open_page(case, f"/leave.html?name={ASKS}&title=Page%20{ASKS}", ASKS, "l")
    write(case, ASKS)
    go_to_other_space(case)
    if not wait_until(lambda: (case.site.state(ASKS) or {}).get("hidden"), 10):
        raise BrowserError("The page that asks did not go behind")


def question_time(case: PromptCase) -> dict:
    """Seconds from Command-Q until a sheet is on screen, or None when the app ends without one or does nothing.

    The sheet is a window of its own. A look at the elements of the app would hold it up. Every page also says when it
    was told, which is before its question.
    """
    before = {item["id"] for item in case.browser.windows()}

    def outcome() -> str | None:
        if any(item["id"] not in before and item["layer"] == 0 for item in case.browser.windows()):
            return "asks"
        return None if case.browser.running() else "ended"

    case.browser.bring_to_front()
    started = time.monotonic()
    case.desktop.key("q", "cmd")
    found = wait_until(outcome, 60, 0.02) or "does nothing"
    seconds = round(time.monotonic() - started, 2)
    told = {page: round(when - started, 2) for page, when in case.site.latest("beforeunload", since=started).items()}
    return {"question": seconds if found == "asks" else None, "app": found, "ended after": seconds if found == "ended"
            else None, "pages told": len(told), "first page": min(told.values(), default=None),
            "page with the text": told.get(ASKS)}


def require_last(count: int, taken: dict) -> None:
    """The time says nothing when the page with the text did not have to wait for the others."""
    if taken["question"] is not None and taken["pages told"] <= count // 2:
        raise BrowserError(f"The question came after only {taken['pages told']} of {count} pages were told")


def quit_and_cancel(count: int, thinks: int) -> Callable[[PromptCase], None]:
    def action(case: PromptCase) -> None:
        if count > 1:  # The others hear that they are to end, and do not ask.
            open_many(case, count - 1, f"/leave.html?wait={thinks}&")
        open_page_that_asks(case)
        if len(open_pages(case.site)) != count:
            raise BrowserError(f"{len(open_pages(case.site))} of {count} pages are open")
        case.look("before")
        taken = question_time(case)
        case.save("quit.json", taken)
        case.look("question")
        require_last(count, taken)
        if case.check("the question comes before the app ends", taken["question"] is not None, taken):
            check_cancel(case)
        case.browser.stop()
    return action


def check_cancel(case: PromptCase) -> None:
    if not case.check("the page with the text asks whether to leave", case.wait_sheet(QUESTION, 60)):
        return
    time.sleep(0.6)  # The sheet takes no yes in its first half second.
    cancelled = case.press(STAY)
    time.sleep(AFTER_CANCEL)
    case.look("stayed")
    if not case.check("the app still runs after Cancel", case.browser.running()):
        return
    ended = sorted(case.site.latest("pagehide", since=cancelled))
    case.check("no page ends after Cancel", not ended, ended)
    # It asked from behind, and its question names only the site.
    if not case.check("the page that asks is in front", comes_on_screen(case, ASKS)):
        go_to_other_space(case)
    found = has_text(case, ASKS, behind_a_tab=False)
    case.check("the page that asks has its text", found == TEXT, found)


def run(browser: Browser, evidence: Evidence) -> None:
    # First, because each of these cases forgets the reports of its pages at its end.
    quits = {f"Command-Q with {count} open page{'s' if count > 1 else ''}":
             with_two_spaces(quit_and_cancel(count, thinks)) for count, thinks in QUITS.items()}
    run_cases(browser, evidence, quits, PromptCase)
    run_cases(browser, evidence, {"one open page": with_new_profile(one_page)}
              | {f"{count} open pages": with_new_profile(many_pages(count)) for count in MANY})
