#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Select native and website stages from immutable, conservative diffs; report Swift CodeQL.

The full native pipeline runs once per merge, in the merge queue. A production push whose exact
commit already has a successful merge-queue run (CI_QUEUE_VERIFIED, set by the workflow from the
GitHub API) selects only what the push uniquely needs: Python/Actions code scanning, the shipping
bundle with its SBOM and attestation, coverage cache promotion and the required check.
Every other push selects the full pipeline.
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path

from ci_support import output_file
from ci_xcode import load_pin
from engine_probe_runners import blocked_runners, runners_for_paths


def documentation_only(paths: list[str]) -> bool:
    return bool(paths) and all(
        path.startswith("Notebook/")
        or "/" not in path and path.endswith(".md")
        or len(path.split("/")) == 3
        and path.startswith("ThirdParty/")
        and path.endswith("/README.md")
        for path in paths
    )


def decode_changed_paths(output: bytes) -> list[str]:
    return [os.fsdecode(path) for path in output.split(b"\0") if path]


def website_path(path: str) -> bool:
    return (path.startswith(("website/", ".github/assets/")) or path == "Branding/shaar-logo.svg"
            or path in {"LICENSE", "NOTICE", "THIRD_PARTY_NOTICES.md", "scripts/check-license-headers.py"}
            or path.startswith("Tests/LicenseHeaderTests/")
            or path.startswith(".github/workflows/website-") and path.endswith(".yml"))


def repository_metadata_path(path: str) -> bool:
    """GitHub templates and settings files that no native stage reads."""
    return (path.startswith(".github/ISSUE_TEMPLATE/")
            or path in {".github/pull_request_template.md", ".github/dependabot.yml",
                        ".github/production-ruleset.json"})


def select_stages(paths: list[str] | None, event: str, draft: bool = False) -> tuple[bool, bool]:
    if event == "pull_request" and draft:
        website = any(website_path(path) for path in paths) if paths else True
        return False, website
    if not paths or event in {"push", "schedule", "workflow_dispatch"}:
        return True, True
    native = not all(
        documentation_only([path])
        or path.startswith(("website/", ".github/assets/"))
        or path == "Branding/shaar-logo.svg"
        or path.startswith(".github/workflows/website-") and path.endswith(".yml")
        or repository_metadata_path(path)
        for path in paths
    )
    website = any(website_path(path) for path in paths)
    return native, website


def runs_swift_codeql(event: str, ref: str) -> bool:
    """Swift CodeQL runs in swift-security.yml on production pushes and the nightly schedule only."""
    return event == "schedule" or event == "push" and ref == "refs/heads/production"


def reuses_queue_run(event: str, ref: str, queue_verified: bool) -> bool:
    """A production push whose exact commit passed the full merge-queue run skips the repeat."""
    return queue_verified and event == "push" and ref == "refs/heads/production"


def queue_verified_flag(raw: str | None) -> bool:
    if raw in (None, "", "false"):
        return False
    if raw == "true":
        return True
    raise ValueError("CI_QUEUE_VERIFIED must be 'true' or 'false'")


def uses_fast_lane(name: str) -> bool:
    """Pull requests run the fast lane; the full native pipeline runs once, in the merge queue.

    Running it on both the pull request and its merge group doubled macOS runner use and left
    merge groups waiting for hosted runners.
    """
    return name == "pull_request"


def needs_shipping_probe_guard(paths: list[str] | None) -> bool:
    """Build the app on PRs that can link probe text into it or stop CodeQL from compiling it."""
    if paths is None:
        return True
    return any(
        path in {"Package.swift", "scripts/bundle-app.sh", "scripts/codeql-build.py",
                 ".github/workflows/source-checks.yml"}
        or (path.startswith("Sources/")
            and path.endswith((".swift", ".m", ".mm", ".c", ".cc", ".cpp", ".h", ".inc")))
        for path in paths
    )


def updater_path(path: str) -> bool:
    """Files that affect Sparkle updates, relaunch packaging, or the relaunch probe itself."""
    if path in {
        "Sources/ArcusisBrowser/AppUpdater.swift",
        "Sources/BrowserCore/UpdateFeed.swift",
        "scripts/bundle-app.sh",
        "Package.swift",
        "Package.resolved",
    }:
        return True
    name = Path(path).name.lower()
    return path.startswith("scripts/") and ("sparkle" in name or "relaunch" in name)


def needs_relaunch_probe(paths: list[str] | None, event: str, ref: str) -> bool:
    """Run the relaunch probe on nightly, manual, production pushes, or updater file changes."""
    if event in {"schedule", "workflow_dispatch"} or (event == "push" and ref == "refs/heads/production"):
        return True
    if paths is None:
        return True
    return any(updater_path(path) for path in paths)


def needs_abi_contract(paths: list[str] | None) -> bool:
    """Run the pinned engine contract for ABI inputs and changes to the guard itself."""
    guard_paths = {
        ".github/actions/ci-setup/action.yml",
        ".github/workflows/source-checks.yml",
        ".github/xcode.json",
        "Tests/CIPipelineTests/test_ci_pipeline.py",
        "Tests/EngineMigrationTests/test_abi_contract.py",
        "scripts/check-engine-abi-contract.py",
        "scripts/ci-plan.py",
        "scripts/ci-stage.py",
    }
    return paths is None or any(
        path.startswith(("ThirdParty/ChromiumEngine/", "Sources/ChromiumBridge/"))
        or path in guard_paths
        for path in paths
    )


def engine_probe_runners(paths: list[str] | None, event_name: str) -> list[str]:
    """Standalone probe runners worth running: all for scheduled and manual runs, else by diff."""
    if event_name in {"schedule", "workflow_dispatch"}:
        return runners_for_paths(None)
    return runners_for_paths(paths)


def iteration_count(event: dict, name: str) -> int:
    if name == "schedule":
        return 3
    if name != "workflow_dispatch":
        return 1
    inputs = event.get("inputs", {})
    if not isinstance(inputs, dict):
        raise ValueError("workflow_dispatch inputs must be an object")
    raw = inputs.get("probe_iterations", 1)
    if type(raw) not in (int, str) or not re.fullmatch(r"[0-9]{1,2}", str(raw)) or not 1 <= int(raw) <= 10:
        raise ValueError("probe_iterations must be an integer from 1 to 10")
    return int(raw)


def merge_group_pr_number(event: dict, name: str) -> str:
    if name != "merge_group":
        return ""
    head_ref = event.get("merge_group", {}).get("head_ref", "")
    if head_ref.startswith("refs/heads/"):
        head_ref = head_ref.removeprefix("refs/heads/")
    match = re.fullmatch(r"gh-readonly-queue/production/pr-([0-9]+)-[0-9a-f]{40}", head_ref)
    if not match:
        return ""
    return match.group(1)


def load_event(path: Path) -> dict:
    try:
        event = json.loads(path.read_text())
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise ValueError(f"cannot read workflow event JSON from {path}: {error}") from error
    if not isinstance(event, dict):
        raise ValueError(f"workflow event JSON must be an object: {path}")
    return event


def main() -> int:
    try:
        event = load_event(Path(os.environ["GITHUB_EVENT_PATH"]))
        name = os.environ["GITHUB_EVENT_NAME"]
        iterations = iteration_count(event, name)
        queue_verified = queue_verified_flag(os.environ.get("CI_QUEUE_VERIFIED"))
        xcode = load_pin()
    except (KeyError, ValueError) as error:
        print(f"CI plan error: {error}", file=sys.stderr)
        return 1
    base = (event.get("pull_request", {}).get("base", {}).get("sha")
            or event.get("merge_group", {}).get("base_sha") or event.get("before")
            or os.environ["GITHUB_SHA"])
    # A branch is compared with the commit it left production at. Comparing it with the current tip
    # reports production's newer tests and code as a regression of the branch.
    if name == "workflow_dispatch" or name == "push" and base == "0" * 40:
        base = subprocess.check_output(
            ["git", "merge-base", "origin/production", "HEAD"], text=True).strip()
    paths = None
    if name in ("pull_request", "push", "merge_group") and re.fullmatch(r"[0-9a-f]{40}", base) and set(base) != {"0"}:
        result = subprocess.run(["git", "diff", "--name-only", "-z", base, "HEAD"], capture_output=True, check=False)
        if result.returncode == 0:
            paths = decode_changed_paths(result.stdout)
        else:
            print(
                f"::warning::Could not classify changed paths (git diff exited {result.returncode}); "
                "selecting the full CI plan.",
                file=sys.stderr,
            )
    draft = name == "pull_request" and event.get("pull_request", {}).get("draft") is True
    native, website = select_stages(paths, name, draft)
    quick = uses_fast_lane(name) and native
    full = native and not quick
    ref = os.environ.get("GITHUB_REF", "")
    swift = runs_swift_codeql(name, ref)
    shipping_guard = (name in {"pull_request", "workflow_dispatch", "merge_group", "push"} and not draft
                      and needs_shipping_probe_guard(paths))
    abi_contract = name in {"pull_request", "merge_group", "push"} and needs_abi_contract(paths)
    relaunch_probe = needs_relaunch_probe(paths, name, ref)
    reuse = reuses_queue_run(name, ref, queue_verified)
    if reuse:
        full, website, abi_contract, shipping_guard = False, False, False, False
    fork = name == "pull_request" and (event.get("pull_request", {}).get("head", {}).get("repo") or {}).get("fork", False)
    runner = "macos-26" if fork else xcode.runner
    queue_pr = merge_group_pr_number(event, name)
    runners = engine_probe_runners(paths, name) if full else []
    github_output = output_file(Path(os.environ["GITHUB_OUTPUT"]))
    step_summary = output_file(Path(os.environ["GITHUB_STEP_SUMMARY"]))
    with github_output.open("a") as output:
        output.write(f"full={str(full).lower()}\nbase={base}\niterations={iterations}\nwebsite={str(website).lower()}\nswift={str(swift).lower()}\nqueue_pr={queue_pr}\n")
        output.write(f"quick={str(quick).lower()}\n")
        output.write(f"queue_verified={str(reuse).lower()}\n")
        output.write(f"shipping_guard={str(shipping_guard).lower()}\n")
        output.write(f"abi_contract={str(abi_contract).lower()}\n")
        output.write(f"relaunch_probe={str(relaunch_probe).lower()}\n")
        output.write(f"engine_probes={','.join(runners)}\n")
        output.write(f"xcode_runner={runner}\n")
    with step_summary.open("a") as output:
        output.write("### CI selection\n\n| Setting | Value |\n| --- | --- |\n")
        for label, value in (
            ("PR quick checks", quick), ("Full native pipeline", full), ("Verified queue run", reuse),
            ("Draft pull request", draft), ("Baseline", f"`{base}`"), ("Runner", f"`{runner}`"),
            ("Xcode", "Runner image" if fork else f"{xcode.version} ({xcode.build})"),
            ("Website", website), ("Relaunch probe", relaunch_probe), ("Swift CodeQL", swift), ("Probe repetitions", f"{iterations} (private/Quit ≥ 3)"),
            ("Standalone probes", ", ".join(runners) or "none"),
            ("Blocked probes", ", ".join(blocked_runners()) or "none"),
        ):
            output.write(f"| {label} | {value} |\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
