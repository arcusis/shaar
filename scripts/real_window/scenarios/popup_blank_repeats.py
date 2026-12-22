# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Repeated popup blanking and visibility checks (50 positioned + 50 sized) with recovery probes."""

from __future__ import annotations

import contextlib
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import tempfile
import time

from browser import Browser, BrowserError
from desktop import DesktopError, center, near_colour, overlap, wait_until
from evidence import Evidence
from scenarios.fullscreen import COLOUR_TOLERANCE, is_clip


OPENER_PAGE = "windows"
SAMPLE_TIMES = (0.5, 2.0, 4.0)
# The page loads in a process of its own, so it can be ready before the app has put its window on the
# screen. In 600 rounds of older builds the window was there half a second after the load. Two seconds
# leave room for a busy Mac, and a person who clicked would notice more than that.
WINDOW_LIMIT = 2.0
WHITE_THRESHOLD = 245
BAND_COLOUR = (16, 96, 224)  # The band in popup.html.
PROBE_SETTLE_SECONDS = 0.6
MAX_NOT_RUN_IN_A_ROW = 3
STEP_ERRORS = (BrowserError, DesktopError, subprocess.SubprocessError)

# (mode_name, button_id, popup_page, rounds, narrow_opener)
MODE_SPECS: tuple[tuple[str, str, str, int, bool], ...] = (
    ("position_over_opener", "placed", "placed-popup", 25, False),
    ("position_beside_opener", "beside", "beside-popup", 25, True),
    ("size", "unplaced", "unplaced-popup", 50, False),
)


def is_blank_white(pixel: list[int] | tuple[int, ...]) -> bool:
    """True when a sampled RGB pixel is solid white (or near-white blank window background)."""
    return len(pixel) >= 3 and all(channel >= WHITE_THRESHOLD for channel in pixel[:3])


def is_band(pixel: list[int] | tuple[int, ...]) -> bool:
    """True for the colour of the popup's own content, which a popup that lost its content does not show."""
    return near_colour(pixel, BAND_COLOUR, COLOUR_TOLERANCE)


def sample_points(frame: dict) -> list[tuple[float, float]]:
    """A point on the popup's content band and one on its page background near the bottom."""
    cx = center(frame)[0]
    return [
        (cx, frame["y"] + frame["height"] * 0.65),
        (cx, frame["y"] + frame["height"] * 0.90),
    ]


def in_page_order(events: list[dict]) -> list[dict]:
    """Reports in the order the page made them; two requests can overtake each other on the way."""
    return sorted(events, key=lambda item: item.get("at", 0))


def hidden_after_visible(events: list[dict]) -> list[dict]:
    """The reports in which a visible popup had become hidden (ignores a popup that loads hidden).

    Every report counts: a popup that is visible when it loads sends no event for that.
    """
    was_visible = False
    found: list[dict] = []
    for item in in_page_order(events):
        hidden = (item.get("state") or {}).get("hidden")
        if hidden is None:
            continue
        if hidden and was_visible:
            found.append(item)
        was_visible = not hidden
    return found


def ever_visible(events: list[dict]) -> bool:
    """Whether any reported event saw the popup with hidden=False."""
    return any(not (item.get("state") or {}).get("hidden", True) for item in events)


def latest_visibility(events: list[dict]) -> str:
    """Human-readable visibilityState from the newest event."""
    if not events:
        return "unknown"
    hidden = (in_page_order(events)[-1].get("state") or {}).get("hidden")
    if hidden is True:
        return "hidden"
    if hidden is False:
        return "visible"
    return "unknown"


def titlebar_drag_point(frame: dict) -> tuple[float, float]:
    """The free strip between the traffic lights and the first control.

    The rest of a small popup's title bar is its address field, which opens the address panel.
    """
    return frame["x"] + 76, frame["y"] + 14


def capture_popup_state(
    browser: Browser,
    page: str,
    popup_id: int | None,
    started: float,
    shot_path: Path,
) -> dict[str, object]:
    """Takes a screenshot and inspects pixels, window order, and visibilityState for the popup."""
    browser.desktop.screenshot(shot_path)
    windows = browser.windows()
    popup = next((item for item in windows if item["id"] == popup_id), None)
    front_id = windows[0]["id"] if windows else None
    pixels: list[list[int]] = []
    drawn = False
    white = False
    if popup:
        pixels = browser.desktop.pixels(shot_path, sample_points(popup["frame"]))
        drawn = len(pixels) == 2 and is_band(pixels[0]) and is_clip(pixels[1])
        white = bool(pixels) and any(is_blank_white(px) for px in pixels)
    events = browser.site.events(page, since=started)
    return {
        "frame": popup["frame"] if popup else None,
        "front_window_id": front_id,
        "in_front": popup is not None and front_id == popup["id"],
        "pixels": pixels,
        "drawn": drawn,
        "white": white,
        "visibilityState": latest_visibility(events),
    }


def save_shot(source: Path, destination: Path) -> str:
    """Copies a transient screenshot into the evidence directory and returns its relative name."""
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, destination)
    return destination.name


def page_left(browser: Browser, page: str, since: float) -> bool:
    """Whether the page said goodbye or stopped reporting. A hidden page still reports once a second."""
    return bool(browser.site.wait(page, "pagehide", since=since, timeout=4)) \
        or not browser.site.state(page, timeout=1.5)


def page_is_visible(browser: Browser, page: str) -> bool:
    """Whether the page reports that it is visible, with a moment for it to notice a window that came forward."""
    return bool(wait_until(lambda: (browser.site.state(page, timeout=2) or {}).get("hidden") is False, 4))


def close_probe_tab(browser: Browser, opener_id: int, probe_page: str) -> bool:
    """Closes the tab that a probe opened, only when that tab is the one in front, and confirms the result."""
    if not browser.bring_window_forward(opener_id) or not page_is_visible(browser, probe_page):
        return False
    closing = time.monotonic()
    browser.desktop.key("w", "cmd")
    return page_left(browser, probe_page, closing) and opener_problem(browser, opener_id, allow_popup=True) is None


def run_recovery_probes(
    browser: Browser,
    evidence: Evidence,
    case_name: str,
    label: str,
    page: str,
    popup_window: dict,
    opener_window: dict | None,
    started: float,
) -> dict[str, object]:
    """Runs (a) click popup, (b) move popup, (c) switch opener tab in order and records before/after.

    The round has already failed here, so a probe that breaks is recorded and does not replace that result.
    """
    probes: dict[str, object] = {}
    recovered_by: str | None = None
    popup_id = popup_window["id"]
    probe_page = f"opener-probe-{label}"
    screen = browser.desktop.screen()
    screen_w = screen.get("width", 1024)
    screen_h = screen.get("height", 768)

    def run_probe(name: str, action) -> None:
        nonlocal recovered_by
        before_path = evidence.path(case_name, f"{label}-probe-{name}-before.png")
        after_path = evidence.path(case_name, f"{label}-probe-{name}-after.png")
        before_path.parent.mkdir(parents=True, exist_ok=True)
        before = capture_popup_state(browser, page, popup_id, started, before_path)
        action(before.get("frame") or popup_window["frame"])
        time.sleep(PROBE_SETTLE_SECONDS)
        after = capture_popup_state(browser, page, popup_id, started, after_path)
        recovered = bool(after["drawn"] and not after["white"] and after["visibilityState"] == "visible")
        if recovered and recovered_by is None:
            recovered_by = name
        probes[name] = {
            "before": {**before, "screenshot": before_path.name},
            "after": {**after, "screenshot": after_path.name},
            "recovered": recovered,
        }

    def click_popup(frame: dict) -> None:
        browser.desktop.click(center(frame)[0], frame["y"] + frame["height"] * 0.65)

    def move_popup(frame: dict) -> None:
        start = titlebar_drag_point(frame)
        dx = 24 if frame["x"] + frame["width"] + 28 < screen_w else -24
        dy = 12 if frame["y"] + frame["height"] + 20 < screen_h - 60 else -12
        browser.desktop.drag(start, (start[0] + dx, start[1] + dy))

    def switch_opener_tab(_frame: dict) -> None:
        if not opener_window or not browser.bring_window_forward(opener_window["id"]):
            raise BrowserError("The opener window did not come to the front")
        opening = time.monotonic()
        browser.enter_address(f"{browser.site.origin}/titled.html?name={probe_page}", "t")
        if not browser.site.wait(probe_page, "load", since=opening, timeout=10):
            raise BrowserError("The probe tab did not load")
        if not browser.bring_window_forward(popup_id):
            raise BrowserError("The popup did not come back to the front")

    error_text: str | None = None
    try:
        run_probe("click_popup", click_popup)
        run_probe("move_popup", move_popup)
        run_probe("switch_opener_tab", switch_opener_tab)
    except STEP_ERRORS as error:
        error_text = f"{type(error).__name__}: {error}"

    clean = error_text is None
    if opener_window and browser.site.events(probe_page, "load", since=started):
        try:
            clean = close_probe_tab(browser, opener_window["id"], probe_page) and clean
        except STEP_ERRORS as error:
            clean, error_text = False, error_text or f"{type(error).__name__}: {error}"
    return {"recovered_by": recovered_by, "probes": probes, "error": error_text, "clean": clean}


def failure_reasons(result: dict[str, object]) -> list[str]:
    """Every condition that this popup broke. An empty list is the only pass."""
    broken = {
        "did not load": not result["loaded"],
        "window late": result["window_after_load_s"] is None,
        "never visible": not result["ever_visible"],
        "became hidden": bool(result["hidden_events"]),
        "white": bool(result["any_white"]),
        "not drawn": bool(result["any_not_drawn"]),
    }
    return [reason for reason, happened in broken.items() if happened]


def new_window(browser: Browser, existing: set[int]) -> dict | None:
    """The ordinary window on the screen that was not there before the click."""
    return next((item for item in browser.windows() if item["id"] not in existing and item["layer"] == 0), None)


def observe_popup(
    browser: Browser,
    evidence: Evidence,
    case_name: str,
    button: str,
    page: str,
    existing: set[int],
    label: str,
    keep_shots: bool = False,
    save_final_as: str | None = None,
) -> dict[str, object]:
    """Clicks a popup opener button, measures when its window is there, and checks visibility & pixels
    0.5s, 2.0s, and 4.0s after that. Without a window in time they count from the load, for the evidence."""
    opener_windows = [item for item in browser.windows() if item["id"] in existing and item["layer"] == 0]
    opener_window = opener_windows[0] if opener_windows else None
    started = browser.click_page(OPENER_PAGE, button)
    load_event = browser.site.wait(page, "load", since=started, timeout=8)
    load_at = time.monotonic()
    popup_window: dict | None = wait_until(lambda: new_window(browser, existing), WINDOW_LIMIT)
    seen_at = time.monotonic() if popup_window else None
    watched_from = seen_at or load_at

    samples: list[dict[str, object]] = []
    any_white = False
    any_not_drawn = False
    last_shot_temp: Path | None = None
    saved_shots: list[str] = []

    with tempfile.TemporaryDirectory() as tmp_dir:
        tmp = Path(tmp_dir)
        for target_s in SAMPLE_TIMES:
            wait_left = (watched_from + target_s) - time.monotonic()
            if wait_left > 0:
                time.sleep(wait_left)
            popup_window = new_window(browser, existing) or popup_window
            shot_file = tmp / f"{label}-t{target_s:.1f}s.png"
            sample = capture_popup_state(browser, page, popup_window and popup_window["id"], started, shot_file)
            elapsed = round(time.monotonic() - watched_from, 3)
            sample["target_s"] = target_s
            sample["elapsed_s"] = elapsed
            any_white = any_white or bool(sample["white"])
            any_not_drawn = any_not_drawn or not bool(sample["drawn"])
            should_save = (keep_shots or sample["white"] or not sample["drawn"]
                           or sample["visibilityState"] == "hidden")
            if should_save:
                saved_name = save_shot(shot_file, evidence.path(case_name, f"{label}-t{target_s:.1f}s.png"))
                sample["screenshot"] = saved_name
                saved_shots.append(saved_name)
            samples.append(sample)
            last_shot_temp = shot_file

        if save_final_as and last_shot_temp and last_shot_temp.is_file():
            save_shot(last_shot_temp, evidence.path(case_name, save_final_as))

    events = browser.site.events(page, since=started)
    hidden_events = hidden_after_visible(events)
    was_visible = ever_visible(events)
    load_received_at = load_event["received"] if load_event else None
    first_hidden_at_s = (
        round(hidden_events[0]["received"] - load_received_at, 3)
        if (hidden_events and load_received_at is not None)
        else None
    )

    state = browser.site.state(page, timeout=2)
    final_windows = [item for item in browser.windows() if item["id"] not in existing]
    if not popup_window and final_windows:
        popup_window = final_windows[0]
    overlaps = bool(opener_window and popup_window and overlap(opener_window["frame"], popup_window["frame"]))

    result: dict[str, object] = {
        "label": label,
        "page": page,
        "clicked_at": started,
        "loaded": bool(load_event),
        "window_after_click_s": seen_at and round(seen_at - started, 3),
        "window_after_load_s": seen_at and round(seen_at - load_at, 3),
        "load_average": round(os.getloadavg()[0], 1),
        "state": state,
        "windows": final_windows,
        "popup_frame": popup_window and popup_window["frame"],
        "opener_frame": opener_window and opener_window["frame"],
        "overlaps_opener": overlaps,
        "samples": samples,
        "ever_visible": was_visible,
        "hidden_events": len(hidden_events),
        "first_hidden_at_s": first_hidden_at_s,
        "any_white": any_white,
        "any_not_drawn": any_not_drawn,
        "screenshots": saved_shots,
        "recovery": None,
    }
    result["failed_because"] = failure_reasons(result)
    if (hidden_events or not was_visible or any_white or any_not_drawn) and popup_window:
        result["recovery"] = run_recovery_probes(
            browser, evidence, case_name, label, page, popup_window, opener_window, started
        )
    return result


def close_popup(browser: Browser, page: str, existing: set[int]) -> bool:
    """Closes each popup window with Command-W, only while it is in front, and confirms that it left."""
    popups = [item["id"] for item in browser.ordinary_windows() if item["id"] not in existing]
    if not popups:
        return not browser.site.state(page, timeout=1.5)
    closing = time.monotonic()
    closed = [browser.close_window(window_id) for window_id in popups]
    return all(closed) and page_left(browser, page, closing)


def opener_problem(browser: Browser, opener_id: int, allow_popup: bool = False) -> str | None:
    """Why the opener is not ready for a click, or None when only it is open, in front and visible."""
    windows = [item["id"] for item in browser.ordinary_windows()]
    if opener_id not in windows:
        return "the opener window is gone"
    if len(windows) > 1 and not allow_popup:
        return "a window from an earlier round is still open"
    if not browser.bring_window_forward(opener_id):
        return "the opener window did not come to the front"
    if not page_is_visible(browser, OPENER_PAGE):
        return "the opener page is gone or hidden"
    return None


def start_opener(browser: Browser, narrow: bool) -> int:
    """Starts the app with a new profile, opens the opener page, and returns its window."""
    if browser.running() and not browser.quit():
        browser.stop()
    browser.reset_profile()
    browser.launch()
    browser.skip_first_run()
    browser.open(f"/{OPENER_PAGE}.html?name={OPENER_PAGE}", OPENER_PAGE)
    if narrow:
        resize_opener_width(browser, 760)
    window = browser.window()
    if not window:
        raise BrowserError("The opener has no window")
    return window["id"]


def resize_opener_width(browser: Browser, target_width: int) -> None:
    """Drags the opener window's right edge horizontally to target_width (macOS clamps at minSize)."""
    window = browser.window()
    if not window:
        return
    frame = window["frame"]
    start = (frame["x"] + frame["width"] - 2, center(frame)[1])
    target_x = max(200, min(browser.desktop.screen().get("width", 1024) - 2, frame["x"] + target_width))
    browser.desktop.drag(start, (target_x, start[1]))
    time.sleep(0.4)


def run_round(
    browser: Browser, evidence: Evidence, case_name: str, button: str, page: str, opener_id: int, label: str,
    keep_shots: bool,
) -> dict[str, object]:
    """One popup from click to close. Raises when the click never reached the page, as nothing was tested then."""
    result = observe_popup(browser, evidence, case_name, button, page, {opener_id}, label, keep_shots=keep_shots)
    opened = result["loaded"] or result["popup_frame"]
    if not opened and not browser.site.events(OPENER_PAGE, "popup", since=result["clicked_at"]):
        raise BrowserError("The click did not reach the opener page")
    try:
        closed = close_popup(browser, page, {opener_id})
    except STEP_ERRORS as error:
        closed, result["error"] = False, f"{type(error).__name__}: {error}"
    if not closed:
        result["failed_because"].append("did not close")
    result["clean"] = closed and (result["recovery"] or {}).get("clean", True)
    return result


def run_mode(
    browser: Browser,
    evidence: Evidence,
    mode_name: str,
    button: str,
    page: str,
    rounds: int,
    narrow_opener: bool,
) -> dict[str, object]:
    """Runs repeated popup blank/visibility checks for one placement/size mode.

    A round starts only with the opener alone, in front and visible. Otherwise the app starts again first,
    and the summary records why.
    """
    case_name = f"popup blank repeats ({mode_name})"
    results: list[dict[str, object]] = []
    not_run: list[dict[str, object]] = []
    reopened: list[dict[str, object]] = []
    durations: list[float] = []
    opener_id: int | None = None
    problem: str | None = "the mode starts"
    not_run_in_a_row = 0

    for round_number in range(1, rounds + 1):
        label = f"{mode_name}-r{round_number:02}"
        round_started = time.monotonic()
        try:
            browser.desktop.assert_no_modifiers(f"{label} start")
            problem = problem or opener_problem(browser, opener_id)
            if problem:
                reopened.append({"round": round_number, "reason": problem})
                opener_id = start_opener(browser, narrow_opener)
            result = run_round(
                browser, evidence, case_name, button, page, opener_id, label, keep_shots=(round_number == 1)
            )
        except STEP_ERRORS as error:
            with contextlib.suppress(*STEP_ERRORS):
                browser.desktop.screenshot(evidence.path(case_name, f"{label}-not-run.png"))
            problem = f"round {round_number} could not run"
            not_run.append({"round": round_number, "error": f"{type(error).__name__}: {error}"})
            print(f"  [{mode_name}] round {round_number}/{rounds}: NOT RUN ({error})", flush=True)
            not_run_in_a_row += 1
            if not_run_in_a_row == MAX_NOT_RUN_IN_A_ROW:
                break
            continue

        not_run_in_a_row = 0
        problem = None if result["clean"] else f"round {round_number} did not clean up"
        results.append({"round": round_number, **result})
        elapsed = round(time.monotonic() - round_started, 3)
        durations.append(elapsed)
        verdict = "pass" if not result["failed_because"] else (
            f"FAIL ({', '.join(result['failed_because'])}; first hidden={result['first_hidden_at_s']}s, "
            f"recovered_by={(result['recovery'] or {}).get('recovered_by')})")
        print(f"  [{mode_name}] round {round_number}/{rounds}: {verdict} ({elapsed:.1f}s)", flush=True)

    failures = [item for item in results if item["failed_because"]]
    passed = len(results) - len(failures)
    not_run_count = rounds - len(results)

    def broken(reason: str) -> int:
        return sum(reason in item["failed_because"] for item in failures)

    delays = [item["window_after_click_s"] for item in results if item["window_after_click_s"] is not None]
    counts = {
        "passed": passed,
        "failed": len(failures),
        "not_run": not_run_count,
        "rounds": rounds,
        "hidden_rounds": broken("became hidden"),
        "never_visible_rounds": broken("never visible"),
        "white_rounds": broken("white"),
        "not_drawn_rounds": broken("not drawn"),
        "not_loaded_rounds": broken("did not load"),
        "late_window_rounds": broken("window late"),
        "window_after_click_s": {"median": statistics.median(delays), "max": max(delays)} if delays else None,
        "not_closed_rounds": broken("did not close"),
        "overlaps_opener_rounds": sum(bool(item["overlaps_opener"]) for item in results),
        "reopened": len(reopened),
    }
    evidence.check(case_name, f"{mode_name}: all {rounds} rounds ran", not not_run_count, counts)
    stays = f"{mode_name}: popup stays visible and drawn across {rounds} of {rounds} rounds"
    if not_run_count and not failures:
        evidence.not_tested(case_name, stays, counts)
    else:
        evidence.check(case_name, stays, passed == rounds, counts)
    return {
        "mode": mode_name,
        "button": button,
        "page": page,
        **counts,
        "avg_duration_s": round(sum(durations) / len(durations), 3) if durations else 0.0,
        "max_duration_s": max(durations, default=0.0),
        "reopened_details": reopened,
        "not_run_details": not_run,
        "timeline": [{key: item[key] for key in (
            "round", "clicked_at", "window_after_click_s", "window_after_load_s", "load_average",
            "failed_because", "first_hidden_at_s")}
                     for item in results],
        "failures": failures,
    }


def run(browser: Browser, evidence: Evidence) -> None:
    started = time.monotonic()
    modes: dict[str, dict[str, object]] = {}
    for mode_name, button, page, rounds, narrow_opener in MODE_SPECS:
        modes[mode_name] = run_mode(browser, evidence, mode_name, button, page, rounds, narrow_opener)
        # Saved after each mode, so a run that stops early keeps the details of the finished ones.
        evidence.save("popup_blank_repeats", "popup-blank-summary.json", {
            "sample_times_s": list(SAMPLE_TIMES),
            "total_rounds": sum(spec[3] for spec in MODE_SPECS),
            "total_passed": sum(int(item["passed"]) for item in modes.values()),
            "total_duration_s": round(time.monotonic() - started, 3),
            "modes": modes,
        })
