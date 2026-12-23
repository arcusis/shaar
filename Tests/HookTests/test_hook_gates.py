# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from contextlib import contextmanager
import importlib.util
import io
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import ANY, Mock, patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import git_content
import hook_support
import hook_test_selection
from repository_fixture import TemporaryRepository

AT = "@"
USERS = "/" + "Users" + "/"


def load_script(name: str, filename: str):
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts" / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


CI_CHECKS = load_script("ci_checks_script", "ci-checks.py")
LEAK_CLI = load_script("check_content_leaks_script", "check-content-leaks.py")


class RepositoryCase(unittest.TestCase):
    def setUp(self):
        self.repository = TemporaryRepository()
        self.addCleanup(self.repository.cleanup)
        self.root = self.repository.root


class CommitMessageHookTests(RepositoryCase):
    def message_file(self, text: str) -> Path:
        path = self.root / "COMMIT_EDITMSG"
        path.write_text(text)
        return path

    def run_message(self, text: str) -> tuple[int, str]:
        with patch("sys.stderr", new=io.StringIO()) as stderr:
            status = hook_support.check_message(self.root, [str(self.message_file(text))])
        return status, stderr.getvalue()

    def test_clean_message_with_git_comments_passes(self):
        self.repository.stage_allowlist()
        status, output = self.run_message("Add the feature\n\nExplain why.\n# Please enter the commit message\n# On branch main\n")
        self.assertEqual((status, output), (0, ""))

    def test_ai_trailer_is_rejected_with_its_line(self):
        self.repository.stage_allowlist()
        status, output = self.run_message("Add the feature\n\nCo-Authored-By: Claude <noreply" + AT + "anthropic.com>\n")
        self.assertEqual(status, 1)
        self.assertIn("commit message:3: AI attribution", output)

    def test_personal_path_is_rejected_without_echoing_it(self):
        self.repository.stage_allowlist()
        status, output = self.run_message(f"Fix {USERS}alicia/project\n")
        self.assertEqual(status, 1)
        self.assertNotIn("alicia", output)

    def test_message_hook_requires_exactly_the_message_file(self):
        with self.assertRaisesRegex(ValueError, "message file"):
            hook_support.check_message(self.root, [])

    def test_run_hook_routes_commit_msg_after_previous_hooks(self):
        with patch.object(hook_support, "chain_previous", return_value=7) as chained, \
                patch.object(hook_support, "check_message") as checked:
            self.assertEqual(hook_support.run_hook(self.root, "commit-msg", ["file"]), 7)
            chained.assert_called_once_with(self.root, "commit-msg", ["file"], None)
            checked.assert_not_called()
        with patch.object(hook_support, "chain_previous", return_value=0), \
                patch.object(hook_support, "check_message", return_value=1) as checked:
            self.assertEqual(hook_support.run_hook(self.root, "commit-msg", ["file"]), 1)
            checked.assert_called_once_with(self.root, ["file"])

    def test_installer_installs_a_commit_msg_launcher_even_without_a_prior_hook(self):
        self.repository.stage(".githooks/run.sh", (ROOT / ".githooks/run.sh").read_bytes())
        (self.root / "no-hooks").mkdir()
        self.repository.git("config", "--local", "core.hooksPath", str(self.root / "no-hooks"))
        installed = hook_support.install_hooks(self.root)
        self.assertEqual(sorted(path.name for path in installed.iterdir()), ["commit-msg", "pre-commit", "pre-push"])
        self.assertTrue(os.access(installed / "commit-msg", os.X_OK))

    def test_launcher_forwards_commit_msg_to_the_runner(self):
        launcher = self.root / ".githooks/commit-msg"
        launcher.parent.mkdir()
        launcher.write_bytes((ROOT / ".githooks/run.sh").read_bytes())
        launcher.chmod(0o755)
        (self.root / "scripts").mkdir()
        (self.root / "scripts/hook-checks.py").write_text("")
        python = self.root / ".venv/bin/python"
        python.parent.mkdir(parents=True)
        python.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > recorded-arguments\n')
        python.chmod(0o755)
        subprocess.run([str(launcher), "message-file"], cwd=self.root, check=True)
        self.assertEqual((self.root / "recorded-arguments").read_text().split(),
                         ["scripts/hook-checks.py", "commit-msg", "message-file"])


class LinkedWorktreeInstallTests(RepositoryCase):
    """A new linked worktree inherits the main checkout's worktree config, launcher path included."""

    def setUp(self):
        super().setUp()
        self.repository.commit("base", {".githooks/run.sh": (ROOT / ".githooks/run.sh").read_bytes()})
        self.prior = self.root / "previous-hooks"
        self.prior.mkdir()
        for name in ("pre-commit", "pre-push", "commit-msg"):
            hook = self.prior / name
            hook.write_text("#!/bin/sh\necho ran >> guard-runs\n")
            hook.chmod(0o755)
        self.repository.git("config", "--local", "core.hooksPath", str(self.prior))
        self.main_hooks = hook_support.install_hooks(self.root)
        outside = tempfile.TemporaryDirectory(prefix="shaar-linked-test-")
        self.addCleanup(outside.cleanup)
        self.linked = Path(outside.name).resolve() / "linked"
        self.repository.git("worktree", "add", "--quiet", str(self.linked), "-b", "linked")
        linked_directory = Path(self.repository.git("-C", str(self.linked), "rev-parse", "--absolute-git-dir"))
        shutil.copy(self.root / ".git/config.worktree", linked_directory / "config.worktree")

    def previous_of(self, root: Path) -> str | None:
        return hook_support.config(root, "shaar.previousHooksPath", scope="--worktree")

    def test_install_skips_the_inherited_main_launcher_and_is_idempotent(self):
        self.assertEqual(hook_support.config(self.linked, "core.hooksPath"), str(self.main_hooks))
        installed = hook_support.install_hooks(self.linked)
        self.assertNotEqual(installed, self.main_hooks)
        self.assertEqual(hook_support.install_hooks(self.linked), installed)
        self.assertEqual(self.previous_of(self.linked), str(self.prior))
        self.assertEqual(hook_support.config(self.linked, "core.hooksPath"), str(installed))
        self.assertEqual(self.previous_of(self.root), str(self.prior))
        self.assertEqual(hook_support.config(self.root, "core.hooksPath"), str(self.main_hooks))

    def test_linked_launcher_runs_the_previous_hook_once(self):
        installed = hook_support.install_hooks(self.linked)
        subprocess.run([str(installed / "commit-msg"), "message-file"], cwd=self.linked, check=True, timeout=30)
        self.assertEqual((self.linked / "guard-runs").read_text().split(), ["ran"])

    def test_reinstall_repairs_a_chain_saved_as_another_launcher(self):
        installed = hook_support.install_hooks(self.linked)
        self.repository.git("-C", str(self.linked), "config", "--worktree", "shaar.previousHooksPath", str(self.main_hooks))
        self.assertEqual(hook_support.install_hooks(self.linked), installed)
        self.assertEqual(self.previous_of(self.linked), str(self.prior))

    def test_launchers_chaining_in_a_loop_are_refused(self):
        self.repository.git("config", "--worktree", "shaar.previousHooksPath", str(self.main_hooks))
        with self.assertRaisesRegex(ValueError, "loop"):
            hook_support.install_hooks(self.linked)


class PreCommitFlowTests(RepositoryCase):
    def test_staged_leak_stops_before_any_gate_runs(self):
        self.repository.stage_allowlist()
        self.repository.stage("notes.txt", f"{USERS}alicia/x\n")
        with patch.object(hook_support, "check_tree") as gates, patch.object(hook_support, "run_swift_tests") as swift, \
                patch("sys.stderr", new=io.StringIO()):
            self.assertEqual(hook_support.check_staged(self.root), 1)
        gates.assert_not_called()
        swift.assert_not_called()

    def test_clean_commit_runs_gates_with_the_selection_then_swift(self):
        self.repository.stage_allowlist()
        self.repository.stage("scripts/hook_support.py", "# change\n")
        with patch.object(hook_support, "check_tree", return_value=0) as gates, \
                patch.object(hook_support, "run_swift_tests", return_value=0) as swift, \
                patch("sys.stderr", new=io.StringIO()) as stderr:
            self.assertEqual(hook_support.check_staged(self.root), 0)
        chosen = gates.call_args.kwargs["selection"]
        self.assertEqual(chosen.python_suites, ("HookTests",))
        swift.assert_called_once_with(self.root, chosen)
        self.assertIn("Python tests: HookTests", stderr.getvalue())

    def test_failed_gates_skip_swift_tests(self):
        self.repository.stage_allowlist()
        self.repository.stage("Sources/BrowserCore/A.swift", "// x\n")
        with patch.object(hook_support, "check_tree", return_value=1), \
                patch.object(hook_support, "run_swift_tests") as swift, patch("sys.stderr", new=io.StringIO()):
            self.assertEqual(hook_support.check_staged(self.root), 1)
        swift.assert_not_called()

    def test_staged_paths_include_deletions_and_both_sides_of_renames(self):
        self.repository.commit("base", {"old.txt": "a\n", "gone.txt": "b\n"})
        self.repository.git("mv", "old.txt", "new.txt")
        self.repository.git("rm", "--quiet", "gone.txt")
        self.assertEqual(sorted(hook_support.staged_paths(self.root)), ["gone.txt", "new.txt", "old.txt"])

    def test_staged_paths_keep_unusual_names_intact(self):
        self.repository.stage("dir/naïve name.txt")
        self.assertEqual(hook_support.staged_paths(self.root), ["dir/naïve name.txt"])


class SnapshotCommandTests(unittest.TestCase):
    """check_tree decides which commands run in the snapshot; run them against recorded stand-ins."""

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        (self.root / ".venv/bin").mkdir(parents=True)
        (self.root / ".venv/bin/python").write_text("")
        self.python = str(self.root / ".venv/bin/python")

    def run_tree(self, **options) -> list[list[str]]:
        @contextmanager
        def fake_snapshot(*arguments, **keywords):
            self.snapshot_arguments = (arguments, keywords)
            yield Path("/snapshot"), {"PATH": "/usr/bin"}

        with patch.object(hook_support, "policy_errors", return_value=[]), \
                patch.object(hook_support, "snapshot", fake_snapshot), \
                patch.object(hook_support, "current_head", return_value="c" * 40), \
                patch.object(hook_support.subprocess, "run", return_value=Mock(returncode=0)) as run:
            self.assertEqual(hook_support.check_tree(self.root, "t" * 40, **options), 0)
        return [call.args[0][1:] for call in run.call_args_list]

    def test_push_runs_every_gate_including_the_full_python_suite(self):
        commands = self.run_tree(head="a" * 40, base="b" * 40)
        self.assertEqual(commands, [["scripts/ci-checks.py"]])
        self.assertEqual(self.snapshot_arguments[1], {"head": "a" * 40})

    def test_commit_with_no_selected_python_runs_only_the_fast_gates(self):
        commands = self.run_tree(selection=hook_test_selection.Selection())
        self.assertEqual(commands, [["scripts/ci-checks.py", "--snapshot-only", "--skip-python"]])

    def test_commit_runs_only_the_selected_python_modules_after_the_gates(self):
        chosen = hook_test_selection.Selection(python_suites=("HookTests", "NotebookTests"))
        commands = self.run_tree(selection=chosen)
        self.assertEqual(commands, [["scripts/ci-checks.py", "--snapshot-only", "--skip-python"],
                                    ["scripts/test-python.py", "--jobs", "4", "--pattern", "HookTests/*",
                                     "--pattern", "NotebookTests/*"]])

    def test_commit_with_shared_code_runs_the_full_python_suite(self):
        commands = self.run_tree(selection=hook_test_selection.Selection(python_full=True, python_suites=("HookTests",)))
        self.assertEqual(commands[1], ["scripts/test-python.py", "--jobs", "4"])

    def test_snapshot_borrows_head_history_only_for_commits(self):
        self.run_tree(selection=hook_test_selection.Selection())
        self.assertEqual(self.snapshot_arguments[1], {"head": "c" * 40})

    def test_failing_gates_stop_before_the_python_tests(self):
        @contextmanager
        def fake_snapshot(*arguments, **keywords):
            yield Path("/snapshot"), {}

        with patch.object(hook_support, "policy_errors", return_value=[]), patch.object(hook_support, "snapshot", fake_snapshot), \
                patch.object(hook_support, "current_head", return_value=None), \
                patch.object(hook_support.subprocess, "run", return_value=Mock(returncode=3)) as run:
            status = hook_support.check_tree(self.root, "t" * 40, selection=hook_test_selection.Selection(python_full=True))
        self.assertEqual((status, run.call_count), (3, 1))

    def test_push_hook_never_passes_a_selection(self):
        head, base = "a" * 40, "c" * 40
        data = f"refs/heads/a {head} refs/heads/a {base}\n".encode()
        with patch.object(hook_support, "chain_previous", return_value=0), patch.object(hook_support, "push_base", return_value=base), \
                patch.object(hook_support, "check_tree", return_value=0) as gates:
            self.assertEqual(hook_support.run_hook(self.root, "pre-push", [], data), 0)
        self.assertNotIn("selection", gates.call_args.kwargs)


class SwiftTestRunnerTests(RepositoryCase):
    def test_nothing_selected_runs_nothing_even_without_a_toolchain(self):
        nothing = hook_test_selection.Selection()
        with patch.object(hook_support.shutil, "which", return_value=None), patch.object(hook_support.subprocess, "run") as run:
            self.assertEqual(hook_support.run_swift_tests(self.root, nothing), 0)
        run.assert_not_called()
        self.assertFalse(nothing.runs_swift)

    def test_missing_toolchain_fails_rather_than_skipping(self):
        with patch.object(hook_support.shutil, "which", return_value=None), self.assertRaisesRegex(ValueError, "Swift toolchain"):
            hook_support.run_swift_tests(self.root, hook_test_selection.Selection(swift_suites=("BrowserCoreTests",)))

    def test_selected_suites_run_as_filters_in_the_working_tree(self):
        chosen = hook_test_selection.Selection(swift_suites=("BrowserAppTests", "BrowserCoreTests"))
        with patch.object(hook_support.shutil, "which", return_value="/usr/bin/swift"), \
                patch.object(hook_support, "unstaged_swift_inputs", return_value=[]), \
                patch.object(hook_support, "detached_environment", return_value={}), \
                patch.object(hook_support, "run_swift_command", return_value=4) as run:
            self.assertEqual(hook_support.run_swift_tests(self.root, chosen), 4)
        run.assert_called_once_with(["swift", "test", "--filter", r"^BrowserAppTests\.", "--filter", r"^BrowserCoreTests\.",
                                     "--skip", hook_support.ISOLATED_FOCUS_TEST,
                                     "--skip", hook_support.SERIAL_TIMING_FILTER], self.root, ANY)

    def test_focus_and_timing_tests_still_run_but_one_by_one_after_the_others(self):
        focus, timing = hook_support.ISOLATED_FOCUS_TEST, hook_support.SERIAL_TIMING_FILTER
        cases = (({"swift_full": True}, [focus, timing]), ({"swift_suites": ("BrowserAppTests",)}, [focus, timing]),
                 ({"swift_suites": ("BrowserCoreTests",)}, [timing]), ({"swift_suites": ("ShaarEngineABITests",)}, []))
        for chosen, separate in cases:
            with self.subTest(chosen=chosen):
                selection = hook_test_selection.Selection(**chosen)
                with patch.object(hook_support, "unstaged_swift_inputs", return_value=[]), \
                        patch.object(hook_support.shutil, "which", return_value="/usr/bin/swift"), \
                        patch.object(hook_support, "detached_environment", return_value={}), \
                        patch.object(hook_support, "run_swift_command", return_value=0) as run:
                    self.assertEqual(hook_support.run_swift_tests(self.root, selection), 0)
                main, *others = [call.args[0] for call in run.call_args_list]
                filters = [argument for name in separate for argument in ("--filter", name)]
                self.assertEqual(others, [["swift", "test", "--skip-build", "--no-parallel", *filters]] if separate else [])
                self.assertEqual([main[index + 1] for index, argument in enumerate(main) if argument == "--skip"], separate)

    def test_swift_runs_without_the_hook_git_environment(self):
        hook_environment = {"GIT_DIR": str(self.root / ".git"), "GIT_INDEX_FILE": str(self.root / ".git/index.lock"),
                            "GIT_PREFIX": "", "PATH": os.environ.get("PATH", "")}
        with patch.dict(hook_support.os.environ, hook_environment), \
                patch.object(hook_support.shutil, "which", return_value="/usr/bin/swift"), \
                patch.object(hook_support, "unstaged_swift_inputs", return_value=[]), \
                patch.object(hook_support, "run_swift_command", return_value=0) as run:
            hook_support.run_swift_tests(self.root, hook_test_selection.Selection(swift_suites=("ShaarEngineABITests",)))
        self.assertEqual(run.call_args.args[0], ["swift", "test", "--filter", r"^ShaarEngineABITests\."])
        environment = run.call_args.args[2]
        self.assertFalse({"GIT_DIR", "GIT_INDEX_FILE", "GIT_PREFIX"} & set(environment))
        self.assertEqual(environment["PATH"], hook_environment["PATH"])

    def test_swift_tests_wait_for_a_place_like_the_unit_stage(self):
        with patch.object(hook_support.shutil, "which", return_value="/usr/bin/swift"), \
                patch.object(hook_support, "unstaged_swift_inputs", return_value=[]), \
                patch.object(hook_support, "detached_environment", return_value={"PATH": "/usr/bin"}), \
                patch.object(hook_support, "run_swift_command", return_value=0) as run:
            hook_support.run_swift_tests(self.root, hook_test_selection.Selection(swift_full=True))
        for call in run.call_args_list:
            self.assertEqual(call.args[2], {"PATH": "/usr/bin", **hook_support.PARALLEL_SWIFT_TESTS})

    def test_shared_swift_change_runs_the_whole_swift_suite(self):
        with patch.object(hook_support.shutil, "which", return_value="/usr/bin/swift"), \
                patch.object(hook_support, "unstaged_swift_inputs", return_value=[]), \
                patch.object(hook_support, "detached_environment", return_value={}), \
                patch.object(hook_support, "run_swift_command", return_value=0) as run:
            hook_support.run_swift_tests(self.root, hook_test_selection.Selection(swift_full=True))
        self.assertEqual(run.call_args_list[0].args[0], [
            "swift", "test", "--skip", hook_support.ISOLATED_FOCUS_TEST, "--skip", hook_support.SERIAL_TIMING_FILTER])

    def test_unstaged_swift_edits_block_the_run(self):
        self.repository.commit("base", {"Sources/A.swift": "a\n", "Sources/B.swift": "b\n", "Tests/test_x.py": "x\n"})
        self.assertEqual(hook_support.unstaged_swift_inputs(self.root), [])
        self.repository.stage("Sources/A.swift", "staged edit\n")
        self.assertEqual(hook_support.unstaged_swift_inputs(self.root), [])
        (self.root / "Sources/A.swift").write_text("unstaged edit\n")
        (self.root / "Sources/New.swift").write_text("untracked\n")
        (self.root / "Tests/test_x.py").write_text("python edits do not matter\n")
        self.assertEqual(sorted(hook_support.unstaged_swift_inputs(self.root)), ["Sources/A.swift", "Sources/New.swift"])
        chosen = hook_test_selection.Selection(swift_suites=("BrowserCoreTests",))
        with patch.object(hook_support.shutil, "which", return_value="/usr/bin/swift"), \
                self.assertRaisesRegex(ValueError, "2 unstaged"):
            hook_support.run_swift_tests(self.root, chosen)

    def run_command(self, script: str) -> int:
        with patch("sys.stdout", new=io.StringIO()) as shown:
            status = hook_support.run_swift_command([sys.executable, "-c", script], self.root, dict(os.environ))
        self.assertIn("Test run started.", shown.getvalue())
        return status

    def test_a_test_process_that_ends_early_fails_although_its_code_is_zero(self):
        start = "print('◇ Test run started.')\n"
        end = "print('✔ Test run with 2 tests in 1 suite passed after 0.1 seconds.')\n"
        self.assertEqual(self.run_command(start + end + start + end), 0)
        for script in (start, start + end + start, start + start + end):
            with self.subTest(script=script), self.assertRaisesRegex(ValueError, "came to their end"):
                self.run_command(script)

    def test_a_failed_test_run_keeps_its_own_code(self):
        self.assertEqual(self.run_command("print('Test run started.'); raise SystemExit(3)"), 3)


class PushBaseTests(RepositoryCase):
    def test_pushing_a_descendant_of_the_remote_uses_the_remote_tip(self):
        remote = self.repository.commit("one", {"a.txt": "a"})
        head = self.repository.commit("two", {"b.txt": "b"})
        self.assertEqual(git_content.push_base(self.root, head, remote), remote)

    def test_new_branch_and_rewritten_branch_start_at_production(self):
        production = self.repository.commit("production", {"a.txt": "a"})
        self.repository.git("update-ref", "refs/remotes/origin/production", production)
        old_tip = self.repository.commit("old work", {"b.txt": "b"})
        rewritten = self.rewritten_commit(production)
        self.assertEqual(git_content.push_base(self.root, rewritten, old_tip), production)
        self.assertEqual(git_content.push_base(self.root, rewritten, "0" * 40), production)

    def rewritten_commit(self, parent: str) -> str:
        """A commit on another ref that is not a descendant of the old tip, as after a rebase."""
        stream = (b"commit refs/heads/rewritten\ncommitter Fixture <fixture" + AT.encode() + b"example.test> 1 +0000\n"
                  b"data 3\nnew\nfrom " + parent.encode() + b"\nM 100644 inline c.txt\ndata 1\nc\n")
        self.repository.git("fast-import", "--quiet", "--force", input=stream)
        return self.repository.git("rev-parse", "refs/heads/rewritten")

    def test_remote_tip_missing_locally_falls_back_to_production(self):
        production = self.repository.commit("production", {"a.txt": "a"})
        self.repository.git("update-ref", "refs/remotes/origin/production", production)
        head = self.repository.commit("work", {"b.txt": "b"})
        self.assertEqual(git_content.push_base(self.root, head, "d" * 40), production)


class CIRangeTests(RepositoryCase):
    def test_ci_requires_an_explicit_base(self):
        head = self.repository.commit("one", {"a.txt": "a"})
        with patch.dict(os.environ, {"GITHUB_ACTIONS": "true", "CI_HEAD_SHA": head}, clear=True), \
                self.assertRaisesRegex(ValueError, "CI_BASE_SHA"):
            git_content.ci_range(self.root)

    def test_environment_range_is_used_verbatim(self):
        base = self.repository.commit("one", {"a.txt": "a"})
        head = self.repository.commit("two", {"b.txt": "b"})
        with patch.dict(os.environ, {"GITHUB_ACTIONS": "true", "CI_HEAD_SHA": head, "CI_BASE_SHA": base}, clear=True):
            self.assertEqual(git_content.ci_range(self.root), (base, head))

    def test_local_range_starts_at_production(self):
        production = self.repository.commit("one", {"a.txt": "a"})
        self.repository.git("update-ref", "refs/remotes/origin/production", production)
        head = self.repository.commit("two", {"b.txt": "b"})
        with patch.dict(os.environ, {}, clear=True):
            self.assertEqual(git_content.ci_range(self.root), (production, head))


class GateRegistrationTests(unittest.TestCase):
    def gate_names(self, *flags: str) -> list[str]:
        checks = Mock(directory=Path("/reports"))
        checks.run.return_value = 0
        with patch.object(CI_CHECKS, "Commands", return_value=checks), patch.object(CI_CHECKS, "run_gitleaks"), \
                patch.object(sys, "argv", ["ci-checks.py", *flags]):
            CI_CHECKS.main()
        self.last_commands = {call.args[0]: call.args[1] for call in checks.run.call_args_list}
        return list(self.last_commands)

    def test_content_leaks_gate_runs_in_every_mode_that_checks_history(self):
        for flags in ((), ("--skip-python",), ("--docs-only",), ("--snapshot-only",)):
            with self.subTest(flags=flags):
                self.assertIn("content-leaks", self.gate_names(*flags))

    def test_snapshot_mode_defers_to_the_hook_and_other_modes_scan_history(self):
        self.gate_names("--snapshot-only")
        self.assertEqual(self.last_commands["content-leaks"][-1], "--tree-only")
        self.gate_names("--skip-python")
        self.assertEqual(self.last_commands["content-leaks"][1:], ["scripts/check-content-leaks.py"])

    def test_ci_workflows_run_the_shared_entrypoint_that_contains_the_gate(self):
        workflow = (ROOT / ".github/workflows/source-checks.yml").read_text()
        self.assertIn("scripts/ci-checks.py --skip-python", workflow)
        self.assertIn("scripts/ci-checks.py --docs-only", workflow)


class LeakCommandTests(RepositoryCase):
    def test_tree_only_mode_checks_nothing(self):
        with patch.object(sys, "argv", ["check-content-leaks.py", "--tree-only"]), patch("builtins.print"):
            self.assertEqual(LEAK_CLI.main(), 0)

    def test_range_mode_reports_findings_and_fails(self):
        with patch.object(sys, "argv", ["check-content-leaks.py"]), \
                patch.object(LEAK_CLI, "ci_range", return_value=("a" * 40, "b" * 40)), \
                patch.object(LEAK_CLI, "range_errors", return_value=["x.txt:1: email"]) as scan, \
                patch("sys.stderr", new=io.StringIO()) as stderr:
            self.assertEqual(LEAK_CLI.main(), 1)
        scan.assert_called_once_with(LEAK_CLI.ROOT, "a" * 40, "b" * 40)
        self.assertIn("x.txt:1: email", stderr.getvalue())

    def test_clean_range_passes(self):
        with patch.object(sys, "argv", ["check-content-leaks.py"]), \
                patch.object(LEAK_CLI, "ci_range", return_value=("a" * 40, "b" * 40)), \
                patch.object(LEAK_CLI, "range_errors", return_value=[]):
            self.assertEqual(LEAK_CLI.main(), 0)


if __name__ == "__main__":
    unittest.main()
