# Commit and push gates

Local hooks run the fast checks from [[CI_Pipeline]] against the exact staged snapshot or outgoing commits. Personal data, attribution, commit messages and test selection are in [[Content_Leak_Checks]].

## Installation

`.venv/bin/python scripts/install-hooks.py` installs the check tools, pinned by checksum, and hooks for this worktree only. Hooks that were there before are kept and run first. Git identity and global hooks are never changed.

## Validation scope

- **pre-commit** checks a temporary snapshot of the index, so partly staged files are judged as they will be committed.
- **pre-push** and CI check every outgoing commit, so a file or secret that was added and then removed is still caught.
- The sensitive-file check refuses private-key and environment files by name, files above 10 MiB, symbolic links that lead out, and objects it cannot read.
- Gitleaks reports are redacted, and inline allow comments do not bypass the scan. A local run scans tracked and new files, not ignored ones.

A missing tool, a missing CI base or unreadable input fails the check.

Related: [[Notebook_Maintenance]].
