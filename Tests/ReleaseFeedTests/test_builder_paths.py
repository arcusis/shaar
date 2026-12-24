# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]


class BuilderPathTests(unittest.TestCase):
    """The home folder of the builder must not be named anywhere in the app."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix="builder-paths-")
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve() / "builder"
        self.app = self.home / "Shaar.app"
        self.program = self.app / "Contents/MacOS/shaar"
        self.program.parent.mkdir(parents=True)

    def call(self, command):
        script = f'set -euo pipefail; source scripts/builder-paths.sh; {command} "$1"'
        return subprocess.run(["bash", "-c", script, "bash", str(self.app if "assert" in command else self.program)],
                              cwd=REPO, env=os.environ | {"HOME": str(self.home)}, capture_output=True, text=True)

    def build(self):
        """The linker writes the path of the object file only into the symbol table."""
        source, compiled = self.home / "main.c", self.home / "main.o"
        source.write_text("int main(void) { return 0; }\n")
        subprocess.run(["xcrun", "clang", "-g", "-c", str(source), "-o", str(compiled)], check=True)
        subprocess.run(["xcrun", "clang", str(compiled), "-o", str(self.program)], check=True)

    def test_a_path_in_the_symbol_table_is_found_and_stripped(self):
        self.build()
        self.assertNotIn(str(self.home), subprocess.run(
            ["strings", "-a", str(self.program)], capture_output=True, text=True, check=True).stdout)
        found = self.call("assert_no_builder_paths")
        self.assertEqual(found.returncode, 1)
        self.assertIn("Contents/MacOS/shaar", found.stderr)

        self.assertEqual(self.call("strip_debug_symbols").returncode, 0)
        self.assertEqual(self.call("assert_no_builder_paths").returncode, 0)

    def test_a_path_in_a_resource_is_found(self):
        (self.app / "Contents/Info.plist").write_text(f"{self.home}/project")
        self.assertEqual(self.call("assert_no_builder_paths").returncode, 1)

    def test_a_folder_of_any_user_is_found_but_not_in_the_published_vue_devtools(self):
        self.program.write_bytes(b"\0/Users/Shared\0/Users/\0/")
        published = self.app / "Contents/Resources/FrameworkDevTools/vue/background.js"
        published.parent.mkdir(parents=True)
        published.write_text("/Users/example/project")
        self.assertEqual(self.call("assert_no_builder_paths").returncode, 0)

        self.program.write_bytes(b"\0/Users/Shared/build/main.o\0")
        self.assertEqual(self.call("assert_no_builder_paths").returncode, 1)
        self.program.write_bytes(b"")
        published.write_text(f"{self.home}/project")
        self.assertEqual(self.call("assert_no_builder_paths").returncode, 1)

    def test_an_app_that_cannot_be_read_is_not_a_pass(self):
        self.program.parent.rmdir()
        self.app.joinpath("Contents").rmdir()
        self.app.rmdir()
        self.assertEqual(self.call("assert_no_builder_paths").returncode, 1)


if __name__ == "__main__":
    unittest.main()
