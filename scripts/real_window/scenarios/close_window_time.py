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

from collections.abc import Callable
from pathlib import Path
import subprocess
import time
from urllib.parse import quote

from browser import Browser, BrowserError
from desktop import KEYS, wait_until
from evidence import Evidence
from scenarios.close_window_question import QUESTION, STAY, TEXT, has_text, write
from scenarios.dialogs import PromptCase
from site_server import Site
from scenarios.large_upgrade import shared_keychain
from scenarios.update import forget_keychain_item
from scenarios.upgrade_retention import dismiss_security_agent, keychain_prompts
from steps import Case, clear_system_prompt, run_cases, with_new_profile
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
    result["probe"] = timing
    if "gone" in timing:
        result["phases ms"] = measure_phases(case.browser.pid, window, timing)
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


def one_page(case: Case) -> None:
    times = []
    for number in range(SHORT_ROUNDS):
        if number:
            case.browser.window_id = None
            case.browser.open_window("cmd")
        open_page(case, f"/titled.html?name=open-{number}", f"open-{number}", "l")
        times.append(closing_time(case))
    case.save("times.json", times)
    case.check(f"every window is gone in {LIMIT_MS} ms", all(map(is_in_time, times)), times)
    check_pages_end(case)


def many_pages(count: int) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        open_many(case, count)
        case.look("before")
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


MAX_PROBE_GAP_MS = 50.0
MAX_ROUND_ATTEMPTS = 3
AB_PARK_DIR = Path("/tmp/a4-parked")


def _ab_mount(browser: Browser, parked: dict[str, Path], state: dict[str, str | None], label: str) -> None:
    import plistlib
    import shutil
    if state["active"] == label:
        return
    browser.stop()
    if state["active"] is not None:
        if browser.app.exists():
            shutil.move(str(browser.app), str(parked[state["active"]]))
        state["active"] = None
    shutil.move(str(parked[label]), str(browser.app))
    state["active"] = label
    browser.info = plistlib.loads((browser.app / "Contents/Info.plist").read_bytes())


def _resolve_new_first() -> bool:
    import json
    import os
    event_path = os.environ.get("GITHUB_EVENT_PATH")
    if event_path and Path(event_path).is_file():
        try:
            payload = json.loads(Path(event_path).read_text())
            reason = str(payload.get("inputs", {}).get("reason", "")).lower()
            if "new-first" in reason:
                return True
            if "old-first" in reason:
                return False
        except (OSError, ValueError):
            pass
    return int(os.environ.get("GITHUB_RUN_NUMBER", "0")) % 2 == 1


def _probe_summary(taken: dict) -> dict[str, float | int | None]:
    probe = taken.get("probe", {})
    started = probe.get("started")
    trans = probe.get("transparent")
    last_seen = probe.get("lastSeen")
    gone = probe.get("gone")
    return {
        "window": round(taken["window"], 1) if taken.get("window") is not None else None,
        "transparent": round((trans - started) * 1000, 1) if trans is not None and started is not None else None,
        "last_seen": round((last_seen - started) * 1000, 1) if last_seen is not None and started is not None else None,
        "gone": round((gone - started) * 1000, 1) if gone is not None and started is not None else None,
        "gap": round((gone - last_seen) * 1000, 1) if gone is not None and last_seen is not None else None,
        "max_look_ms": round(probe["maxLookMs"], 1) if "maxLookMs" in probe else None,
        "max_gap_ms": round(probe["maxGapMs"], 1) if "maxGapMs" in probe else None,
        "samples": probe.get("samples"),
    }


def ab_round(parked: dict[str, Path], state: dict[str, str | None], which: str, label: str) -> Callable[[Case], None]:
    def run_round(case: Case) -> None:
        _ab_mount(case.browser, parked, state, which)
        attempts: list[dict] = []
        final_taken: dict | None = None
        unmeasurable_reason: str | None = None
        hard_fail_x: bool = False

        for attempt in range(1, MAX_ROUND_ATTEMPTS + 1):
            try:
                case.browser.start_clean()
                if keychain_prompts(case):
                    dismiss_security_agent(case)
                clear_system_prompt(case)
                if case.browser.element("Skip Setup"):
                    raise BrowserError("first-run window still open")
                open_many(case, 300)
                if keychain_prompts(case):
                    dismiss_security_agent(case)
                clear_system_prompt(case)
                open_count = len(open_pages(case.site))
                if open_count != 300:
                    raise BrowserError(f"pre-close check failed: {open_count} of 300 open")
            except BrowserError as error:
                print(f"A4 AB [{label}] attempt {attempt}/{MAX_ROUND_ATTEMPTS} prep retry: {error}", flush=True)
                attempts.append({"attempt": attempt, "prep_error": str(error)})
                if attempt == MAX_ROUND_ATTEMPTS:
                    case.save("times.json", {"attempts": attempts})
                    raise
                continue

            case.look(f"before-a{attempt}")
            taken = closing_time(case)
            case.look(f"after-a{attempt}")
            phases = taken.get("phases ms", {})
            s = _probe_summary(taken)
            taken["summary"] = s
            taken["attempt"] = attempt
            attempts.append(taken)
            print(
                f"A4 AB [{label} a{attempt}] window={s['window']}ms trans={s['transparent']}ms "
                f"last_seen={s['last_seen']}ms gone={s['gone']}ms gap={s['gap']}ms "
                f"max_look={s['max_look_ms']}ms max_gap={s['max_gap_ms']}ms "
                f"prep={phases.get('prepare', -1):.1f}ms orderOut={phases.get('orderOut', -1):.1f}ms "
                f"flush={phases.get('flush', -1):.1f}ms flush_to_gone={phases.get('flush to gone', -1):.1f}ms",
                flush=True,
            )

            gap = s["gap"]
            x_ms = s["last_seen"]
            y_ms = s["gone"]
            if gap is not None and gap > MAX_PROBE_GAP_MS:
                note = f"not measurable, window gone between {x_ms} and {y_ms}"
                taken["measurable"] = False
                taken["note"] = note
                print(f"A4 AB [{label} a{attempt}] {note}", flush=True)
                if x_ms is not None and x_ms > LIMIT_MS:
                    final_taken = taken
                    hard_fail_x = True
                    break
                unmeasurable_reason = note
                if attempt < MAX_ROUND_ATTEMPTS:
                    continue
                final_taken = taken
                break

            taken["measurable"] = True
            unmeasurable_reason = None
            final_taken = taken
            break

        payload = dict(final_taken or {})
        payload["attempts"] = attempts
        case.save("times.json", payload)

        if hard_fail_x:
            if label.startswith("new"):
                case.check(f"the window is gone in {LIMIT_MS} ms", False, payload)
        elif unmeasurable_reason is not None:
            case.not_tested(f"the window is gone in {LIMIT_MS} ms", unmeasurable_reason)
        elif label.startswith("new") and final_taken is not None:
            case.check(f"the window is gone in {LIMIT_MS} ms", is_in_time(final_taken), payload)
        check_pages_end(case)

    return run_round


def run(browser: Browser, evidence: Evidence) -> None:
    compare_app = browser.app.with_name("Shaar compare.app")
    if compare_app.exists():
        import os
        import shutil
        browser.stop()
        if AB_PARK_DIR.exists():
            shutil.rmtree(AB_PARK_DIR, ignore_errors=True)
        AB_PARK_DIR.mkdir(parents=True, exist_ok=True)
        parked = {
            "old": AB_PARK_DIR / "Shaar-old.app",
            "new": AB_PARK_DIR / "Shaar-new.app",
        }
        shutil.move(str(compare_app), str(parked["old"]))
        shutil.move(str(browser.app), str(parked["new"]))
        state: dict[str, str | None] = {"active": None}
        new_first = _resolve_new_first()
        order_name = "new-first" if new_first else "old-first"
        print(f"A4 AB ORDER: {order_name} (GITHUB_RUN_NUMBER={os.environ.get('GITHUB_RUN_NUMBER')})", flush=True)
        cases = {}
        for r in (1, 2, 3, 4):
            if new_first:
                cases[f"new r{r} 300 open pages"] = ab_round(parked, state, "new", f"new r{r}")
                cases[f"old r{r} 300 open pages"] = ab_round(parked, state, "old", f"old r{r}")
            else:
                cases[f"old r{r} 300 open pages"] = ab_round(parked, state, "old", f"old r{r}")
                cases[f"new r{r} 300 open pages"] = ab_round(parked, state, "new", f"new r{r}")
        try:
            forget_keychain_item()
            with shared_keychain(AB_PARK_DIR, parked["old"], parked["new"]):
                run_cases(browser, evidence, cases)
        finally:
            _ab_mount(browser, parked, state, "new")
            browser.stop()
            shutil.rmtree(AB_PARK_DIR, ignore_errors=True)
        return
    # First, because each of these cases forgets the reports of its pages at its end.
    quits = {f"Command-Q with {count} open page{'s' if count > 1 else ''}":
             with_two_spaces(quit_and_cancel(count, thinks)) for count, thinks in QUITS.items()}
    run_cases(browser, evidence, quits, PromptCase)
    run_cases(browser, evidence, {"one open page": with_new_profile(one_page)}
              | {f"{count} open pages": with_new_profile(many_pages(count)) for count in MANY})
