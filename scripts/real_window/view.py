# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the app shows at one moment: its windows, its controls and the test pages that are visible."""

from __future__ import annotations

from collections.abc import Iterator
from dataclasses import dataclass
import time

from browser import TEXT_ATTRIBUTES, Browser
from desktop import walk


TAB = "sidebar-tab-select-"
# A page in view reports every 250 ms; one behind it at least once a second.
REPORT_AGE = 1.6


def controls(node: dict) -> Iterator[dict]:
    """The app's own controls: no menus of the menu bar and nothing inside a web page."""
    if node.get("role") in ("AXMenuBar", "AXWebArea"):
        return
    yield node
    for child in node.get("children", []):
        yield from controls(child)


def texts(node: dict) -> list[str]:
    return [node[key] for key in TEXT_ATTRIBUTES if node.get(key)]


def page_states(browser: Browser) -> dict[str, dict]:
    """The newest state of each test page that still reports, by page name."""
    oldest, found = time.time() - REPORT_AGE, {}
    with browser.site.changed:
        for item in reversed(browser.site.reports):
            if item["received"] < oldest:
                break
            found.setdefault(item["page"], item["state"])
    return found


@dataclass
class View:
    running: bool
    windows: list[dict]
    nodes: list[dict]
    pages: dict[str, dict]
    tree: dict

    @classmethod
    def of(cls, browser: Browser) -> View:
        running = bool(browser.running())
        tree = browser.desktop.tree(browser.pid) if running else {}
        # Panels, shadows and hover effects are not windows that a person would count.
        windows = [item for item in browser.windows() if item["layer"] == 0 and item["frame"]["width"] > 200
                   and item["frame"]["height"] > 150] if running else []
        return cls(running, windows, list(controls(tree)), page_states(browser), tree)

    def shows(self, text: str) -> bool:
        return any(text in texts(node) for node in self.nodes)

    def node(self, text: str) -> dict | None:
        return next((node for node in self.nodes if text in texts(node) and "frame" in node), None)

    def contains(self, part: str) -> str | None:
        """The first text that has this part."""
        return next((text for node in self.nodes for text in texts(node) if part in text), None)

    def address_field(self) -> str | None:
        """What the open address field holds, or None while it is closed."""
        node = next((item for item in self.nodes if item.get("identifier") == "command-search"), None)
        return node and node.get("value", "")

    def titled(self, title: str) -> int:
        return sum(item["title"] == title for item in self.windows)

    def sheets(self, text: str | None = None) -> int:
        """Open sheets, or only those that show this text."""
        return sum(node.get("role") == "AXSheet" and (text is None or any(text in texts(item) for item in walk(node)))
                   for node in self.nodes)

    @property
    def tabs(self) -> list[str]:
        """Tab titles in the order of the sidebar."""
        rows = [node for node in self.nodes if node.get("identifier", "").startswith(TAB) and "frame" in node]
        return [node.get("label", "") for node in sorted(rows, key=lambda node: node["frame"]["y"])]

    @property
    def visible(self) -> list[str]:
        """The test pages that are on screen."""
        return sorted(name for name, state in self.pages.items() if not state["hidden"])

    def words(self) -> set[str]:
        return {text for node in self.nodes for text in texts(node)}


def changes(before: View, after: View) -> dict:
    """What a person would see change. Kept with each result, so a failure explains itself."""
    frames = [[[item["title"], *item["frame"].values()] for item in view.windows] for view in (before, after)]
    return {
        "appeared": sorted(after.words() - before.words())[:40],
        "gone": sorted(before.words() - after.words())[:40],
        "windows": frames if frames[0] != frames[1] else "unchanged",
        "visible pages": [before.visible, after.visible],
    }
