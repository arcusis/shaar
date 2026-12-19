# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Repository-level security contract tests for Shaar AI agent control (#3999).

Protocol, CLI, and peer-verification behaviors are tested directly against Swift
implementations in ShaarAgentProtocolTests, ShaarCLITests, and BrowserAppTests.
This suite enforces repository packaging, CLI surface, and Mac App Store
exclusion invariants across Swift, Objective-C/C/C++, Package.swift, and release
scripts.
"""

from __future__ import annotations

import plistlib
import re
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
SOURCE_EXTENSIONS = {".swift", ".m", ".mm", ".c", ".cpp"}
UNIX_SOCKET_PATTERN = re.compile(
    r"\b(?:AF_UNIX|PF_UNIX|AF_LOCAL|PF_LOCAL)\b|NWEndpoint\.unix\b"
)
PREPROCESSOR_IF_RE = re.compile(r"^\s*#\s*if\s+(.*)$")
PREPROCESSOR_ELSEIF_RE = re.compile(r"^\s*#\s*elseif\s+(.*)$")
PREPROCESSOR_ELSE_RE = re.compile(r"^\s*#\s*else\b")
PREPROCESSOR_ENDIF_RE = re.compile(r"^\s*#\s*endif\b")


def strip_comments(source: str, *, nested_block_comments: bool) -> str:
    """Strip // and /* ... */ comments while preserving line numbers and strings."""
    out: list[str] = []
    i = 0
    n = len(source)
    while i < n:
        ch = source[i]
        # Triple-quoted Swift string literal
        if nested_block_comments and source[i : i + 3] == '"""':
            out.append('"""')
            i += 3
            while i < n:
                if source[i] == "\\" and i + 1 < n:
                    out.append(source[i : i + 2])
                    i += 2
                elif source[i : i + 3] == '"""':
                    out.append('"""')
                    i += 3
                    break
                else:
                    out.append(source[i])
                    i += 1
            continue
        # Single-line double-quoted string literal
        if ch == '"':
            out.append(ch)
            i += 1
            while i < n:
                c = source[i]
                out.append(c)
                i += 1
                if c == "\\" and i < n:
                    out.append(source[i])
                    i += 1
                elif c in ('"', "\n"):
                    break
            continue
        # Line comment
        if ch == "/" and i + 1 < n and source[i + 1] == "/":
            i += 2
            while i < n and source[i] != "\n":
                i += 1
            continue
        # Block comment
        if ch == "/" and i + 1 < n and source[i + 1] == "*":
            depth = 1
            i += 2
            while i < n and depth > 0:
                if nested_block_comments and source[i : i + 2] == "/*":
                    depth += 1
                    i += 2
                elif source[i : i + 2] == "*/":
                    depth -= 1
                    i += 2
                else:
                    out.append("\n" if source[i] == "\n" else " ")
                    i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _classify_swift_appstore_condition(expr: str) -> tuple[bool, bool]:
    """Return (excluded_from_appstore, appstore_branch_taken) for a Swift #if expr."""
    normalized = " ".join(expr.strip().split())
    if "||" not in normalized:
        clauses = [clause.strip() for clause in normalized.split("&&")]
        if any(
            re.fullmatch(r"!\s*\(?\s*SHAAR_APPSTORE\s*\)?", clause)
            for clause in clauses
        ):
            return True, False
    if re.fullmatch(r"\(?\s*SHAAR_APPSTORE\s*\)?", normalized):
        return False, True
    return False, False


def find_unguarded_unix_socket_lines(source: str, suffix: str) -> list[tuple[int, str]]:
    """Return (line_number, line_text) for Unix socket refs not compiled out under SHAAR_APPSTORE."""
    is_swift = suffix == ".swift"
    stripped = strip_comments(source, nested_block_comments=is_swift)
    violations: list[tuple[int, str]] = []
    # Stack frames for Swift conditional compilation: [excluded_under_mas, mas_branch_taken].
    stack: list[list[bool]] = []

    for line_no, line in enumerate(stripped.splitlines(), start=1):
        if is_swift:
            if match := PREPROCESSOR_IF_RE.match(line):
                excluded, taken = _classify_swift_appstore_condition(match.group(1))
                stack.append([excluded, taken])
                continue
            if match := PREPROCESSOR_ELSEIF_RE.match(line):
                if stack:
                    if stack[-1][1]:
                        stack[-1] = [True, True]
                    else:
                        excluded, taken = _classify_swift_appstore_condition(match.group(1))
                        stack[-1] = [excluded, taken]
                continue
            if PREPROCESSOR_ELSE_RE.match(line):
                if stack:
                    taken = stack[-1][1]
                    stack[-1] = [taken, taken]
                continue
            if PREPROCESSOR_ENDIF_RE.match(line):
                if stack:
                    stack.pop()
                continue

        excluded_under_mas = is_swift and any(frame[0] for frame in stack)
        if not excluded_under_mas and UNIX_SOCKET_PATTERN.search(line):
            violations.append((line_no, line.strip()))
    return violations


class CLISecurityContractTests(unittest.TestCase):
    def test_cli_argv_must_not_accept_secret_token_flags(self) -> None:
        forbidden_flags = ("--token", "--auth-token", "--bearer", "--secret", "--api-key")
        cli_sources = set((REPO / "Sources").rglob("*Agent*CLI*.swift")) | set(
            (REPO / "Sources").rglob("*ShaarCLI*.swift")
        )
        shaar_cli_dir = REPO / "Sources" / "ShaarCLI"
        if shaar_cli_dir.is_dir():
            cli_sources.update(shaar_cli_dir.rglob("*.swift"))
        self.assertTrue(cli_sources, "Expected ShaarCLI Swift sources to exist under Sources/")
        for source_file in sorted(cli_sources):
            text = source_file.read_text(encoding="utf-8")
            for flag in forbidden_flags:
                self.assertNotIn(
                    f'"{flag}"',
                    text,
                    f"{source_file} must not accept secret tokens via argv flag {flag}",
                )


class MacAppStoreExclusionContractTests(unittest.TestCase):
    def test_package_and_entitlements_maintain_mas_compile_and_sandbox_boundaries(self) -> None:
        package_swift = (REPO / "Package.swift").read_text(encoding="utf-8")
        mas_block_match = re.search(
            r"if\s+appStoreDistribution\s*\{(?P<body>[^}]*)\}",
            package_swift,
            re.DOTALL,
        )
        self.assertIsNotNone(mas_block_match, "Package.swift must contain an if appStoreDistribution block")
        mas_block = mas_block_match.group("body")
        self.assertIn('distributionSwiftSettings.append(.define("SHAAR_APPSTORE"))', mas_block)
        self.assertIn("cliTargets = []", mas_block)
        self.assertIn(
            'packageProducts = [.executable(name: "ArcusisBrowser", targets: ["Shaar"])]',
            mas_block,
        )
        self.assertNotIn('"shaar"', mas_block)
        self.assertNotIn('"ShaarCLI"', mas_block)

        distribution_channel = (
            REPO / "Sources/BrowserCore/DistributionChannel.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("#if SHAAR_APPSTORE", distribution_channel)
        self.assertIn("public var includesAIControl: Bool { self == .developerID }", distribution_channel)

        appstore_entitlements = plistlib.loads(
            (REPO / "Resources/Signing/AppStore.entitlements").read_bytes()
        )
        self.assertTrue(appstore_entitlements.get("com.apple.security.app-sandbox"))
        # App Store build has an application group for Chromium IPC, so App Sandbox alone
        # does NOT block Unix sockets in the group container — compile-time exclusion is mandatory.
        self.assertIn(
            "F9Z784RA6D.com.arcusis.browser",
            appstore_entitlements.get("com.apple.security.application-groups", []),
        )

    def test_release_appstore_script_enforces_appstore_channel_and_sandbox(self) -> None:
        script = (REPO / "scripts/release-appstore.sh").read_text(encoding="utf-8")
        self.assertIn("export SHAAR_DISTRIBUTION=appstore", script)
        self.assertIn("com.apple.security.app-sandbox", script)
        self.assertIn("unsupported_binaries=", script)
        self.assertIn('find "$app" -iname shaar -print -quit', script)
        self.assertIn("shaar must not be in the Mac App Store bundle", script)
        self.assertIn(
            'find "$app/Contents/MacOS" -mindepth 1 -maxdepth 1 ! -name ArcusisBrowser -print',
            script,
        )

    def test_agent_socket_listeners_are_gated_out_of_shaar_appstore(self) -> None:
        """All Unix-domain socket code compiled into App Store targets must be gated out."""
        shaar_cli_dir = (REPO / "Sources" / "ShaarCLI").resolve()
        scanned_files: list[Path] = []
        violations: list[str] = []

        for source_file in sorted((REPO / "Sources").rglob("*")):
            if not source_file.is_file() or source_file.suffix not in SOURCE_EXTENSIONS:
                continue
            # ShaarCLI is dropped as an entire target under SHAAR_DISTRIBUTION=appstore
            # (verified by test_package_and_entitlements_maintain_mas_compile_and_sandbox_boundaries).
            if source_file.resolve().is_relative_to(shaar_cli_dir):
                continue
            scanned_files.append(source_file)
            text = source_file.read_text(encoding="utf-8")
            for line_no, line_text in find_unguarded_unix_socket_lines(text, source_file.suffix):
                rel = source_file.relative_to(REPO)
                violations.append(f"{rel}:{line_no}: {line_text}")

        self.assertTrue(scanned_files, "Expected source files under Sources/ to scan")
        self.assertEqual(
            violations,
            [],
            "Unguarded Unix-domain socket references found in App Store-compiled sources:\n"
            + "\n".join(violations),
        )

    def test_unix_socket_guard_scanner_catches_unguarded_patterns(self) -> None:
        unguarded_swift = "\n".join(
            [
                "#if !SHAAR_APPSTORE",
                "let ok = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)",
                "#if os(macOS)",
                "let nestedOk = NWEndpoint.unix(path: p)",
                "#endif",
                "#else",
                "let leakedInElse = Darwin.socket(PF_UNIX, SOCK_STREAM, 0)",
                "#endif",
                "let leakedAfterEndif = Darwin.socket(AF_LOCAL, SOCK_STREAM, 0)",
                "let leakedPFLocal = PF_LOCAL",
                "let leakedNW = NWEndpoint.unix(path: p)",
                "// AF_UNIX in a line comment is ignored",
                "/* PF_UNIX /* nested AF_LOCAL */ in block comment is ignored */",
                "#if SHAAR_APPSTORE",
                "let mas = 1",
                "#else",
                "let okInAppStoreElse = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)",
                "#endif",
            ]
        )
        swift_hits = find_unguarded_unix_socket_lines(unguarded_swift, ".swift")
        self.assertEqual([line_no for line_no, _ in swift_hits], [7, 9, 10, 11])

        objc_source = "\n".join(
            [
                "// AF_UNIX comment",
                "#if !SHAAR_APPSTORE",
                "int fd = socket(AF_UNIX, SOCK_STREAM, 0);",
                "#endif",
            ]
        )
        # Package.swift does not define SHAAR_APPSTORE for C/C++/Obj-C targets,
        # so any non-comment Unix socket reference in .m/.mm/.c/.cpp is unguarded.
        for suffix in (".m", ".mm", ".c", ".cpp"):
            with self.subTest(suffix=suffix):
                self.assertEqual(
                    [line_no for line_no, _ in find_unguarded_unix_socket_lines(objc_source, suffix)],
                    [3],
                )


if __name__ == "__main__":
    unittest.main()
