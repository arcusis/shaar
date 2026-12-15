# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import json
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import git_content
import leak_check
from repository_fixture import ALLOWLIST_NAME, TemporaryRepository

# Fixtures are assembled at run time so this file contains no literal personal data itself.
AT = "@"
USERS = "/" + "Users" + "/"
HOME = "/" + "home" + "/"
EMPTY_ALLOWLIST = {"version": 1, "ignored_paths": [], "allow": []}


def email(local: str, domain: str) -> str:
    return f"{local}{AT}{domain}"


def kinds(line: str) -> list[str]:
    return [match.kind for match in leak_check.line_matches(line)]


def allowlist(*, ignored=(), allow=()) -> leak_check.Allowlist:
    return leak_check.parse_allowlist(json.dumps({
        "version": 1,
        "ignored_paths": [{"path": path, "reason": "fixture"} for path in ignored],
        "allow": [dict(reason="fixture", **entry) for entry in allow],
    }))


def patch_for(path: str, *lines: str, header_suffix: str = "") -> bytes:
    body = "".join(f"+{line}\n" for line in lines)
    return (f"diff --git a/{path} b/{path}\n--- /dev/null\n+++ b/{path}{header_suffix}\n"
            f"@@ -0,0 +1,{len(lines)} @@\n{body}").encode()


class DetectionTests(unittest.TestCase):
    def test_personal_email_addresses_are_found(self):
        for line in (f"contact {email('alice', 'gmail.com')} today", f"<{email('bob.smith+tag', 'corp.example.org')}>",
                     f'"{email("first_last", "mail.co.uk")}"', f"mailto:{email('x', 'proton.me')}"):
            with self.subTest(line=line):
                self.assertEqual(kinds(line), ["email"])

    def test_email_lookalikes_are_not_addresses(self):
        for line in (f"icon{AT}2x.png", f"avatar{AT}3x.webp", f"pkg{AT}1.2.3", f"sharp-x64{AT}0.35.5",
                     f"dep{AT}1.0.0-beta.x", f"{AT}testable import Foo", f"{AT}types/node", "a @ b.com",
                     f"@objc func f(){AT}", f"name{AT}{AT}host"):
            with self.subTest(line=line):
                self.assertEqual(kinds(line), [])

    def test_home_directories_are_found_on_every_platform(self):
        for line in (f"open {USERS}alice/Library", f"path={HOME}bob/.config", "C:\\" + "Users\\carol\\Desktop",
                     "D:/" + "Users/dave/x", f"file://{USERS}erin/notes.txt"):
            with self.subTest(line=line):
                self.assertEqual(kinds(line), ["home-path"])

    def test_home_directory_lookalikes_are_not_found(self):
        for line in (f"{USERS}<name>/Library", f"{USERS}$USER/x", f"{USERS}*/Library", "Sources/Users/model.swift",
                     "build" + USERS + "x", "the Users folder", "/Users", f"{HOME}{{user}}/x"):
            with self.subTest(line=line):
                self.assertEqual(kinds(line), [])

    def test_machine_host_names_are_found(self):
        mac = "Alices-" + "MacBook-Pro"
        for line in (f"host {mac}", f"ssh me{AT}{mac}.local", "http://" + "build-box" + ".local:8080/x",
                     "nas-01" + ".home.arpa", "ssh://" + "printer" + ".lan/", "Bobs-" + "Mac-mini", "Studio-" + "iMac"):
            with self.subTest(line=line):
                self.assertIn("host", kinds(line))

    def test_host_lookalikes_are_not_found(self):
        for line in ("self.local.value", "state.internal", "localhost", "MacBook Pro", "the MacBook-Pro line",
                     "com.apple.internal.thing", "example.com", "app.local-storage"):
            with self.subTest(line=line):
                self.assertNotIn("host", kinds(line))

    def test_phone_numbers_are_found(self):
        for line in ("call +972" + " 54 123 4567", "tel:+1" + "-415-555-2671", "415" + "-555-2671", "415" + ".555.2671",
                     "(415)" + " 555-2671", "+44" + " 20 7946 0958"):
            with self.subTest(line=line):
                self.assertEqual(kinds(line), ["phone"])

    def test_phone_lookalikes_are_not_found(self):
        for line in ("2026-12-15", "v10.15.7-123-4567", "1.2.3.4", "M0 443L143 481 913 453 1060 404",
                     "123e4567-e89b-12d3-a456-426614174000", "build 20261215123456", "+1", "+12 3",
                     "(415) 555-0123", "415-555-0188", "ISBN 978-3-16-148410-0", "1700000000.123.4567"):
            with self.subTest(line=line):
                self.assertNotIn("phone", kinds(line))

    def test_long_lines_stay_linear(self):
        line = "a" * 400_000 + AT + "b" * 400_000
        self.assertEqual(leak_check.line_matches(line), [])


class AllowlistTests(unittest.TestCase):
    def test_reserved_domains_and_placeholders_are_allowed_by_the_reviewed_file(self):
        reviewed = leak_check.parse_allowlist((ROOT / ALLOWLIST_NAME).read_text())
        for line in (email("alex", "example.com"), email("a", "mail.example.org"), email("x", "corp.test"),
                     email("x", "bad.invalid"), email("x", "app.example"), email("x", "svc.localhost"),
                     email("12345+octocat", "users.noreply.github.com"), "ssh git" + AT + "github.com:org/repo.git",
                     USERS + "test/Library", "/" + "home/runner/work", USERS + "Shared/x"):
            with self.subTest(line=line):
                self.assertEqual([m for m in leak_check.line_matches(line) if not reviewed.allows(m, "any/file.txt")], [])

    def test_real_domains_are_not_allowed_by_the_reviewed_file(self):
        reviewed = leak_check.parse_allowlist((ROOT / ALLOWLIST_NAME).read_text())
        for line in (email("alice", "gmail.com"), email("alice", "arcusis.com"), USERS + "alice/x", HOME + "bob/x"):
            with self.subTest(line=line):
                matches = leak_check.line_matches(line)
                self.assertTrue(matches)
                self.assertFalse(any(reviewed.allows(match, "Sources/x.swift") for match in matches))

    def test_path_scoped_entry_applies_only_to_matching_files(self):
        scoped = allowlist(allow=[dict(kind="email", value=email("alex", "gmail.com"), paths=["Tests/*"])])
        match = leak_check.Match("email", email("Alex", "Gmail.com"))
        self.assertTrue(scoped.allows(match, "Tests/App/Router.swift"))
        self.assertFalse(scoped.allows(match, "Sources/Router.swift"))
        self.assertFalse(scoped.allows(match, None))

    def test_entry_kind_must_match(self):
        entries = allowlist(allow=[dict(kind="home-path", value="*")])
        self.assertFalse(entries.allows(leak_check.Match("email", email("a", "b.com")), "x"))
        self.assertTrue(entries.allows(leak_check.Match("home-path", USERS + "q"), "x"))

    def test_ignored_paths_skip_whole_files(self):
        ignored = allowlist(ignored=["ThirdParty/*"])
        patch = patch_for("ThirdParty/lib/AUTHORS", email("alice", "gmail.com"))
        self.assertEqual(leak_check.patch_findings(patch, ignored), [])
        self.assertEqual(len(leak_check.patch_findings(patch_for("Sources/AUTHORS", email("alice", "gmail.com")), ignored)), 1)

    def test_malformed_allowlists_are_rejected(self):
        entry = dict(kind="email", value="*", reason="fixture")
        bad = [
            "not json", "[]", json.dumps({"version": 2, "ignored_paths": [], "allow": []}),
            json.dumps({"version": 1, "ignored_paths": [], "allow": [], "extra": 1}),
            json.dumps({"version": 1, "ignored_paths": [], "allow": [{**entry, "reason": " "}]}),
            json.dumps({"version": 1, "ignored_paths": [], "allow": [{k: v for k, v in entry.items() if k != "reason"}]}),
            json.dumps({"version": 1, "ignored_paths": [], "allow": [{**entry, "kind": "ssn"}]}),
            json.dumps({"version": 1, "ignored_paths": [], "allow": [{**entry, "paths": "Tests/*"}]}),
            json.dumps({"version": 1, "ignored_paths": [], "allow": [{**entry, "other": 1}]}),
            json.dumps({"version": 1, "ignored_paths": [{"path": "x"}], "allow": []}),
            json.dumps({"version": 1, "ignored_paths": {}, "allow": []}),
        ]
        for text in bad:
            with self.subTest(text=text[:60]), self.assertRaises(ValueError):
                leak_check.parse_allowlist(text)

    def test_every_reviewed_entry_still_matches_a_tracked_file(self):
        document = json.loads((ROOT / ALLOWLIST_NAME).read_text())
        tracked = git_content.git(ROOT, "ls-files", "-z", "--cached", "--others", "--exclude-standard").decode().split("\0")
        globs = [item["path"] for item in document["ignored_paths"]]
        globs += [pattern for item in document["allow"] for pattern in item.get("paths", [])]
        for pattern in globs:
            with self.subTest(pattern=pattern):
                self.assertTrue(any(leak_check.fnmatch.fnmatchcase(name, pattern) for name in tracked))


class PatchTests(unittest.TestCase):
    def test_only_added_lines_are_scanned_with_new_line_numbers(self):
        leak = email("alice", "gmail.com")
        patch = (f"diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -3,2 +10,2 @@\n-{leak}\n"
                 f"+safe\n+{leak}\n").encode()
        self.assertEqual(list(leak_check.added_lines(patch)), [("a.txt", 10, "safe"), ("a.txt", 11, leak)])
        errors = leak_check.patch_findings(patch, allowlist())
        self.assertEqual(len(errors), 1)
        self.assertTrue(errors[0].startswith("a.txt:11: email"))

    def test_findings_never_print_the_matched_value(self):
        leak = email("alice", "gmail.com")
        error = leak_check.patch_findings(patch_for("a.txt", f"x {leak}"), allowlist())[0]
        self.assertNotIn("alice", error)
        self.assertNotIn("gmail", error)
        self.assertIn(f"{len(leak)} characters", error)

    def test_paths_with_spaces_quotes_and_unicode_are_read(self):
        # Git appends a tab to a header path containing a space and quotes paths containing a quote.
        self.assertEqual(list(leak_check.added_lines(patch_for("dir/file name.txt", "x", header_suffix="\t"))),
                         [("dir/file name.txt", 1, "x")])
        self.assertEqual(list(leak_check.added_lines(patch_for("naïve/ünï.txt", "x"))), [("naïve/ünï.txt", 1, "x")])
        quoted = b'diff --git "a/q\\"x" "b/q\\"x"\n+++ "b/q\\"x"\n@@ -0,0 +1 @@\n+line\n'
        self.assertEqual(list(leak_check.added_lines(quoted)), [('q"x', 1, "line")])

    def test_deleted_files_and_binary_patches_add_nothing(self):
        deleted = b"diff --git a/x b/x\n--- a/x\n+++ /dev/null\n@@ -1 +0,0 @@\n-" + email("a", "gmail.com").encode() + b"\n"
        binary = b"diff --git a/i.png b/i.png\nBinary files differ\n"
        self.assertEqual(list(leak_check.added_lines(deleted + binary)), [])

    def test_added_line_that_looks_like_a_file_header_is_still_content(self):
        patch = b"diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1,2 @@\n+++ b/other\n+x\n"
        self.assertEqual(list(leak_check.added_lines(patch)), [("a", 1, "++ b/other"), ("a", 2, "x")])


class RepositoryTests(unittest.TestCase):
    def setUp(self):
        self.repository = TemporaryRepository()
        self.addCleanup(self.repository.cleanup)
        self.root = self.repository.root

    def test_staged_leak_is_reported_and_clean_content_passes(self):
        self.repository.stage_allowlist()
        self.repository.stage("notes.txt", f"path {USERS}alice/x\n")
        errors = leak_check.staged_errors(self.root)
        self.assertEqual(len(errors), 1)
        self.assertTrue(errors[0].startswith("notes.txt:1: home-path"))
        self.repository.stage("notes.txt", f"path {USERS}test/x\nplain\n")
        self.assertEqual(leak_check.staged_errors(self.root), [])

    def test_staged_scan_reads_the_index_not_the_working_file(self):
        self.repository.stage_allowlist()
        path = self.repository.stage("notes.txt", f"{email('alice', 'gmail.com')}\n")
        path.write_text("sanitized\n")
        self.assertEqual(len(leak_check.staged_errors(self.root)), 1)

    def test_existing_violations_do_not_block_unrelated_changes(self):
        leak = f"{email('alice', 'gmail.com')} {USERS}alice\n"
        self.repository.commit("old", {ALLOWLIST_NAME: (ROOT / ALLOWLIST_NAME).read_text(), "old.txt": leak})
        self.repository.stage("unrelated.txt", "fine\n")
        self.assertEqual(leak_check.staged_errors(self.root), [])
        self.repository.stage("old.txt", leak + "more fine\n")
        self.assertEqual(leak_check.staged_errors(self.root), [])

    def test_removing_a_violation_is_allowed(self):
        self.repository.commit("old", {ALLOWLIST_NAME: (ROOT / ALLOWLIST_NAME).read_text(),
                                       "old.txt": f"{email('alice', 'gmail.com')}\n"})
        self.repository.stage("old.txt", "clean\n")
        self.assertEqual(leak_check.staged_errors(self.root), [])

    def test_staged_allowlist_entries_and_ignored_paths_apply(self):
        fixture = email("alice", "gmail.com")
        self.repository.stage_allowlist(EMPTY_ALLOWLIST)
        self.repository.stage("Tests/a.txt", fixture)
        self.assertEqual(len(leak_check.staged_errors(self.root)), 1)
        for document in (
            {"version": 1, "ignored_paths": [{"path": "Tests/*", "reason": "fixture"}], "allow": []},
            {"version": 1, "ignored_paths": [], "allow": [dict(kind="email", value=fixture, reason="fixture")]},
        ):
            self.repository.stage_allowlist(document)
            self.assertEqual(leak_check.staged_errors(self.root), [])

    def test_missing_or_invalid_allowlist_fails_closed(self):
        self.repository.stage("a.txt", "x")
        with self.assertRaisesRegex(ValueError, "missing"):
            leak_check.staged_errors(self.root)
        self.repository.stage(ALLOWLIST_NAME, "{")
        with self.assertRaisesRegex(ValueError, "not valid JSON"):
            leak_check.staged_errors(self.root)

    def test_range_scans_new_commits_only_including_content_added_then_removed(self):
        allowlist_text = (ROOT / ALLOWLIST_NAME).read_text()
        leak = f"{email('alice', 'gmail.com')}\n"
        base = self.repository.commit("old", {ALLOWLIST_NAME: allowlist_text, "old.txt": leak})
        self.repository.commit("add", {"new.txt": f"{USERS}alice/x\n"})
        head = self.repository.commit("remove", {"new.txt": None})
        errors = leak_check.range_errors(self.root, base, head)
        self.assertEqual(len(errors), 1)
        self.assertRegex(errors[0], r"^[0-9a-f]{12} new\.txt:1: home-path")
        self.assertEqual(leak_check.range_errors(self.root, head, head), [])

    def test_range_checks_every_commit_message(self):
        base = self.repository.commit("base", {ALLOWLIST_NAME: (ROOT / ALLOWLIST_NAME).read_text()})
        self.repository.commit("Add feature\n\nCo-Authored-By: Claude <" + email("noreply", "anthropic.com") + ">", {"a.txt": "a"})
        head = self.repository.commit("Fix it\n\nSee " + USERS + "alice/notes", {"b.txt": "b"})
        errors = leak_check.range_errors(self.root, base, head)
        self.assertEqual(len([e for e in errors if "message:3: AI attribution" in e]), 1)
        self.assertEqual(len([e for e in errors if "message:3: home-path" in e]), 1)
        self.assertTrue(any("email" in error for error in errors))

    def test_dependabot_messages_are_exempt_but_their_added_lines_are_not(self):
        base = self.repository.commit("base", {ALLOWLIST_NAME: (ROOT / ALLOWLIST_NAME).read_text()})
        quoted_notes = "Bump a dependency\n\nCo-authored-by: Copilot\nSee " + USERS + "alice/changelog\n"
        head = self.repository.commit(quoted_notes, {"lock.txt": f"{USERS}alice/x\n"},
                                      author_email=email("49699333+dependabot[bot]", "users.noreply.github.com"))
        errors = leak_check.range_errors(self.root, base, head)
        self.assertEqual(len(errors), 1)
        self.assertIn("lock.txt:1: home-path", errors[0])
        human = self.repository.commit(quoted_notes, {"other.txt": "fine\n"})
        self.assertTrue(any("message" in error for error in leak_check.range_errors(self.root, head, human)))

    def test_range_uses_the_head_allowlist(self):
        fixture = email("alice", "gmail.com")
        base = self.repository.commit("base", {ALLOWLIST_NAME: json.dumps(EMPTY_ALLOWLIST)})
        head = self.repository.commit("allow", {"a.txt": fixture, ALLOWLIST_NAME: json.dumps(
            {"version": 1, "ignored_paths": [], "allow": [dict(kind="email", value=fixture, reason="fixture")]})})
        self.assertEqual(leak_check.range_errors(self.root, base, head), [])


class MessageTests(unittest.TestCase):
    reviewed = leak_check.parse_allowlist((ROOT / ALLOWLIST_NAME).read_text())

    def errors(self, message: str, **options) -> list[str]:
        return leak_check.message_errors(message, "message", self.reviewed, **options)

    def test_ai_attribution_trailers_are_rejected(self):
        for trailer in ("Co-Authored-By: Claude <" + email("noreply", "anthropic.com") + ">",
                        "Co-authored-by: Claude Opus 4.5", "co-authored-by: ChatGPT", "Co-authored-by: GitHub Copilot",
                        "Co-authored-by: Codex", "Co-authored-by: Gemini <x>", "Co-authored-by: Cursor Agent",
                        "Signed-off-by: Grok", "Assisted-by: Claude Code", "Generated-by: OpenAI GPT-5",
                        "Co-authored-by: Devin AI", "Reviewed-by: an AI assistant"):
            with self.subTest(trailer=trailer):
                errors = self.errors(f"Subject\n\nBody\n\n{trailer}\n")
                self.assertTrue(any("AI attribution" in error and ":5:" in error for error in errors), errors)

    def test_generated_with_footers_are_rejected(self):
        for footer in ("Generated with Claude Code", "\U0001F916 Generated with [Claude Code](https://claude.com/claude-code)",
                       "generated by ChatGPT", "Generated with [a tool](https://example.com/tool)",
                       "Generated using Gemini"):
            with self.subTest(footer=footer):
                self.assertTrue(any("AI attribution" in error for error in self.errors(f"Subject\n\n{footer}\n")))

    def test_human_trailers_and_ordinary_wording_pass(self):
        for message in ("Subject\n\nCo-authored-by: Claude Dupont <" + email("claude", "example.org") + ">\n",
                        "Subject\n\nCo-authored-by: Maria Lopez <" + email("12345+maria", "users.noreply.github.com") + ">\n",
                        "Subject\n\nSigned-off-by: dependabot[bot] <" + email("support", "github.com") + ">\n",
                        "Render screenshots generated with the capture script\n",
                        "Subject\n\nGenerated with the localization compiler, not by hand.\n",
                        "Subject\n\nGenerated by the build plugin\n",
                        "Add Gemini-style gradients to the sidebar\n", "Fix cursor position after paste\n",
                        "Support OpenAI-compatible endpoints in the settings docs\n"):
            with self.subTest(message=message):
                self.assertEqual(self.errors(message), [])

    def test_personal_paths_emails_and_hosts_in_messages_are_rejected(self):
        for body in (USERS + "alice/Code", email("alice", "gmail.com"), "ran on Alices-" + "MacBook-Pro"):
            with self.subTest(body=body):
                self.assertEqual(len(self.errors(f"Subject\n\nSeen at {body} once\n")), 1)

    def test_placeholders_and_reserved_addresses_in_messages_pass(self):
        self.assertEqual(self.errors("Subject\n\nSee " + USERS + "test/x and " + email("a", "example.com") + "\n"), [])

    def test_phone_like_numbers_are_not_checked_in_messages(self):
        self.assertEqual(self.errors("Subject\n\nBuild 415" + "-555-2671\n"), [])

    def test_git_comment_and_scissors_lines_are_ignored_only_for_hook_messages(self):
        message = ("Subject\n\n# Co-authored-by: Claude\n# On branch " + USERS + "alice\n"
                   "# ------------------------ >8 ------------------------\n"
                   "diff --git a/x b/x\n+" + email("alice", "gmail.com") + "\n")
        self.assertEqual(self.errors(message, strip_comments=True), [])
        self.assertTrue(self.errors(message))

    def test_message_findings_never_print_the_matched_value(self):
        error = self.errors(f"Subject\n\n{USERS}alicia/x\n")[0]
        self.assertNotIn("alicia", error)


if __name__ == "__main__":
    unittest.main()
