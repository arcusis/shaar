# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Disposable Git repositories for hook tests, with commits written without any identity setting."""

import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import git_content

BRANCH = "refs/heads/main"
FIXTURE_COMMITTER = b"committer Fixture <fixture@example.test> 0 +0000\n"
ALLOWLIST_NAME = "scripts/leak-allowlist.json"


def data_block(value: bytes) -> bytes:
    return b"data %d\n" % len(value) + value + b"\n"


class TemporaryRepository:
    """A repository whose commits come from git fast-import with a literal fixture committer."""

    def __init__(self):
        self.directory = tempfile.TemporaryDirectory(prefix="shaar-hook-test-")
        self.root = Path(self.directory.name).resolve()
        git_content.git(self.root, "init", "--quiet", "--initial-branch=main")

    def cleanup(self):
        self.directory.cleanup()

    def git(self, *arguments: str, input=None) -> str:
        return git_content.git(self.root, *arguments, input=input).decode().strip()

    def stage(self, name: str, value: bytes | str = b"fixture\n") -> Path:
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(value.encode() if isinstance(value, str) else value)
        self.git("add", "--", name)
        return path

    def stage_allowlist(self, document: dict | None = None) -> None:
        """Stage the repository's real allowlist, or a replacement document."""
        text = json.dumps(document) if document is not None else (ROOT / ALLOWLIST_NAME).read_text()
        self.stage(ALLOWLIST_NAME, text)

    def commit(self, message: str, files: dict[str, bytes | str | None], *, author_email: str | None = None) -> str:
        """Append a commit to main that writes the files (None deletes one), then sync index and files to it."""
        author = f"author Fixture <{author_email}> 0 +0000\n".encode() if author_email else b""
        stream = b"commit " + BRANCH.encode() + b"\n" + author + FIXTURE_COMMITTER + data_block(message.encode())
        parent = self.head()
        if parent:
            stream += b"from " + parent.encode() + b"\n"
        for name, value in files.items():
            if value is None:
                stream += b"D " + name.encode() + b"\n"
            else:
                content = value.encode() if isinstance(value, str) else value
                stream += b"M 100644 inline " + name.encode() + b"\n" + data_block(content)
        self.git("fast-import", "--quiet", input=stream)
        self.git("read-tree", "--reset", BRANCH)
        self.git("checkout-index", "--all", "--force")
        return self.head()

    def head(self) -> str | None:
        try:
            return self.git("rev-parse", "--verify", "--quiet", BRANCH)
        except Exception:
            return None
