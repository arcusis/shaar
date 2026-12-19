# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""No CI job may publish a raw memory dump: artifacts of this repository are public."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
GUARD = ROOT / "scripts/ci_withhold_dumps.py"
STEP = re.compile(r"^ +- (?=(?:name|uses|id|run|if):)", re.MULTILINE)
USES = re.compile(r"\buses: ([\w./-]+)")
# Named files of these types are written by our own scripts. Anything else needs the guard.
NAMED_FILE_SUFFIXES = {".json", ".csv", ".sarif"}
KNOWN_TRANSFERS = {
    "actions/upload-artifact", "actions/download-artifact", "actions/upload-pages-artifact",
    "github/codeql-action/upload-sarif",
}
# The Pages upload holds one file, downloaded from the public release.
PAGES_STEP = ("release.yml", "actions/upload-pages-artifact", "${{ runner.temp }}/pages")


def ci_files() -> list[Path]:
    return sorted([*(ROOT / ".github/workflows").glob("*.y*ml"), *(ROOT / ".github/actions").rglob("*.y*ml")])


def steps_of(text: str) -> list[str]:
    starts = [match.start() for match in STEP.finditer(text)]
    return [text[start:end] for start, end in zip(starts, [*starts[1:], len(text)])]


def upload_paths(step: str) -> list[str]:
    match = re.search(r"^( +)path:(.*)\n((?:\1 +.*\n?)*)", step, re.MULTILINE)
    if not match:
        return []
    inline = match[2].strip()
    return [line.strip() for line in match[3].splitlines()] if inline in ("|", ">", "|-") else [inline]


def is_upload(step: str) -> bool:
    action = USES.search(step)
    return bool(action) and action[1].endswith(("/upload-artifact", "/upload-pages-artifact"))


def guard_before(steps: list[str], index: int) -> str | None:
    """The guard, when only other uploads stand between it and this upload."""
    for step in reversed(steps[:index]):
        if "scripts/ci_withhold_dumps.py" in step:
            return step
        if not is_upload(step):
            return None
    return None


def unguarded_paths(name: str, text: str) -> list[str]:
    """Upload paths of a workflow that could carry a memory dump."""
    problems = []
    steps = steps_of(text)
    for index, step in enumerate(steps):
        if not is_upload(step):
            continue
        action, paths = USES.search(step)[1], upload_paths(step)
        if paths == [PAGES_STEP[2]] and (name, action) == PAGES_STEP[:2]:
            continue
        if paths and all("*" not in path and Path(path).suffix in NAMED_FILE_SUFFIXES for path in paths):
            continue
        guard = guard_before(steps, index)
        identifier = re.search(r"\bid: (\w+)", guard) if guard else None
        condition = re.search(r"\bif: (.*)", step)
        covered = (
            identifier and condition and paths
            and f"steps.{identifier[1]}.outcome == 'success'" in condition[1]
            and "||" not in condition[1] and "continue-on-error" not in guard
            and all(re.search(rf": {re.escape(path)}$", guard, re.MULTILINE) for path in paths)
        )
        if not covered:
            problems.append(f"{name}: {', '.join(paths) or 'unknown path'}")
    return problems


class PublishedMemoryDumpTests(unittest.TestCase):
    def test_every_upload_names_safe_files_or_runs_the_guard_first(self):
        uploads, problems = 0, []
        for path in ci_files():
            text = path.read_text(encoding="utf-8")
            uploads += sum(map(is_upload, steps_of(text)))
            # An upload the step parser does not see would escape the rule.
            self.assertEqual(len(re.findall(r"upload-(?:pages-)?artifact@", text)),
                             sum(map(is_upload, steps_of(text))), path)
            problems += unguarded_paths(path.name, text)
        self.assertGreater(uploads, 0)
        self.assertEqual(problems, [])

    def test_workflows_publish_only_through_upload_steps(self):
        for path in ci_files():
            text = path.read_text(encoding="utf-8")
            with self.subTest(workflow=path.name):
                self.assertNotRegex(text, r"gh release (?:upload|create)|\.dmp\b")
                for action in USES.findall(text):
                    if re.search(r"upload|artifact|release", action):
                        self.assertIn(action, KNOWN_TRANSFERS)

    def test_the_rule_finds_an_unguarded_or_bypassed_upload(self):
        upload = "actions/upload-artifact@sha\n        with:\n          path: build/evidence/\n"
        guard = ("      - id: withhold\n        env:\n          EVIDENCE: build/evidence/\n"
                 "        run: python3 scripts/ci_withhold_dumps.py \"$EVIDENCE\"\n")
        condition = "        if: steps.withhold.outcome == 'success'\n"
        good = f"{guard}      - name: Upload\n{condition}        uses: {upload}"
        self.assertEqual(unguarded_paths("a.yml", good), [])
        for broken in (
            f"      - uses: {upload}",
            good.replace(condition, "        if: always()\n"),
            good.replace("'success'", "'success' || always()"),
            good.replace("EVIDENCE: build/evidence/", "EVIDENCE: build/other/"),
            good.replace("      - name: Upload", "      - run: cp -R crash build/evidence\n      - name: Upload"),
            f"      - uses: {upload}".replace("build/evidence/", "build/evidence/*.json"),
            f"      - uses: {upload}".replace("build/evidence/", "build/crash.dmp"),
        ):
            with self.subTest(workflow=broken):
                self.assertEqual(len(unguarded_paths("a.yml", broken)), 1)

    def test_the_pages_upload_holds_only_the_appcast(self):
        text = (ROOT / ".github/workflows/release.yml").read_text(encoding="utf-8")
        written = re.findall(r"\$RUNNER_TEMP/pages(?:/[\w.]+)?", text)
        self.assertEqual(set(written), {"$RUNNER_TEMP/pages", "$RUNNER_TEMP/pages/appcast.xml"})


class WithholdDumpsTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.workspace = Path(temporary.name).resolve()
        self.evidence = self.workspace / "build/ci/localization"
        self.evidence.mkdir(parents=True)

    def write(self, name: str, content: bytes) -> Path:
        path = self.evidence / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        return path

    def run_guard(self, *arguments: str) -> subprocess.CompletedProcess:
        return subprocess.run([sys.executable, str(GUARD), *arguments], cwd=self.workspace,
                              capture_output=True, text=True, timeout=30, check=False)

    def files(self) -> list[str]:
        return sorted(str(path.relative_to(self.evidence)) for path in self.evidence.rglob("*")
                      if not path.is_dir() or path.is_symlink())

    def test_dumps_are_removed_by_name_and_by_content(self):
        secret = b"secret-stack-memory"
        mach_core = b"\xcf\xfa\xed\xfe" + bytes(8) + (4).to_bytes(4, "little") + secret
        elf_core = b"\x7fELF" + bytes(12) + (4).to_bytes(2, "little") + secret
        dumps = {
            "a.dmp": secret, "nested/B.DMP": secret, "renamed.log": b"MDMP" + secret,
            "core.1": mach_core, "core.2": elf_core, "app.ips": secret, "old.crash": secret,
            "Chromium/Crashpad/completed/dump.meta": secret,
        }
        for name, content in dumps.items():
            self.write(name, content)
        self.write("report.json", b"{}\n")
        self.write("helper", b"\xcf\xfa\xed\xfe" + bytes(8) + (2).to_bytes(4, "little"))
        os.utime(self.evidence / "a.dmp", (1_000_000_000, 1_000_000_000))
        completed = self.run_guard("build/ci/localization/", "")
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self.files(), ["helper", "report.json", "withheld-files.json"])
        record = (self.evidence / "withheld-files.json").read_text()
        self.assertNotIn("secret", record + completed.stdout)
        entries = {item["file"]: item for item in json.loads(record)}
        self.assertEqual(set(entries), set(dumps))
        self.assertEqual(entries["a.dmp"], {
            "file": "a.dmp", "reason": "raw crash file", "bytes": len(secret),
            "modifiedAt": "2001-09-09T01:46:40+00:00",
        })

    def test_links_are_removed_without_touching_their_target(self):
        outside = self.workspace / "profile"
        outside.mkdir()
        (outside / "owned.dmp").write_bytes(b"MDMP")
        (self.evidence / "linked-folder").symlink_to(outside)
        (self.evidence / "linked.log").symlink_to(outside / "owned.dmp")
        self.assertEqual(self.run_guard("build/ci/localization").returncode, 0)
        self.assertEqual(self.files(), ["withheld-files.json"])
        self.assertTrue((outside / "owned.dmp").is_file())

    def test_clean_or_missing_evidence_is_left_alone(self):
        self.write("report.json", b"{}\n")
        completed = self.run_guard("build/ci/localization", "build/ci/missing", "")
        self.assertEqual((completed.returncode, completed.stdout), (0, ""))
        self.assertEqual(self.files(), ["report.json"])

    def test_a_directory_outside_the_workspace_is_refused(self):
        for value in (".", "..", "/"):
            with self.subTest(value=value):
                self.assertNotEqual(self.run_guard(value).returncode, 0)


if __name__ == "__main__":
    unittest.main()
