# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Multiple browser windows: separate tabs, shortcut routing, switching, closing and relaunch (#3974)."""

from __future__ import annotations

import contextlib
import ctypes
import ctypes.util
import os
from pathlib import Path
import signal
import time
from urllib.parse import urlencode

from browser import Browser, BrowserError
from desktop import DesktopError, center, same_frame, wait_until, walk
from evidence import Evidence


TAB_PREFIX = "sidebar-tab-select-"
KEY_CODES = {"f": 3, "grave": 50, "l": 37, "n": 45, "t": 17, "w": 13, "escape": 53}
COLOUR_TOLERANCE = 32
WIN_A_COLOURS = ((28, 152, 112), (24, 128, 156))
WIN_B_COLOURS = ((54, 108, 210), (142, 64, 188))


def press_key(browser: Browser, name: str, modifiers: str = "") -> None:
    browser.desktop.call("key", KEY_CODES[name], modifiers)


def ordinary_windows(browser: Browser) -> list[dict]:
    """Visible regular browser windows, front to back."""
    return [
        item
        for item in browser.windows()
        if item["layer"] == 0 and item["frame"]["width"] > 200 and item["frame"]["height"] > 150
    ]


def front_window_id(browser: Browser) -> int | None:
    wins = ordinary_windows(browser)
    return wins[0]["id"] if wins else None


def near_any_colour(pixel: list[int], expected: tuple[tuple[int, int, int], ...]) -> bool:
    return len(pixel) == 3 and any(
        all(abs(got - want) <= COLOUR_TOLERANCE for got, want in zip(pixel, colour))
        for colour in expected
    )


def ax_windows(browser: Browser) -> list[dict]:
    if not browser.running():
        return []
    tree = browser.desktop.tree(browser.pid)
    return [
        child
        for child in tree.get("children", [])
        if child.get("role") == "AXWindow" and "frame" in child and child["frame"]["width"] > 200
    ]


def tabs_in_ax_window(window_node: dict) -> list[str]:
    rows = [
        node
        for node in walk(window_node)
        if node.get("identifier", "").startswith(TAB_PREFIX) and "frame" in node
    ]
    return [node.get("label", "") for node in sorted(rows, key=lambda node: node["frame"]["y"])]


def find_ax_window_by_tab(browser: Browser, title_fragment: str) -> dict | None:
    for node in ax_windows(browser):
        if any(title_fragment in title for title in tabs_in_ax_window(node)):
            return node
    return None


def window_tab_map(browser: Browser) -> list[dict]:
    """Snapshot of each AXWindow's frame, main flag and sidebar tab titles."""
    return [
        {
            "title": node.get("title", ""),
            "main": node.get("main", False),
            "frame": node.get("frame"),
            "tabs": tabs_in_ax_window(node),
        }
        for node in ax_windows(browser)
    ]


def cg_window_id_for_tab(browser: Browser, title_fragment: str) -> int | None:
    """Matches an AXWindow carrying a tab title to its CGWindowList ID."""
    ax_win = find_ax_window_by_tab(browser, title_fragment)
    if not ax_win or "frame" not in ax_win:
        return None
    wins = ordinary_windows(browser)
    ax_title = ax_win.get("title", "")
    # Prefer matching both title and frame when available.
    if ax_title:
        for win in wins:
            if win.get("title") == ax_title and same_frame(win["frame"], ax_win["frame"], tolerance=6):
                return win["id"]
    # Next, require an unambiguous frame match (no other window sharing the same frame).
    matches = [win for win in wins if same_frame(win["frame"], ax_win["frame"], tolerance=6)]
    if len(matches) == 1:
        return matches[0]["id"]
    # If frames overlap identically, disambiguate using AX main flag (frontmost window is main).
    if matches:
        if ax_win.get("main"):
            return matches[0]["id"]
        if len(matches) >= 2:
            return matches[1]["id"]
    return None


def contains_point(frame: dict, x: float, y: float) -> bool:
    return frame["x"] <= x <= frame["x"] + frame["width"] and frame["y"] <= y <= frame["y"] + frame["height"]


def visible_screen_cg(browser: Browser) -> dict[str, float]:
    """Converts macOS AppKit visibleFrame (bottom-left origin) to CG top-left screen coordinates."""
    screen = browser.desktop.session()["screens"][0]
    full, visible = screen["frame"], screen["visible"]
    top = full["height"] - (visible["y"] + visible["height"])
    bottom = full["height"] - visible["y"]
    return {
        "x": visible["x"],
        "y": top,
        "width": visible["width"],
        "height": max(0.0, bottom - top),
    }


def uncovered_point(target: dict, cover: dict, visible: dict) -> tuple[float, float] | None:
    """Finds a clickable point inside target, strictly within the visible screen above the Dock, and outside cover."""
    margin = 20.0
    left = max(target["x"], visible["x"]) + margin
    right = min(target["x"] + target["width"], visible["x"] + visible["width"]) - margin
    top = max(target["y"] + 80.0, visible["y"] + margin)
    bottom = min(target["y"] + target["height"], visible["y"] + visible["height"] - 12.0) - margin
    if left >= right or top >= bottom:
        return None
    xs = [left, right, (left + right) * 0.5, left + (right - left) * 0.25, left + (right - left) * 0.75]
    ys = [(top + bottom) * 0.5, top + (bottom - top) * 0.25, top + (bottom - top) * 0.75, top, bottom]
    for y in ys:
        for x in xs:
            if not contains_point(cover, x, y):
                return round(x, 1), round(y, 1)
    return None


def drag_mouse(start: tuple[float, float], end: tuple[float, float]) -> None:
    """Smooth left-button drag via HID CGEvents with modifier flags explicitly cleared."""
    lib = ctypes.CDLL(ctypes.util.find_library("ApplicationServices"))

    class CGPoint(ctypes.Structure):
        _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]

    lib.CGEventCreateMouseEvent.restype = ctypes.c_void_p
    lib.CGEventCreateMouseEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint32, CGPoint, ctypes.c_uint32]
    lib.CGEventSetFlags.argtypes = [ctypes.c_void_p, ctypes.c_uint64]
    lib.CGEventPost.argtypes = [ctypes.c_uint32, ctypes.c_void_p]
    lib.CFRelease.argtypes = [ctypes.c_void_p]

    def post(event_type: int, x: float, y: float) -> None:
        ev = lib.CGEventCreateMouseEvent(None, event_type, CGPoint(x, y), 0)
        if ev:
            lib.CGEventSetFlags(ev, 0)
            lib.CGEventPost(0, ev)
            lib.CFRelease(ev)

    # 5 = kCGEventMouseMoved, 1 = kCGEventLeftMouseDown, 6 = kCGEventLeftMouseDragged, 2 = kCGEventLeftMouseUp
    post(5, start[0], start[1])
    time.sleep(0.08)
    post(1, start[0], start[1])
    last = start
    try:
        time.sleep(0.08)
        for step in range(1, 13):
            frac = step / 12.0
            last = (start[0] + (end[0] - start[0]) * frac, start[1] + (end[1] - start[1]) * frac)
            post(6, last[0], last[1])
            time.sleep(0.02)
    finally:
        post(2, last[0], last[1])
    time.sleep(0.3)


def offset_front_window(browser: Browser, target_id: int, dx: float = 140.0, dy: float = 0.0) -> bool:
    """Drags the front window's empty titlebar area horizontally so overlapping windows expose clickable regions."""
    before = next((w["frame"] for w in ordinary_windows(browser) if w["id"] == target_id), None)
    if not before:
        return False
    # Empty titlebar pockets verified in AX tree: x=220..260 (between Reload and address pill) and x=815 (before Dev Mode).
    for offset_x, offset_y in ((235.0, 16.0), (815.0, 16.0)):
        start = (before["x"] + offset_x, before["y"] + offset_y)
        drag_mouse(start, (start[0] + dx, start[1] + dy))
        after = next((w["frame"] for w in ordinary_windows(browser) if w["id"] == target_id), None)
        if after and not same_frame(before, after, tolerance=6):
            return True
    return False


def address_field_opens_in_window(browser: Browser, tab_fragment: str) -> tuple[bool, dict]:
    """Verifies Command-L opens the address field strictly inside the targeted window's AX subtree."""
    press_key(browser, "l", "cmd")
    opened_global = bool(wait_until(lambda: browser.element("command-search"), 4))
    in_target = False
    in_other = False
    if opened_global:
        for win_node in ax_windows(browser):
            has_search = any(n.get("identifier") == "command-search" for n in walk(win_node))
            if not has_search:
                continue
            tabs = tabs_in_ax_window(win_node)
            if any(tab_fragment in title for title in tabs):
                in_target = True
            else:
                in_other = True
        press_key(browser, "escape")
        wait_until(lambda: not browser.element("command-search"), 4)
    return in_target and not in_other, {
        "opened_global": opened_global,
        "in_target": in_target,
        "in_other": in_other,
    }


class MultiWindowCase:
    def __init__(self, browser: Browser, evidence: Evidence, name: str):
        self.browser, self.evidence, self.name = browser, evidence, name
        self.desktop, self.site = browser.desktop, browser.site
        self.shots = 0

    def check(self, name: str, passed: object, detail: object = "") -> bool:
        return self.evidence.check(self.name, name, bool(passed), detail)

    def shoot(self, label: str) -> Path:
        self.shots += 1
        path = self.evidence.path(self.name, f"{self.shots:02}-{label}.png")
        self.desktop.screenshot(path)
        return path

    def look(self, label: str) -> Path:
        path = self.shoot(label)
        self.evidence.save(self.name, f"{path.stem}-windows.json", ordinary_windows(self.browser))
        self.evidence.save(self.name, f"{path.stem}-ax-windows.json", window_tab_map(self.browser))
        return path

    def open_tab(self, page: str, title: str, colour: str, marker: str, shortcut: str = "t") -> None:
        query = urlencode({"name": page, "title": title, "colour": colour, "marker": marker})
        started = time.monotonic()
        self.browser.enter_address(f"{self.site.origin}/window-tab.html?{query}", shortcut=shortcut)
        if not self.site.wait(page, "load", since=started, timeout=20):
            raise BrowserError(f"{page} did not load")
        time.sleep(0.8)

    def click_in_front_window(self, page: str, element_id: str) -> float:
        front = next(iter(ordinary_windows(self.browser)), None)
        if not front:
            raise BrowserError("No front browser window")
        frame = front["frame"]
        origin = self.browser.origin(page, center(frame))
        if not origin:
            origin = self.browser.origin(page, (frame["x"] + frame["width"] - 60, center(frame)[1]))
        state = self.site.state(page)
        if not origin or not state or element_id not in state["boxes"]:
            raise BrowserError(f"{page} does not expose {element_id} in front window")
        local = state["boxes"][element_id]
        started = time.monotonic()
        self.desktop.click(origin[0] + local["x"] + local["width"] / 2, origin[1] + local["y"] + local["height"] / 2)
        return started


def has_both_disjoint_windows(browser: Browser) -> tuple[bool, list[dict]]:
    """Checks that two distinct AXWindows hold Window A's tabs and Window B's tabs separately."""
    snapshots = window_tab_map(browser)
    win_a = [
        w for w in snapshots
        if any("WinA Tab1" in t for t in w["tabs"])
        and any("WinA Tab2" in t for t in w["tabs"])
        and not any("WinB" in t for t in w["tabs"])
    ]
    win_b = [
        w for w in snapshots
        if any("WinB Tab1" in t for t in w["tabs"])
        and any("WinB Tab2" in t for t in w["tabs"])
        and not any("WinA" in t for t in w["tabs"])
    ]
    return len(win_a) == 1 and len(win_b) == 1 and win_a[0] is not win_b[0], snapshots


def create_two_windows(case: MultiWindowCase) -> dict[str, int]:
    initial = ordinary_windows(case.browser)
    case.check("control: only one regular browser window exists before Command-N", len(initial) == 1, len(initial))

    case.open_tab("a1", "WinA Tab1", "28,152,112", "albatross")
    case.open_tab("a2", "WinA Tab2", "24,128,156", "anchovy")
    case.look("window-a")
    win_a_id = ordinary_windows(case.browser)[0]["id"]

    # Open Window B with Command-N.
    press_key(case.browser, "n", "cmd")
    opened = wait_until(lambda: len(ordinary_windows(case.browser)) == 2, 10)
    time.sleep(1.0)
    if not opened:
        raise BrowserError(f"Command-N did not open a second window: {ordinary_windows(case.browser)}")
    wins = ordinary_windows(case.browser)
    win_b_id = next(item["id"] for item in wins if item["id"] != win_a_id)

    case.open_tab("b1", "WinB Tab1", "54,108,210", "barracuda")
    case.open_tab("b2", "WinB Tab2", "142,64,188", "bergamot")
    # Ensure Window B is offset from Window A if macOS placed them at identical coordinates.
    wins_now = {w["id"]: w for w in ordinary_windows(case.browser)}
    if win_a_id in wins_now and win_b_id in wins_now and same_frame(
        wins_now[win_a_id]["frame"], wins_now[win_b_id]["frame"], tolerance=6
    ):
        offset_front_window(case.browser, win_b_id)
    case.look("two-windows")

    wins_list = ordinary_windows(case.browser)
    distinct_ids = len(wins_list) == 2 and len({w["id"] for w in wins_list}) == 2
    disjoint, snapshots = has_both_disjoint_windows(case.browser)
    case.check("two regular browser windows exist with distinct window IDs", distinct_ids, [w["id"] for w in wins_list])
    case.check("Window B is in front after Command-N", front_window_id(case.browser) == win_b_id, [w["id"] for w in wins_list])
    case.check("each window has its own separate AX subtree and tab set", disjoint, snapshots)
    return {"a": win_a_id, "b": win_b_id}


def check_shortcut_routing(case: MultiWindowCase, ids: dict[str, int]) -> None:
    case.shoot("before")
    a_before = tabs_in_ax_window(find_ax_window_by_tab(case.browser, "WinA Tab1") or {})
    b_before = tabs_in_ax_window(find_ax_window_by_tab(case.browser, "WinB Tab1") or {})

    # Typing reaches B2 only, never A2.
    case.click_in_front_window("b2", "typing-box")
    time.sleep(0.3)
    typed_at = time.monotonic()
    case.desktop.type("only-in-b")
    b_typed = wait_until(
        lambda: next(
            (ev for ev in reversed(case.site.events("b2", "typed", since=typed_at))
             if ev["data"].get("value") == "only-in-b"),
            None,
        ),
        5,
    )
    a_leaked = case.site.events("a2", "typed", since=typed_at) or case.site.events("a2", "keydown", since=typed_at)
    case.check("typing reaches the key window B", bool(b_typed), b_typed and b_typed["data"])
    case.check("typing does not leak into background window A", not a_leaked, a_leaked)

    # Command-T opens a new tab strictly in Window B.
    case.open_tab("b3", "WinB Extra", "190,82,110", "bison", shortcut="t")
    a_after_t = tabs_in_ax_window(find_ax_window_by_tab(case.browser, "WinA Tab1") or {})
    b_after_t = tabs_in_ax_window(find_ax_window_by_tab(case.browser, "WinB Tab1") or {})
    case.look("after-cmd-t-in-b")
    case.check(
        "Command-T adds a tab strictly to key window B",
        len(b_after_t) == len(b_before) + 1 and a_after_t == a_before,
        {"a_before": a_before, "a_after": a_after_t, "b_before": b_before, "b_after": b_after_t},
    )

    # Command-W closes the tab strictly in Window B.
    press_key(case.browser, "w", "cmd")
    wait_until(
        lambda: len(tabs_in_ax_window(find_ax_window_by_tab(case.browser, "WinB Tab1") or {})) == len(b_before),
        6,
    )
    time.sleep(0.6)
    a_after_w = tabs_in_ax_window(find_ax_window_by_tab(case.browser, "WinA Tab1") or {})
    b_after_w = tabs_in_ax_window(find_ax_window_by_tab(case.browser, "WinB Tab1") or {})
    case.check(
        "Command-W closes a tab strictly in key window B",
        b_after_w == b_before and a_after_w == a_before,
        {"a_after_w": a_after_w, "b_after_w": b_after_w},
    )

    # Command-F opens Find in Page inside Window B's AX subtree only, not Window A's.
    case.click_in_front_window("b2", "heading")
    time.sleep(0.3)
    press_key(case.browser, "f", "cmd")
    time.sleep(1.0)
    case.desktop.type("bergamot")
    time.sleep(1.2)
    case.look("after-cmd-f-in-b")

    ax_a = find_ax_window_by_tab(case.browser, "WinA Tab1") or {}
    ax_b = find_ax_window_by_tab(case.browser, "WinB Tab1") or {}
    find_in_b = next(
        (n for n in walk(ax_b) if n.get("role") == "AXTextField" and n.get("label") == "Find in page"),
        None,
    )
    find_in_a = next(
        (n for n in walk(ax_a) if n.get("role") == "AXTextField" and n.get("label") == "Find in page"),
        None,
    )
    match_in_b = any(n.get("value") == "1 of 1" or n.get("title") == "1 of 1" or n.get("label") == "1 of 1" for n in walk(ax_b))
    case.check(
        "Command-F opens the find bar strictly in key window B",
        bool(find_in_b) and not find_in_a,
        {"find_in_b": find_in_b and find_in_b.get("value"), "find_in_a": bool(find_in_a)},
    )
    case.check(
        "Command-F finds text inside key window B",
        bool(find_in_b and find_in_b.get("value") == "bergamot" and match_in_b),
        {"find_value": find_in_b and find_in_b.get("value"), "match_in_b": match_in_b},
    )
    press_key(case.browser, "escape")
    time.sleep(0.5)
    case.check("Window B remains frontmost after shortcuts", front_window_id(case.browser) == ids["b"])


def check_window_switching(case: MultiWindowCase, ids: dict[str, int]) -> None:
    # 1. Switch from Window B to Window A using Command-Backtick.
    case.shoot("before-backtick")
    press_key(case.browser, "grave", "cmd")
    switched_a = wait_until(lambda: front_window_id(case.browser) == ids["a"], 6)
    time.sleep(0.6)
    case.look("after-cmd-backtick")
    case.check(
        "Command-Backtick switches focus to Window A",
        bool(switched_a),
        [w["id"] for w in ordinary_windows(case.browser)],
    )

    # Confirm Command-T and Command-W now route to Window A, not Window B.
    a_before = tabs_in_ax_window(find_ax_window_by_tab(case.browser, "WinA Tab1") or {})
    b_before = tabs_in_ax_window(find_ax_window_by_tab(case.browser, "WinB Tab1") or {})
    case.open_tab("a3", "WinA Extra", "80,170,90", "avocado", shortcut="t")
    a_after_t = tabs_in_ax_window(find_ax_window_by_tab(case.browser, "WinA Tab1") or {})
    b_after_t = tabs_in_ax_window(find_ax_window_by_tab(case.browser, "WinB Tab1") or {})
    case.check(
        "after Command-Backtick, Command-T adds a tab strictly to Window A",
        len(a_after_t) == len(a_before) + 1 and b_after_t == b_before,
        {"a_before": a_before, "a_after": a_after_t, "b_after": b_after_t},
    )
    press_key(case.browser, "w", "cmd")
    wait_until(
        lambda: len(tabs_in_ax_window(find_ax_window_by_tab(case.browser, "WinA Tab1") or {})) == len(a_before),
        6,
    )
    time.sleep(0.5)

    # 2. Switch between windows via real mouse clicks on uncovered window regions above the Dock.
    visible = visible_screen_cg(case.browser)
    wins = {w["id"]: w for w in ordinary_windows(case.browser)}
    if ids["a"] not in wins or ids["b"] not in wins:
        raise BrowserError(f"Expected both windows before mouse switch: {list(wins)}")
    frame_a, frame_b = wins[ids["a"]]["frame"], wins[ids["b"]]["frame"]
    point_b = uncovered_point(frame_b, frame_a, visible)
    if not point_b:
        # Drag Window A left so Window B's right side is exposed within the visible screen above the Dock.
        moved = offset_front_window(case.browser, ids["a"], dx=-140.0, dy=0.0)
        wins = {w["id"]: w for w in ordinary_windows(case.browser)}
        frame_a, frame_b = wins[ids["a"]]["frame"], wins[ids["b"]]["frame"]
        point_b = uncovered_point(frame_b, frame_a, visible)
        case.check("overlapping front window can be repositioned to expose Window B", moved and bool(point_b),
                   {"a": frame_a, "b": frame_b, "visible": visible})

    if point_b:
        case.desktop.click(*point_b)
        clicked_b = wait_until(lambda: front_window_id(case.browser) == ids["b"], 6)
        time.sleep(0.5)
        case.look("after-mouse-click-b")
        case.check(
            "a real mouse click on Window B brings Window B to front",
            bool(clicked_b),
            {"clicked_at": point_b, "order": [w["id"] for w in ordinary_windows(case.browser)]},
        )
        point_a = uncovered_point(frame_a, frame_b, visible)
        if point_a:
            case.desktop.click(*point_a)
            clicked_a = wait_until(lambda: front_window_id(case.browser) == ids["a"], 6)
            time.sleep(0.5)
            case.look("after-mouse-click-a")
            case.check(
                "a real mouse click on Window A brings Window A back to front",
                bool(clicked_a),
                {"clicked_at": point_a, "order": [w["id"] for w in ordinary_windows(case.browser)]},
            )
            focused_in_a, focus_detail = address_field_opens_in_window(case.browser, "WinA Tab1")
            case.check(
                "after clicking Window A, keyboard focus is in Window A",
                focused_in_a and front_window_id(case.browser) == ids["a"],
                {**focus_detail, "front": front_window_id(case.browser), "expected": ids["a"]},
            )
        else:
            case.check("an uncovered region of Window A is clickable", False, {"a": frame_a, "b": frame_b, "visible": visible})
    else:
        case.check("an uncovered region of Window B is clickable", False, {"a": frame_a, "b": frame_b, "visible": visible})


def verify_restored_window_renders(case: MultiWindowCase, prefix: str) -> None:
    """Brings each restored window to front and polls until its restored tab renders."""
    seen: dict[str, tuple[bool, list[int]]] = {}
    for step in range(2):
        front = next(iter(ordinary_windows(case.browser)), None)
        if not front:
            break
        frame = front["frame"]
        point = (frame["x"] + frame["width"] - 90, center(frame)[1])
        ax_main = next((w for w in window_tab_map(case.browser) if w.get("main")), None)
        tabs = ax_main["tabs"] if ax_main else []
        if any("WinA" in t for t in tabs):
            label, expected = "A", WIN_A_COLOURS
        elif any("WinB" in t for t in tabs):
            label, expected = "B", WIN_B_COLOURS
        else:
            label, expected = None, ()

        pixel: list[int] = []
        matched = False
        deadline = time.monotonic() + 8.0
        probe = case.evidence.path(case.name, f"_probe-{prefix}-{step + 1}.png")
        while True:
            case.desktop.screenshot(probe)
            pixel = case.desktop.pixels(probe, [point])[0]
            matched = bool(expected) and near_any_colour(pixel, expected)
            if matched or time.monotonic() >= deadline:
                break
            time.sleep(0.5)
        probe.unlink(missing_ok=True)
        case.shoot(f"{prefix}-window-{step + 1}")
        if label:
            seen[label] = (matched, pixel)
        if step == 0:
            press_key(case.browser, "grave", "cmd")
            time.sleep(1.0)
    case.check(
        f"{prefix}: restored Window A renders its tab colour",
        bool(seen.get("A") and seen["A"][0]),
        seen,
    )
    case.check(
        f"{prefix}: restored Window B renders its tab colour",
        bool(seen.get("B") and seen["B"][0]),
        seen,
    )


def check_relaunch_restores_both(case: MultiWindowCase) -> None:
    # Flush session state before Command-Q.
    time.sleep(3.0)
    old_pid = case.browser.pid
    case.shoot("before-quit")
    quit_ok = case.browser.quit()
    if not quit_ok:
        case.browser.stop()
    case.shoot("after-quit")
    case.check("Command-Q quits cleanly with two windows open", quit_ok and not case.browser.running(), old_pid)

    case.browser.launch()
    wait_until(lambda: len(ordinary_windows(case.browser)) >= 2, 15)
    time.sleep(3.0)
    case.look("after-quit-relaunch")
    wins_after_quit = ordinary_windows(case.browser)
    disjoint_quit, snap_quit = has_both_disjoint_windows(case.browser)
    case.check(
        "Command-Q relaunch restores two regular windows",
        len(wins_after_quit) == 2 and case.browser.pid != old_pid,
        {"windows": [w["id"] for w in wins_after_quit], "old_pid": old_pid, "new_pid": case.browser.pid},
    )
    case.check(
        "Command-Q relaunch shows no Restore Session offer",
        not case.browser.element("Restore Session"),
    )
    case.check("Command-Q relaunch preserves separate tab sets in Window A and Window B", disjoint_quit, snap_quit)
    verify_restored_window_renders(case, "Command-Q")

    # Flush session state before SIGKILL.
    time.sleep(3.0)
    pid_before_kill = case.browser.pid
    case.shoot("before-kill")
    with contextlib.suppress(ProcessLookupError):
        os.kill(pid_before_kill, signal.SIGKILL)
    killed = wait_until(lambda: not case.browser.running(), 20)
    case.shoot("after-kill")
    case.check("SIGKILL ends the process with two windows open", bool(killed), pid_before_kill)

    case.browser.launch()
    wait_until(lambda: len(ordinary_windows(case.browser)) >= 2, 15)
    time.sleep(3.5)
    case.look("after-kill-relaunch")
    wins_after_kill = ordinary_windows(case.browser)
    disjoint_kill, snap_kill = has_both_disjoint_windows(case.browser)
    case.check(
        "SIGKILL relaunch restores two regular windows",
        len(wins_after_kill) == 2 and case.browser.pid != pid_before_kill,
        {"windows": [w["id"] for w in wins_after_kill], "old_pid": pid_before_kill, "new_pid": case.browser.pid},
    )
    case.check("SIGKILL relaunch preserves separate tab sets in Window A and Window B", disjoint_kill, snap_kill)
    verify_restored_window_renders(case, "SIGKILL")


def check_close_one_preserves_other(case: MultiWindowCase) -> None:
    # Make sure Window B is frontmost before closing it with Command-Shift-W.
    win_b_id = cg_window_id_for_tab(case.browser, "WinB Tab1")
    if not win_b_id:
        raise BrowserError("Window B not found before close test")
    if front_window_id(case.browser) != win_b_id:
        press_key(case.browser, "grave", "cmd")
        wait_until(lambda: front_window_id(case.browser) == win_b_id, 6)
        time.sleep(0.5)
    if front_window_id(case.browser) != win_b_id:
        raise BrowserError(f"Could not bring Window B ({win_b_id}) to front; front is {front_window_id(case.browser)}")
    case.look("before-close-b")

    press_key(case.browser, "w", "cmd+shift")
    one_left = wait_until(lambda: len(ordinary_windows(case.browser)) == 1, 8)
    time.sleep(1.0)
    case.look("after-close-b")

    remaining = window_tab_map(case.browser)
    tabs_left = remaining[0]["tabs"] if remaining else []
    case.check("Command-Shift-W closes Window B and leaves exactly one window", bool(one_left), len(ordinary_windows(case.browser)))
    case.check(
        "Window A retains its tabs and none of Window B's tabs",
        any("WinA Tab1" in t for t in tabs_left)
        and any("WinA Tab2" in t for t in tabs_left)
        and not any("WinB" in t for t in tabs_left),
        tabs_left,
    )
    case.check(
        "Window A receives keyboard shortcuts without clicking after Window B closes",
        case.browser.address_field_opens(),
    )

    # Open one more tab in Window A via Command-T without clicking to verify full key-window focus.
    before_count = len(tabs_left)
    case.open_tab("a-after-close", "WinA After Close", "40,140,180", "almond", shortcut="t")
    after_tabs = tabs_in_ax_window(find_ax_window_by_tab(case.browser, "WinA Tab1") or {})
    case.shoot("after-new-tab-in-a")
    case.check(
        "Command-T opens a new tab in Window A after Window B closes",
        len(after_tabs) == before_count + 1 and any("WinA After Close" in t for t in after_tabs),
        after_tabs,
    )


def run(browser: Browser, evidence: Evidence) -> None:
    ids: dict[str, int] = {}
    steps = (
        ("two browser windows with separate tabs", lambda case: ids.update(create_two_windows(case))),
        ("shortcuts and typing route strictly to the key window", lambda case: check_shortcut_routing(case, ids)),
        ("switching windows with Command-Backtick and mouse click", lambda case: check_window_switching(case, ids)),
        ("relaunch restores both windows", check_relaunch_restores_both),
        ("closing one window preserves and focuses the other", check_close_one_preserves_other),
    )
    for name, action in steps:
        case = MultiWindowCase(browser, evidence, name)
        try:
            action(case)
        except (BrowserError, DesktopError) as error:
            case.look("stopped")
            case.check("the case runs to its end", False, str(error))
            if not browser.running():
                browser.launch()
        with browser.site.changed:
            saved_events = [item for item in browser.site.reports if item["event"] != "mousemove"]
            browser.site.reports.clear()
        evidence.save(name, "page-events.json", saved_events)
