# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Worktree-scoped installation, prior-hook chaining and exact content checks."""

import io
import os
from pathlib import Path
import shutil
import subprocess
import sys

from ci_support import (
    ISOLATED_FOCUS_TEST, LOCAL_PYTHON_TEST_JOBS, PARALLEL_SWIFT_TESTS, SERIAL_RUN, SERIAL_TIMING_FILTER,
    follow, require_complete_swift_runs,
)
from git_content import detached_environment, git, object_id, push_base, push_updates, snapshot
from hook_test_selection import APP, CORE, SWIFT_SUITES, Selection, select_suites
from leak_check import message_errors, read_allowlist, staged_errors
from sensitive_files import policy_errors

HOOK_STAGES = ("pre-commit", "commit-msg", "pre-push")
SWIFT_INPUTS = ("Sources", "Tests", "Package.swift", "Package.resolved", "Plugins")


def config(root: Path, key: str, *, scope: str | None = None, path_value: bool = False) -> str | None:
    arguments = ["config", *([scope] if scope else []), *(["--path"] if path_value else []), "--get", key]
    try:
        return git(root, *arguments).decode().removesuffix("\n")
    except subprocess.CalledProcessError as error:
        if error.returncode != 1:
            raise
        return None


def common_directory(root: Path) -> Path:
    return Path(git(root, "rev-parse", "--path-format=absolute", "--git-common-dir").decode().strip())


def is_managed_directory(root: Path, path: Path) -> bool:
    """True for the shaar-hooks directory of the main checkout or of any linked worktree."""
    common = common_directory(root).resolve()
    resolved = path.resolve()
    return resolved.name == "shaar-hooks" and resolved.parent in (common, *(common / "worktrees").glob("*"))


def unmanaged_chain(root: Path, previous: str) -> str:
    """Follow managed launchers to the hooks they chain to.

    A linked worktree can inherit core.hooksPath from the main checkout, so the path found at
    install time may be another checkout's launcher, which would chain back into this one."""
    seen = set()
    while is_managed_directory(root, root / previous):
        managed = (root / previous).resolve()
        if managed in seen:
            raise ValueError("Managed hook directories chain in a loop")
        seen.add(managed)
        saved = config_file_value(root, managed.parent / "config.worktree", "shaar.previousHooksPath")
        if saved is None:
            raise ValueError("Managed hook path has no saved previous hook chain")
        previous = saved
    return previous


def config_file_value(root: Path, file: Path, key: str) -> str | None:
    if not file.is_file():
        return None
    try:
        return git(root, "config", "--file", str(file), "--path", "--get", key).decode().removesuffix("\n")
    except subprocess.CalledProcessError as error:
        if error.returncode != 1:
            raise
        return None


def install_hooks(root: Path) -> Path:
    if config(root, "core.worktree", scope="--local") or config(root, "core.bare", scope="--local") == "true":
        raise ValueError("Worktree hook installation requires prior core.worktree/core.bare migration")
    git_directory = Path(git(root, "rev-parse", "--absolute-git-dir").decode().strip())
    destination = git_directory / "shaar-hooks"
    if destination.is_symlink():
        raise ValueError("Managed hook directory must not be a symlink")
    previous = config(root, "core.hooksPath", path_value=True)
    if previous is None:
        previous = str(common_directory(root) / "hooks")
    previous = unmanaged_chain(root, previous)
    git(root, "config", "--local", "extensions.worktreeConfig", "true")
    git(root, "config", "--worktree", "shaar.previousHooksPath", previous)
    launcher = (root / ".githooks/run.sh").read_bytes()
    destination.mkdir(parents=True, exist_ok=True)
    prior = root / previous
    names = set(HOOK_STAGES)
    if prior.is_dir():
        names.update(path.name for path in prior.iterdir()
                     if path.is_file() and os.access(path, os.X_OK) and not path.name.endswith(".sample"))
    for name in sorted(names):
        path = destination / name
        if path.is_symlink():
            raise ValueError("Managed hook launcher must not be a symlink")
        path.write_bytes(launcher)
        path.chmod(0o755)
    git(root, "config", "--worktree", "core.hooksPath", str(destination))
    return destination


def chain_previous(root: Path, stage: str, arguments: list[str], data: bytes | None) -> int:
    previous = config(root, "shaar.previousHooksPath", scope="--worktree", path_value=True)
    if not previous:
        return 0
    hook = root / previous / stage
    if not hook.is_file() or not os.access(hook, os.X_OK):
        return 0
    if os.environ.get("SHAAR_HOOK_CHAIN_ACTIVE"):
        raise ValueError("Recursive previous-hook chaining refused")
    environment = dict(os.environ, SHAAR_HOOK_CHAIN_ACTIVE="1")
    return subprocess.run([str(hook), *arguments], cwd=root, input=data, env=environment).returncode


def report(errors: list[str]) -> int:
    for error in errors:
        print(error, file=sys.stderr)
    return int(bool(errors))


def current_head(root: Path) -> str | None:
    try:
        return object_id(git(root, "rev-parse", "--verify", "HEAD^{commit}").decode().strip())
    except subprocess.CalledProcessError:
        return None


def check_tree(root: Path, tree: str, *, head: str | None = None, base: str | None = None,
               selection: Selection | None = None) -> int:
    """Run the shared gates on a snapshot of tree.

    Without a selection every gate runs, including the full Python suite (pre-push). With one,
    the Python suite is limited to the selected modules and runs after the other gates."""
    if report(policy_errors(root, tree)):
        return 1
    interpreter = root / ".venv/bin/python"
    if not interpreter.is_file():
        raise ValueError("Configured .venv Python is missing")
    # An unborn pre-commit snapshot borrows the history of HEAD so tests that read Git history work.
    with snapshot(root, tree, head=head or current_head(root)) as (source, environment):
        environment["PATH"] = str(root / "build/ci-tools") + os.pathsep + environment.get("PATH", "")
        environment.pop("CI_BASE_SHA", None)
        environment.pop("CI_HEAD_SHA", None)
        if base:
            environment.update(CI_BASE_SHA=base, CI_HEAD_SHA=head)
        arguments = [str(interpreter), "scripts/ci-checks.py", *([] if head else ["--snapshot-only"]),
                     *(["--skip-python"] if selection is not None else [])]
        status = subprocess.run(arguments, cwd=source, env=environment).returncode
        if status or selection is None or not selection.runs_python:
            return status
        patterns = [] if selection.python_full else [
            argument for pattern in selection.python_patterns for argument in ("--pattern", pattern)]
        return subprocess.run([str(interpreter), "scripts/test-python.py", *LOCAL_PYTHON_TEST_JOBS, *patterns],
                              cwd=source, env=environment).returncode


def staged_paths(root: Path) -> list[str]:
    output = git(root, "-c", "core.quotePath=false", "diff", "--cached", "--name-only", "--no-renames", "-z")
    return [os.fsdecode(name) for name in output.split(b"\0") if name]


def unstaged_swift_inputs(root: Path) -> list[str]:
    output = git(root, "status", "--porcelain", "-z", "--no-renames", "--untracked-files=all",
                 "--", *SWIFT_INPUTS)
    changed = [record for record in output.split(b"\0")
               if record[:2] == b"??" or record[1:2] not in (b" ", b"")]
    return [record[3:].decode() for record in changed if not record.endswith(b".py")]


def swift_test_commands(selection: Selection) -> list[list[str]]:
    main = ["swift", "test", *selection.swift_arguments]
    suites = SWIFT_SUITES if selection.swift_full else selection.swift_suites
    alone = [ISOLATED_FOCUS_TEST] if APP in suites else []
    if APP in suites or CORE in suites:
        alone.append(SERIAL_TIMING_FILTER)
    if not alone:
        return [main]
    return [[*main, *(argument for name in alone for argument in ("--skip", name))],
            ["swift", "test", "--skip-build", SERIAL_RUN,
             *(argument for name in alone for argument in ("--filter", name))]]


def run_swift_command(command: list[str], root: Path, environment: dict[str, str]) -> int:
    output = io.StringIO()
    process = subprocess.Popen(command, cwd=root, env=environment, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace")
    status = follow(process, output, "swift test", None, None)
    if not status:
        require_complete_swift_runs(output.getvalue())
    return status


def run_swift_tests(root: Path, selection: Selection) -> int:
    """Swift builds are too slow to repeat in a snapshot, so the working tree builds and must match the index."""
    if not selection.runs_swift:
        return 0
    if not shutil.which("swift"):
        raise ValueError("The Swift toolchain is required to run the selected Swift tests")
    dirty = unstaged_swift_inputs(root)
    if dirty:
        raise ValueError(f"Swift tests run in the working tree, which has {len(dirty)} unstaged Swift "
                         "change(s) beyond the commit. Stage or stash them first")
    # Git exports GIT_DIR and GIT_INDEX_FILE to hooks. SwiftPM's own git commands would inherit them and
    # check Sparkle out into this checkout's index, so the build runs without them.
    environment = {**detached_environment(root), **PARALLEL_SWIFT_TESTS}
    for command in swift_test_commands(selection):
        status = run_swift_command(command, root, environment)
        if status:
            return status
    return 0


def check_staged(root: Path) -> int:
    """Pre-commit: leak scan of the index, shared gates on its snapshot, then the selected tests."""
    if report(staged_errors(root)):
        return 1
    selection = select_suites(staged_paths(root))
    print(selection.describe(), file=sys.stderr)
    tree = object_id(git(root, "write-tree").decode().strip())
    return check_tree(root, tree, selection=selection) or run_swift_tests(root, selection)


def check_message(root: Path, arguments: list[str]) -> int:
    if len(arguments) != 1:
        raise ValueError("commit-msg expects the message file path")
    message = Path(arguments[0]).read_bytes().decode("utf-8", errors="replace")
    return report(message_errors(message, "commit message", read_allowlist(root, None), strip_comments=True))


def run_hook(root: Path, stage: str, arguments: list[str], data: bytes | None = None) -> int:
    status = chain_previous(root, stage, arguments, data)
    if status:
        return status
    if stage == "pre-commit":
        return check_staged(root)
    if stage == "commit-msg":
        return check_message(root, arguments)
    if stage != "pre-push":
        raise ValueError("Unsupported hook stage")
    for head, remote in push_updates(data or b""):
        base = push_base(root, head, remote)
        status = check_tree(root, head, head=head, base=base)
        if status:
            return status
    return 0
