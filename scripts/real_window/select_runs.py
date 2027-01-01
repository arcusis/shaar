#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Choose the scenarios and builds of a real-window workflow run.

A manual run names them. A pull request that only adds or changes scenario files runs those
scenarios; any other change to the harness runs all of them.

The candidate is chosen here too. Every job installs it by itself, and production can get a newer one meanwhile.
"""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import subprocess

from install_build import candidate_metadata, candidate_run
from toolchain import engine_number, engine_tag


ROOT = Path(__file__).resolve().parents[2]
BUILDS = ROOT / "Tests/RealWindowTests/builds.json"
ENGINE_PIN = ROOT / "ThirdParty/ChromiumEngine/pin.json"
APP_SOURCES = "Sources/"
HARNESS = (".github/workflows/real-window.yml", "scripts/real_window/", "Tests/RealWindowTests/")
SCENARIO = re.compile(r"scripts/real_window/scenarios/(\w+)\.py")
PAGE = "Tests/RealWindowTests/pages/"
UNIT_TEST = re.compile(r"Tests/RealWindowTests/test_\w+\.py")  # No window test uses these.
DEFAULT_RUNNER = "macos-26"
ALLOWED_RUNNERS = ("macos-26", "xcode-27")

# A long scenario is cut into files. The others take their cases from the first, so a change there runs them all.
SPLIT = {
    "fullscreen_rounds": ("fullscreen_rounds_more",),
    "own_fullscreen_window": ("own_window_departures", "own_window_rounds"),
    "webkit_engine_change": ("webkit_engine_change_more",),
    "webkit_pages": ("webkit_page_media",),
}

# Fixed shards keep each macOS job well inside its time limit and isolate side effects:
# notifications runs before permissions (so Notification Center starts before permission tests),
# screen_sharing runs last in prompts (tccd restart), pdf_viewer runs before printing (so the
# one-time local-network prompt #3997 is observed in pdf_viewer), and updates isolates bundle swaps.
SHARDS: tuple[tuple[str, tuple[str, ...]], ...] = (
    ("core", ("fullscreen", "fullscreen_trace", "launch", "windows", "public_sites")),
    ("prompts", ("dialogs", "payments", "notifications", "permissions", "screen_sharing")),
    ("notifications_refused", ("notifications_refused",)),
    ("notifications_late", ("notifications_late",)),
    ("state", ("session", "profiles", "private_windows", "settings_profiles_strip")),
    ("stored_data", ("extensions", "clear_history", "clear_site_data", "long_history", "history_import")),
    ("updates", ("update", "upgrade_retention")),
    ("update_window", ("update_window",)),
    ("large_upgrade", ("large_upgrade",)),
    ("arc_import", ("arc_import", "chrome_import", "firefox_and_edge_import")),
    ("history_page", ("history_page",)),
    ("files", ("upload", "finder_drops", "downloads", "sidebar_order")),
    ("documents", ("pdf_viewer", "printing", "save_and_open", "certificate_and_media")),
    ("opening", ("finder_open_with", "open_from_other_apps")),
    ("windows", ("file_tab_relaunch", "signin_popups", "multiple_windows", "links_and_mini_windows",
                 "move_between_windows")),
    ("close_window_question", ("close_window_question",)),
    ("close_window_time", ("close_window_time",)),
    ("tabs", ("launch_shortcuts", "tab_order", "hidden_pages", "sidebar_drops", "tab_names")),
    ("long_sidebar", ("long_sidebar",)),
    ("spaces_overview", ("spaces_overview",)),
    ("panels", ("command_panel_clicks",)),
    ("panel_input", ("panel_typing", "panel_return", "site_controls_low_screen", "share_panel", "floating_find_mouse", "find_history_state", "localhost_error_pill")),
    ("keyboard", ("popup_keyboard", "location_answers", "page_keyboard", "early_keys")),
    ("secure_input_isolation", ("secure_input_isolation",)),
    ("native_file_tabs", ("native_file_tabs",)),
    ("temporary_pages", ("temporary_pages",)),
    ("dev_mode", ("dev_mode_popover",)),
    ("setup", ("setup_clicks", "install_notice", "start_inherited", "ai_agents")),
    ("menu_icons", ("menu_icons",)),
    ("calls", ("call_with_sharing",)),
    ("file_viewer_pane", ("file_viewer_pane",)),
    ("private_commands", ("private_settings", "private_output", "private_sidebar", "private_site_data")),
    ("engine", ("page_menu", "page_source", "bluetooth_question", "passkey_window", "new_window_links",
                "local_program")),
    ("agent_50_tabs_bench", ("agent_50_tabs_bench",)),
    ("page_requests", ("tab_comes_forward", "certificate_choice", "space_questions")),
    ("extensions_settings_pictures", ("extensions_settings_pictures",)),
    ("muted_tabs", ("muted_tabs",)),
    ("password_secure_input", ("password_secure_input",)),
    ("tab_sound_ducking", ("tab_sound_ducking",)),
    ("inspector_selected", ("inspector_selected",)),
    ("agents", ("agent_pages", "agent_tabs")),
    ("agent_tools", ("agent_start", "agent_organize", "agent_page_tools")),
    ("agent_focus_isolation", ("agent_focus_isolation",)),
    ("speed_abc", ("speed_abc",)),
    ("floating_video", ("pip_return_cases", "floating_video_cases")),
    ("departures", ("departures",)),
    ("fullscreen_rounds", ("fullscreen_rounds",)),
    ("fullscreen_rounds_more", ("fullscreen_rounds_more",)),
    ("own_fullscreen_window", ("own_fullscreen_window",)),
    ("own_window_departures", ("own_window_departures",)),
    ("own_window_rounds", ("own_window_rounds",)),
    ("space_that_closes", ("space_that_closes",)),
    ("video_space_order", ("video_space_order",)),
    ("loop_restart", ("jumping_clip", "loop_restart")),
    ("intermittent", ("intermittent_rounds",)),
    ("popup_blank_repeats", ("popup_blank_repeats",)),
    ("signin_popup_rounds", ("signin_popup_rounds",)),
    ("webkit_change", ("webkit_failed_pages", "webkit_engine_change")),
    ("webkit_change_more", ("webkit_engine_change_more",)),
    ("webkit_pages", ("webkit_pages",)),
    ("webkit_page_media", ("webkit_page_media",)),
    ("webkit_video", ("webkit_protected_video", "webkit_public_sites", "webkit_public_music")),
    ("panel_click_rounds", ("panel_click_rounds",)),
    ("many_tabs", ("many_tabs",)),
    ("profile_start", ("profile_start",)),
    ("drag_rounds", ("drag_rounds",)),
    ("early_keys_rounds", ("early_keys_rounds",)),
    ("window_endings", ("window_endings",)),
    ("window_reopening", ("window_reopening",)),
    ("last_window_tabs", ("last_window_tabs",)),
    ("pane_sizes", ("pane_sizes",)),
    ("signed_update", ("signed_update",)),
    ("public_update", ("public_update",)),
    ("website_pictures", ("website_pictures",)),
    ("devtools_network_rules", ("devtools_network_rules",)),
    ("devtools_sources_folders", ("devtools_sources_folders",)),
    ("engine84_features", ("engine84_features",)),
    ("hebrew_menus", ("hebrew_menus",)),
    ("notifications_60s_proof", ("notifications_60s_proof",)),
    ("agent_reopen_and_popup", ("agent_reopen_and_popup",)),
    ("floating_video_controls", ("floating_video_controls",)),
    ("meeting_cookie_scope", ("meeting_cookie_scope",)),
)

# About how many minutes the slower build of a shard takes, from full runs in December 2026. GitHub runs 50 macOS
# jobs of an account at once and mostly starts the jobs of a matrix in their order, so the longest come first.
# A shard that is missing here comes last. The values need not be exact.
MINUTES = {
    "webkit_change": 19, "webkit_change_more": 19, "stored_data": 27, "prompts": 27, "fullscreen_rounds": 26, "space_that_closes": 24,
    "tabs": 23, "close_window_time": 23, "engine": 22, "agents": 22, "panels": 22, "core": 21, "agent_tools": 21,
    "webkit_pages": 21, "many_tabs": 21, "fullscreen_rounds_more": 20, "departures": 20,
    "close_window_question": 20, "popup_blank_repeats": 20, "state": 19, "private_commands": 19,
    "own_window_rounds": 19, "own_fullscreen_window": 18, "webkit_page_media": 18, "long_sidebar": 18,
    "updates": 18, "files": 18, "calls": 17, "video_space_order": 17, "own_window_departures": 17,
    "loop_restart": 16, "large_upgrade": 16, "windows": 16, "documents": 14, "update_window": 14,
    "temporary_pages": 13, "muted_tabs": 13, "intermittent": 13, "setup": 13, "floating_video": 12,
    "panel_input": 12, "keyboard": 12, "arc_import": 12, "pane_sizes": 11, "spaces_overview": 11,
    "history_page": 9, "page_requests": 9, "opening": 7, "notifications_refused": 4,
    "notifications_late": 3,
}

# These test what a newer engine brings. A run of all scenarios leaves them out until pin.json names that
# engine. A release run never does.
NEEDS_ENGINE: dict[str, int] = {}
# These repeat something many times, take pictures, or need public servers that others run, the files of a draft
# release, or a new release that is already public. No run of all scenarios has them, also no release run.
ONLY_BY_NAME = {
    "drag_rounds",
    "extensions_settings_pictures",
    "early_keys_rounds",
    "file_viewer_pane",
    "panel_click_rounds",
    "menu_icons",
    "profile_start",
    "inspector_selected",
    "public_update",
    "native_file_tabs",
    "signed_update",
    "signin_popup_rounds",
    "speed_abc",
    "webkit_protected_video",
    "webkit_public_music",
    "webkit_public_sites",
    "website_pictures",
    "agent_50_tabs_bench",
    "window_endings",
    "window_reopening",
}


def scenarios_for(changed: list[str], existing: set[str]) -> list[str]:
    """Scenario names to run, or an empty list for all of them."""
    harness = [path for path in changed if path.startswith(HARNESS) and not UNIT_TEST.fullmatch(path)]
    # A page is only reachable through a scenario, so it needs no run of its own.
    others = [path for path in harness if not SCENARIO.fullmatch(path) and not path.startswith(PAGE)]
    named = {match[1] for path in harness if (match := SCENARIO.fullmatch(path))}
    named.update(part for name in list(named) for part in SPLIT.get(name, ()))
    return [] if others else sorted(named & existing)


def default_scenarios(existing: set[str], engine: int | None) -> list[str]:
    """Everything that this engine can show. One that is left out still runs when it is named."""
    return sorted(name for name in existing - ONLY_BY_NAME if (engine or 0) >= NEEDS_ENGINE.get(name, 0))


def shards_for(selected: list[str], available: set[str]) -> list[dict[str, str]]:
    """Groups selected scenarios (or all available when empty) into ordered workflow shards."""
    wanted = set(selected) if selected else set(available)
    unknown = wanted - available
    if unknown:
        raise ValueError(f"unknown scenarios: {', '.join(sorted(unknown))}")
    assigned: set[str] = set()
    result: list[dict[str, str]] = []
    for name, members in SHARDS:
        chosen = [item for item in members if item in wanted]
        if chosen:
            result.append({"name": name, "scenarios": ",".join(chosen)})
            assigned.update(chosen)
    extra = sorted(wanted - assigned)
    if extra:
        result.append({"name": "extra", "scenarios": ",".join(extra)})
    return sorted(result, key=lambda shard: -MINUTES.get(shard["name"], 0))


def clicks_desktop_first(build: str, scenario: str, run_number: int) -> bool:
    """Whether this job clicks the empty desktop before the app starts.

    One of the two builds does in every shard, half of the shards do in every build, and the next run
    turns it around. So the first click of a job can be told from the first click in the app.
    """
    position = next((number for number, (_, members) in enumerate(SHARDS) if scenario in members), len(SHARDS))
    return (position + (build == "candidate") + run_number) % 2 == 0


def runner_for(requested: str) -> str:
    """Validates the runner label, defaulting empty (pull_request) input to macos-26."""
    label = requested.strip() or DEFAULT_RUNNER
    if label not in ALLOWED_RUNNERS:
        raise ValueError(f"unknown runner {label!r}; expected one of {', '.join(ALLOWED_RUNNERS)}")
    return label


def changed_paths() -> list[str]:
    """What the pull request changes, or an empty list, which runs everything, if that cannot be told.

    GitHub checks out the merge of the pull request with production as it is now. The first parent is
    that production. The base in the event is older, so changes that others merged since would count too.
    """
    if subprocess.run(["git", "rev-parse", "--quiet", "--verify", "HEAD^2"], cwd=ROOT, capture_output=True).returncode:
        print("::warning::All scenarios run, because the checked-out commit is not a merge with its parents")
        return []
    output = subprocess.run(["git", "diff", "--name-only", "-z", "HEAD^1", "HEAD"], cwd=ROOT,
                            check=True, capture_output=True, text=True).stdout
    return [path for path in output.split("\0") if path]


def announce_other_app(repository: str, run: int) -> None:
    """Says at the top of the run that it does not test what the pull request changes in the app."""
    app = candidate_metadata(repository, run)
    text = (f"App: {app['headBranch']} {app['headSha'][:9]}, not this pull request. To test its change of the app, "
            "start Source checks by hand on its branch, and then this workflow with that run as candidate_run.")
    print(f"::warning title=The change of the app is not tested::{text}")
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as output:
            output.write(f"> [!WARNING]\n> {text}\n")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pull-request", default="")
    parser.add_argument("--scenarios", default="")
    parser.add_argument("--build", default="")
    parser.add_argument("--runner", default="")
    parser.add_argument("--release", default="")
    parser.add_argument("--candidate-run", default="")
    options = parser.parse_args()
    release = options.release == "true"
    if release and (options.scenarios or options.build not in ("", "both")):
        parser.error("a release run needs all scenarios and both builds")
    existing = {path.stem for path in (ROOT / "scripts/real_window/scenarios").glob("*.py")}
    changed = changed_paths() if options.pull_request == "true" else []
    if options.scenarios:
        selected = [name.strip() for name in options.scenarios.split(",") if name.strip()]
    else:
        selected = scenarios_for(changed, existing)
    complete = existing - ONLY_BY_NAME
    everything = sorted(complete) if release else default_scenarios(existing, engine_number(engine_tag(ENGINE_PIN)))
    scenarios = selected or everything
    shards = shards_for(scenarios, existing)
    if left_out := sorted(complete - set(scenarios)) if not selected else []:
        print(f"::notice::Not run, because the pinned engine is too old: {', '.join(left_out)}")
    chosen = ",".join(selected)
    full_run = not selected or set(selected) >= complete
    runner = runner_for(options.runner)
    if selected in (["notifications_60s_proof"], ["notifications_60s_proof", "alert_update"]):
        count = 6 if runner == "macos-26" else 4
        shards = [{"name": f"fresh-{n}", "scenarios": "notifications_60s_proof"} for n in range(1, count + 1)]
        if "alert_update" in selected:
            shards.insert(0, {"name": "alert-update", "scenarios": "alert_update"})
    records = json.loads(BUILDS.read_text())
    builds = [options.build] if options.build not in ("", "both") else list(records)
    candidate = (candidate_run(os.environ["GITHUB_REPOSITORY"], records["candidate"], options.candidate_run)
                 if "candidate" in builds else "")
    if candidate and any(path.startswith(APP_SOURCES) for path in changed):
        announce_other_app(os.environ["GITHUB_REPOSITORY"], candidate)
    lines = [
        f"scenarios={chosen}",
        f"builds={json.dumps(builds)}",
        f"shards={json.dumps(shards)}",
        f"full_run={'true' if full_run else 'false'}",
        f"runner={runner}",
        f"candidate_run={candidate}",
    ]
    print("\n".join(lines))
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
