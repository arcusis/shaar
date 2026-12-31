# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The tree check finds what does not come from the pinned inputs."""

import importlib.util
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "scripts/check_engine_tree.py"
SPEC = importlib.util.spec_from_file_location("check_engine_tree", SCRIPT)
tree = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(tree)


def commit(directory: Path, files: dict[str, str]) -> None:
    subprocess.run(["git", "init", "-q", str(directory)], check=True)
    for name, text in files.items():
        path = directory / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    git = ["git", "-C", str(directory), "-c", "user.name=test", "-c",
           "user.email=test@example.com", "-c", "commit.gpgsign=false",
           "-c", "core.hooksPath=/dev/null"]
    subprocess.run([*git, "add", *files], check=True)
    subprocess.run([*git, "commit", "-qm", "pinned"], check=True)


class CheckEngineTreeTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.source = Path(temporary.name) / "src"
        self.scratch = Path(temporary.name) / "scratch"
        commit(self.source, {"a.cc": "a\n", "b.cc": "b\n", ".gitignore": "dep/\n"})
        commit(self.source / "dep", {"c.cc": "c\n"})
        self.directories = tree.checkouts(self.source, {"": "", "dep": "", "absent": ""})

    def problems(self) -> list[str]:
        changed = set().union(*(tree.changed_files(self.source, name)
                                for name in self.directories))
        return tree.differences(self.source, self.scratch, changed)

    def test_the_committed_files_are_taken_from_the_right_checkout(self):
        (self.source / "dep/c.cc").write_text("edited\n")
        tree.extract(self.source, self.directories, {"a.cc", "dep/c.cc", "gone.cc"}, self.scratch)
        self.assertEqual((self.scratch / "dep/c.cc").read_text(), "c\n")
        self.assertFalse((self.scratch / "gone.cc").exists())

    def test_a_tree_like_the_replay_passes(self):
        tree.extract(self.source, self.directories, {"a.cc", "dep/c.cc"}, self.scratch)
        for root in (self.source, self.scratch):
            (root / "a.cc").write_text("patched\n")
            (root / "new.cc").write_text("layer\n")
        self.assertEqual(self.problems(), [])

    def test_edits_by_hand_are_found(self):
        tree.extract(self.source, self.directories, {"a.cc"}, self.scratch)
        (self.source / "a.cc").write_text("by hand\n")
        (self.source / "dep/c.cc").write_text("by hand\n")
        (self.source / "extra.cc").write_text("by hand\n")
        (self.source / "b.cc").unlink()
        self.assertEqual(sorted(self.problems()), [
            "missing in the tree: b.cc",
            "not from the pinned inputs: dep/c.cc",
            "not from the pinned inputs: extra.cc",
            "other content: a.cc",
        ])


if __name__ == "__main__":
    unittest.main()
