# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Personal-data and AI-attribution checks over new content and commit messages.

Only content a change adds is scanned: added lines of staged or committed diffs and the
messages of new commits. Existing history is never rescanned, so unrelated pushes are not
blocked. Findings print their location and length, never the matched value, because CI logs
of a public repository are public.
"""

from dataclasses import dataclass
import fnmatch
import json
import re
from pathlib import Path
import subprocess

from git_content import commit_id, git, object_id


ALLOWLIST_PATH = "scripts/leak-allowlist.json"
KINDS = ("email", "home-path", "host", "phone")
MESSAGE_KINDS = ("email", "home-path", "host")
DIFF_OPTIONS = ("--no-renames", "--no-ext-diff", "--no-textconv", "--no-color", "--unified=0",
                "--src-prefix=a/", "--dst-prefix=b/")

# Reserved file-extension look-alikes such as icon@2x.png are not addresses.
FILE_SUFFIXES = {
    "png", "jpg", "jpeg", "gif", "svg", "webp", "pdf", "ico", "icns", "heic", "tiff", "bmp",
    "json", "js", "css", "html", "swift", "py", "md", "txt", "plist", "xml", "yml", "yaml",
}
PRIVATE_SUFFIX = r"(?:local|lan|home\.arpa|internal|corp|intranet|localdomain)"
APPLE_MODEL = r"(?:MacBook(?:-(?:Pro|Air))?|Mac-(?:mini|Studio|Pro)|iMac(?:-Pro)?)"

EMAIL = re.compile(r"(?<![\w.%+-])[\w.%+-]+@((?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,})(?![\w-])")
HOME_PATH = re.compile(
    r"(?<![\w.-])(?:/(?:Users|home)/|[A-Za-z]:[\\/]+Users[\\/]+)[A-Za-z0-9._-]+")
HOSTS = (
    re.compile(rf"(?<![\w-])[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*-{APPLE_MODEL}(?![\w-])", re.I),
    re.compile(rf"(?<![\w.-])[a-z0-9]+(?:-[a-z0-9]+)+\.{PRIVATE_SUFFIX}(?![\w-])", re.I),
    re.compile(rf"(?:://|@)((?:[a-z0-9-]+\.)*[a-z0-9-]+\.{PRIVATE_SUFFIX})(?![\w-])", re.I),
)
INTERNATIONAL_PHONE = re.compile(
    r"(?<![\w+.-])\+\d{1,3}[\s.-]?\(?\d{1,4}\)?(?:[\s.-]?\d{2,4}){2,4}(?![\w-])")
NORTH_AMERICAN_PHONE = re.compile(
    r"(?<![\w.+-])(?:\(\d{3}\)\s?\d{3}[\s.-]\d{4}|\d{3}[.-]\d{3}[.-]\d{4})(?![\w-])")
FICTIONAL_PHONE = re.compile(r"555[\s.-]?01\d\d$")

AI_TOOL = re.compile(
    r"\bclaude(?:[\s-]+(?:code|opus|sonnet|haiku|ai|\d))|\banthropic\b|\bclaude\.ai\b"
    r"|\bopenai\b|\bchatgpt\b|\bgpt-?\d|\bcodex\b|\bcopilot\b|\bgemini\b|\bgrok\b"
    r"|\bcursor\s+agent\b|@cursor\.(?:com|sh)\b|\bwindsurf\b|\baider\b|\bdeepseek\b"
    r"|\bdevin(?:\.ai|-ai|\s+ai)\b|\bcody\s+ai\b|\bai\s+(?:assistant|agent|coding)\b",
    re.I)
TRAILER = re.compile(
    r"^\s*(co-authored-by|signed-off-by|reviewed-by|assisted-by|generated-by|authored-by"
    r"|created-by|tested-by|helped-by)\s*:(.*)$", re.I)
GENERATED_FOOTER = re.compile(r"^\W*generated\s+(?:with|by|using)\b(.*)$", re.I)
MARKDOWN_LINK = re.compile(r"\[[^\]]+\]\([^)]+\)")
SCISSORS = "# ------------------------ >8 ------------------------"
# Dependabot quotes upstream release notes in its messages; its added lines are still scanned.
DEPENDABOT_AUTHOR = "dependabot[bot]@users.noreply.github.com"

KEYS = {"version", "ignored_paths", "allow"}


@dataclass(frozen=True)
class Match:
    kind: str
    value: str


@dataclass(frozen=True)
class AllowEntry:
    kind: str
    value: str
    paths: tuple[str, ...]


@dataclass(frozen=True)
class Allowlist:
    ignored_paths: tuple[str, ...]
    entries: tuple[AllowEntry, ...]

    def ignores(self, path: str) -> bool:
        return any(fnmatch.fnmatchcase(path, pattern) for pattern in self.ignored_paths)

    def allows(self, match: Match, path: str | None) -> bool:
        value = match.value.lower().replace("\\", "/")
        for entry in self.entries:
            if entry.kind != match.kind or not fnmatch.fnmatchcase(value, entry.value.lower()):
                continue
            if not entry.paths or (path is not None and any(
                    fnmatch.fnmatchcase(path, pattern) for pattern in entry.paths)):
                return True
        return False


def parse_allowlist(text: str) -> Allowlist:
    try:
        document = json.loads(text)
    except json.JSONDecodeError as error:
        raise ValueError(f"{ALLOWLIST_PATH} is not valid JSON: {error}") from error
    if not isinstance(document, dict) or set(document) != KEYS or document["version"] != 1:
        raise ValueError(f"{ALLOWLIST_PATH} must be a version 1 object with {sorted(KEYS)}")
    ignored = tuple(parse_ignored(item) for item in list_of(document["ignored_paths"], "ignored_paths"))
    entries = tuple(parse_entry(item) for item in list_of(document["allow"], "allow"))
    return Allowlist(ignored, entries)


def list_of(value, name: str) -> list:
    if not isinstance(value, list):
        raise ValueError(f"{ALLOWLIST_PATH}: {name} must be a list")
    return value


def text_field(item: dict, name: str) -> str:
    value = item.get(name)
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"{ALLOWLIST_PATH}: every entry needs a non-empty {name}")
    return value


def parse_ignored(item) -> str:
    if not isinstance(item, dict) or set(item) != {"path", "reason"}:
        raise ValueError(f"{ALLOWLIST_PATH}: ignored_paths entries need exactly path and reason")
    text_field(item, "reason")
    return text_field(item, "path")


def parse_entry(item) -> AllowEntry:
    if not isinstance(item, dict) or not {"kind", "value", "reason"} <= set(item) \
            or set(item) - {"kind", "value", "reason", "paths"}:
        raise ValueError(f"{ALLOWLIST_PATH}: allow entries need kind, value, reason and optional paths")
    text_field(item, "reason")
    kind = text_field(item, "kind")
    if kind not in KINDS:
        raise ValueError(f"{ALLOWLIST_PATH}: unknown kind {kind!r}")
    paths = item.get("paths", [])
    if not isinstance(paths, list) or not all(isinstance(path, str) and path for path in paths):
        raise ValueError(f"{ALLOWLIST_PATH}: paths must be a list of non-empty globs")
    return AllowEntry(kind, text_field(item, "value"), tuple(paths))


def read_allowlist(root: Path, revision: str | None) -> Allowlist:
    """Read the allowlist from the content being judged: a tree or commit, or the index when None."""
    reference = f"{object_id(revision)}:{ALLOWLIST_PATH}" if revision else f":{ALLOWLIST_PATH}"
    try:
        return parse_allowlist(git(root, "show", reference).decode("utf-8"))
    except subprocess.CalledProcessError as error:
        raise ValueError(f"{ALLOWLIST_PATH} is missing from the checked content") from error


def plausible_email(domain: str) -> bool:
    labels = domain.lower().split(".")
    first = labels[0]
    return (any(character.isalpha() for character in first) and not re.fullmatch(r"\d+x", first)
            and labels[-1] not in FILE_SUFFIXES)


def phone_matches(line: str) -> list[Match]:
    found = []
    for pattern in (INTERNATIONAL_PHONE, NORTH_AMERICAN_PHONE):
        for match in pattern.finditer(line):
            digits = re.sub(r"\D", "", match[0])
            if 8 <= len(digits) <= 15 and not FICTIONAL_PHONE.search(match[0]):
                found.append(Match("phone", match[0]))
    return found


def host_matches(line: str) -> list[Match]:
    return [Match("host", match[match.lastindex or 0]) for pattern in HOSTS
            for match in pattern.finditer(line)]


def line_matches(line: str, kinds: tuple[str, ...] = KINDS) -> list[Match]:
    found = []
    if "email" in kinds and "@" in line:
        found += [Match("email", match[0]) for match in EMAIL.finditer(line)
                  if plausible_email(match[1])]
    if "home-path" in kinds:
        found += [Match("home-path", match[0]) for match in HOME_PATH.finditer(line)]
    if "host" in kinds:
        found += host_matches(line)
    if "phone" in kinds:
        found += phone_matches(line)
    return list(dict.fromkeys(found))


def describe(match: Match, location: str) -> str:
    return (f"{location}: {match.kind} ({len(match.value)} characters). Remove it, or add a reviewed "
            f"entry to {ALLOWLIST_PATH} if it is a public fixture")


def text_findings(text: str, location: str, allowlist: Allowlist, kinds: tuple[str, ...],
                  *, path: str | None = None) -> list[str]:
    errors = []
    for number, line in enumerate(text.splitlines(), 1):
        errors += [describe(match, f"{location}:{number}") for match in line_matches(line, kinds)
                   if not allowlist.allows(match, path)]
    return errors


def unquote_path(raw: str) -> str:
    if not raw.startswith('"'):
        return raw.rstrip("\t")
    escapes = {"t": "\t", "n": "\n", "r": "\r", '"': '"', "\\": "\\"}
    return re.sub(r'\\([tnr"\\]|[0-7]{3})',
                  lambda match: escapes.get(match[1]) or chr(int(match[1], 8)), raw[1:-1])


def added_lines(patch: bytes):
    """Yield (path, line number, text) for every line a unified zero-context diff adds."""
    path, number, in_hunk = None, 0, False
    for raw in patch.decode("utf-8", errors="replace").split("\n"):
        if raw.startswith("diff --git "):
            path, in_hunk = None, False
        elif not in_hunk and raw.startswith("+++ "):
            target = raw[4:]
            path = None if target == "/dev/null" else unquote_path(target).removeprefix("b/")
        elif raw.startswith("@@ "):
            in_hunk = True
            number = int(re.search(r"\+(\d+)", raw)[1]) - 1
        elif in_hunk and raw.startswith("+") and path is not None:
            number += 1
            yield path, number, raw[1:]


def patch_findings(patch: bytes, allowlist: Allowlist, label: str = "") -> list[str]:
    errors = []
    for path, number, line in added_lines(patch):
        if allowlist.ignores(path):
            continue
        errors += [describe(match, f"{label}{path}:{number}") for match in line_matches(line)
                   if not allowlist.allows(match, path)]
    return errors


def strip_message_comments(text: str) -> str:
    kept = []
    for line in text.splitlines():
        if line == SCISSORS:
            break
        if not line.startswith("#"):
            kept.append(line)
    return "\n".join(kept)


def attribution_findings(message: str, location: str) -> list[str]:
    errors = []
    for number, line in enumerate(message.splitlines(), 1):
        trailer = TRAILER.match(line)
        footer = GENERATED_FOOTER.match(line)
        names_tool = bool(trailer and AI_TOOL.search(trailer[2]))
        generated = bool(footer and (AI_TOOL.search(footer[1]) or MARKDOWN_LINK.search(footer[1])))
        if names_tool or generated:
            errors.append(f"{location}:{number}: AI attribution is not allowed in commit messages")
    return errors


def message_errors(message: str, location: str, allowlist: Allowlist, *,
                   strip_comments: bool = False) -> list[str]:
    text = strip_message_comments(message) if strip_comments else message
    return attribution_findings(text, location) + text_findings(text, location, allowlist, MESSAGE_KINDS)


def diff_patch(root: Path, *arguments: str) -> bytes:
    return git(root, "-c", "core.quotePath=false", *arguments)


def staged_errors(root: Path) -> list[str]:
    """Check lines the index adds relative to HEAD, using the staged allowlist."""
    allowlist = read_allowlist(root, None)
    return patch_findings(diff_patch(root, "diff", "--cached", *DIFF_OPTIONS), allowlist)


def commit_errors(root: Path, commits: list[str], allowlist: Allowlist) -> list[str]:
    errors = []
    for revision in commits:
        label = f"{commit_id(root, revision)[:12]} "
        author, message = git(root, "show", "--no-patch", "--format=%ae%x00%B", revision).decode(
            "utf-8", errors="replace").split("\0", 1)
        if not author.lower().endswith(DEPENDABOT_AUTHOR):
            errors += message_errors(message, f"{label}message", allowlist)
        errors += patch_findings(
            diff_patch(root, "diff-tree", "--root", "--no-commit-id", "-r", "-p", *DIFF_OPTIONS, revision), allowlist, label)
    return errors


def range_errors(root: Path, base: str, head: str) -> list[str]:
    """Check every new commit in base..head; the allowlist comes from the head tree."""
    commits = git(root, "rev-list", "--reverse", f"{object_id(base)}..{object_id(head)}").decode().split()
    return commit_errors(root, commits, read_allowlist(root, head))
