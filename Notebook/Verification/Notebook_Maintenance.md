# Notebook maintenance

Update the notebook in the same pull request as a change to behavior or design, including tests, tooling and CI. A repair that restores documented behavior or corrects copy needs no new note. See [CONTRIBUTING](../../CONTRIBUTING.md).

## Authoring and navigation

1. Update the existing decision first. Give each new concept one `.md` file under `Notebook/` in the relevant domain. Choose a basename unique across the entire notebook, ignoring case.
2. Add a direct wiki link to the domain’s `_INDEX_*.md` and a relative Markdown link for GitHub readers. Keep every domain index reachable through index links from [the main hub](../_INDEX_Main.md). Links from ordinary notes cannot establish membership.
3. Resolve bare names such as `[[Project_State]]` across domains. Use `[[../Architecture/Project_State]]` for a relative path or `[[Notebook/Architecture/Project_State.md#Modules|Modules]]` for a vault-root path. Match case exactly. Update inbound references and relative links after every move.
4. Verify claims against source. Mark proposals and pending pull requests explicitly and link the relevant source. Retain the revision, configuration and scope of historical measurements. Identify fixture results separately from local verification.

## Validation

Run `.venv/bin/python scripts/check-notebook-links.py` from the repository root. The standard-library checker locates the vault relative to the script and accepts `--notebook <path>` for fixtures. It rejects missing indexes, symlinks in the vault or at its root or parent, duplicate filenames, orphan notes and unresolved wiki targets anywhere in the tree.

Comments, escaped markup, inline code and fenced examples do not establish links. The checker validates note names only. Review section anchors, Markdown destinations, prose accuracy and feature coverage separately.

Source checks run the checker after Python setup and before the Swift build. Run `Tests/NotebookTests/test_notebook_links.py` through `scripts/test-python.py` with `.venv/bin/python scripts/test-python.py --pattern 'NotebookTests/*'`.

See [[Project_State]] and [[Source_And_Native_Verification]].
