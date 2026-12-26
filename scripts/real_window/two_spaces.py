# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A second Space with a profile of its own, for the cases that go from one to the other.

Until 0.3.6 every new user had the Spaces Personal and Work. Since then setup leaves one, and a case that needs two
asks for them here.
"""

from __future__ import annotations

from collections.abc import Callable
import json

from scenarios.long_sidebar import new_id, replace_session
from steps import Case
from tabs import quit_app


FIRST, SECOND = "Personal", "Work"  # Each is the name of a Space and of its profile.


def add_second(session: dict) -> dict:
    """The session with both Spaces, whether it had the second one or not."""
    if any(space["name"] == SECOND for space in session["spaces"]):
        return session
    profile = {**session["profiles"][0], "id": new_id(), "name": SECOND}
    space = {**session["spaces"][0], "id": new_id(), "profileID": profile["id"], "name": SECOND, "tabs": [],
             "folders": [], "splits": [], "selectedTabID": None}
    return {**session, "profiles": [*session["profiles"], profile], "spaces": [*session["spaces"], space]}


def use_two_spaces(case: Case) -> None:
    """Restarts the app with both Spaces and the first one in front."""
    if case.browser.has_old_setup:
        return
    quit_app(case)
    folder = case.browser.data_directories()[0]
    session = json.loads((folder / "workspace.json").read_text())["windows"][0]["session"]
    replace_session(folder, add_second(session))
    case.browser.launch()


def with_two_spaces(action: Callable[[Case], None]) -> Callable[[Case], None]:
    """Starts the case with a new profile folder that has both Spaces."""
    def start(case: Case) -> None:
        case.browser.start_clean()
        use_two_spaces(case)
        action(case)
    return start
