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
SOURCE_EXTENSIONS = {
    ".swift",
    ".m",
    ".mm",
    ".c",
    ".cc",
    ".cpp",
    ".cxx",
    ".h",
    ".hh",
    ".hpp",
    ".hxx",
    ".inc",
}
UNIX_SOCKET_PATTERN = re.compile(
    r"\b(?:AF_UNIX|PF_UNIX|AF_LOCAL|PF_LOCAL|nw_endpoint_create_unix|sockaddr_un|SUN_LEN)\b|NWEndpoint\.unix\b"
)
PREPROCESSOR_IF_RE = re.compile(r"^\s*#\s*if\s+(.*)$")
PREPROCESSOR_ELSEIF_RE = re.compile(r"^\s*#\s*elseif\s+(.*)$")
PREPROCESSOR_ELSE_RE = re.compile(r"^\s*#\s*else\b")
PREPROCESSOR_ENDIF_RE = re.compile(r"^\s*#\s*endif\b")
CPP_RAW_STRING_START_RE = re.compile(r'(?:u8|u|U|L)?R"([^\s()\\]{0,16})\(')


def _blank_preserving_newlines(text: str) -> str:
    return "".join("\n" if c == "\n" else " " for c in text)


def _is_cpp_digit_separator(source: str, quote_index: int) -> bool:
    if quote_index == 0 or quote_index + 1 >= len(source):
        return False
    if source[quote_index + 1] not in "0123456789abcdefABCDEF":
        return False
    j = quote_index - 1
    while j >= 0 and (source[j].isalnum() or source[j] in "_'"):
        j -= 1
    token_start = j + 1
    return token_start < quote_index and source[token_start].isdigit()


def _scan_source(
    source: str,
    start: int,
    *,
    nested_block_comments: bool,
    stop_at_rparen: bool,
) -> tuple[str, int]:
    """Strip comments and blank string/char literal contents while preserving newlines."""
    out: list[str] = []
    i = start
    n = len(source)
    paren_depth = 1 if stop_at_rparen else 0

    while i < n:
        ch = source[i]

        if stop_at_rparen:
            if ch == "(":
                paren_depth += 1
                out.append(ch)
                i += 1
                continue
            if ch == ")":
                paren_depth -= 1
                out.append(ch)
                i += 1
                if paren_depth == 0:
                    return "".join(out), i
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
            out.append("  ")
            while i < n and depth > 0:
                if nested_block_comments and source[i : i + 2] == "/*":
                    depth += 1
                    out.append("  ")
                    i += 2
                elif source[i : i + 2] == "*/":
                    depth -= 1
                    out.append("  ")
                    i += 2
                else:
                    out.append("\n" if source[i] == "\n" else " ")
                    i += 1
            continue

        if nested_block_comments:
            # Swift string literals: #*"..."#* and #*"""..."""#* with \(...) / \#...(...) interpolations.
            if ch in ('#', '"'):
                hash_count = 0
                while i + hash_count < n and source[i + hash_count] == "#":
                    hash_count += 1
                quote_pos = i + hash_count
                if quote_pos < n and source[quote_pos] == '"':
                    multiline = source[quote_pos : quote_pos + 3] == '"""'
                    open_len = hash_count + (3 if multiline else 1)
                    out.append(" " * open_len)
                    i += open_len
                    closing = ('"""' if multiline else '"') + ("#" * hash_count)
                    esc = "\\" + ("#" * hash_count)
                    interp = esc + "("
                    while i < n:
                        if source.startswith(closing, i):
                            out.append(" " * len(closing))
                            i += len(closing)
                            break
                        if source.startswith(interp, i):
                            out.append(" " * len(esc))
                            out.append("(")
                            i += len(interp)
                            inner, i = _scan_source(
                                source,
                                i,
                                nested_block_comments=True,
                                stop_at_rparen=True,
                            )
                            out.append(inner)
                            continue
                        if source.startswith(esc, i) and i + len(esc) < n:
                            chunk = source[i : i + len(esc) + 1]
                            out.append(_blank_preserving_newlines(chunk))
                            i += len(chunk)
                            continue
                        if not multiline and source[i] == "\n":
                            out.append("\n")
                            i += 1
                            break
                        out.append("\n" if source[i] == "\n" else " ")
                        i += 1
                    continue
        else:
            # C++ raw string literal: [u8|u|U|L]?R"d(...)d"
            if ch in ("R", "u", "U", "L") and (
                i == 0 or not (source[i - 1].isalnum() or source[i - 1] == "_")
            ):
                raw_match = CPP_RAW_STRING_START_RE.match(source, i)
                if raw_match:
                    delim = raw_match.group(1)
                    closing = f'){delim}"'
                    out.append(" " * (raw_match.end() - i))
                    i = raw_match.end()
                    while i < n and not source.startswith(closing, i):
                        out.append("\n" if source[i] == "\n" else " ")
                        i += 1
                    if source.startswith(closing, i):
                        out.append(" " * len(closing))
                        i += len(closing)
                    continue

            # C/C++/Obj-C double-quoted string literal
            if ch == '"':
                out.append(" ")
                i += 1
                while i < n:
                    c = source[i]
                    if c == "\\" and i + 1 < n:
                        out.append(" ")
                        out.append("\n" if source[i + 1] == "\n" else " ")
                        i += 2
                    elif c == '"':
                        out.append(" ")
                        i += 1
                        break
                    elif c == "\n":
                        out.append("\n")
                        i += 1
                        break
                    else:
                        out.append(" ")
                        i += 1
                continue

            # C/C++/Obj-C character literal (skipping C++14 numeric digit separators)
            if ch == "'" and not _is_cpp_digit_separator(source, i):
                out.append(" ")
                i += 1
                while i < n:
                    c = source[i]
                    if c == "\\" and i + 1 < n:
                        out.append(" ")
                        out.append("\n" if source[i + 1] == "\n" else " ")
                        i += 2
                    elif c == "'":
                        out.append(" ")
                        i += 1
                        break
                    elif c == "\n":
                        out.append("\n")
                        i += 1
                        break
                    else:
                        out.append(" ")
                        i += 1
                continue

        out.append(ch)
        i += 1

    return "".join(out), i


def strip_comments(source: str, *, nested_block_comments: bool) -> str:
    """Strip comments and blank string/char literal contents while preserving line numbers."""
    stripped, _ = _scan_source(
        source,
        0,
        nested_block_comments=nested_block_comments,
        stop_at_rparen=False,
    )
    return stripped


class _SwiftConditionParser:
    """Recursive-descent parser evaluating Swift #if conditions with SHAAR_APPSTORE=True."""

    def __init__(self, expr: str) -> None:
        self.expr = expr
        self.i = 0
        self.n = len(expr)

    def _skip_ws(self) -> None:
        while self.i < self.n and self.expr[self.i].isspace():
            self.i += 1

    def parse(self) -> bool | None:
        val = self._parse_or()
        self._skip_ws()
        if self.i != self.n:
            raise ValueError(f"Unexpected trailing token at {self.i}")
        return val

    def _parse_or(self) -> bool | None:
        left = self._parse_and()
        while True:
            self._skip_ws()
            if self.expr[self.i : self.i + 2] == "||":
                self.i += 2
                right = self._parse_and()
                if left is True or right is True:
                    left = True
                elif left is False and right is False:
                    left = False
                else:
                    left = None
            else:
                return left

    def _parse_and(self) -> bool | None:
        left = self._parse_not()
        while True:
            self._skip_ws()
            if self.expr[self.i : self.i + 2] == "&&":
                self.i += 2
                right = self._parse_not()
                if left is False or right is False:
                    left = False
                elif left is True and right is True:
                    left = True
                else:
                    left = None
            else:
                return left

    def _parse_not(self) -> bool | None:
        self._skip_ws()
        if self.i < self.n and self.expr[self.i] == "!":
            self.i += 1
            val = self._parse_not()
            return None if val is None else (not val)
        return self._parse_primary()

    def _parse_primary(self) -> bool | None:
        self._skip_ws()
        if self.i >= self.n:
            raise ValueError("Unexpected end of expression")
        if self.expr[self.i] == "(":
            self.i += 1
            val = self._parse_or()
            self._skip_ws()
            if self.i >= self.n or self.expr[self.i] != ")":
                raise ValueError("Missing closing parenthesis")
            self.i += 1
            return val
        if self.expr[self.i].isalpha() or self.expr[self.i] == "_":
            start = self.i
            while self.i < self.n and (self.expr[self.i].isalnum() or self.expr[self.i] == "_"):
                self.i += 1
            ident = self.expr[start : self.i]
            self._skip_ws()
            if self.i < self.n and self.expr[self.i] == "(":
                # Platform/compiler condition such as os(macOS), swift(>=6.0), canImport(AppKit).
                depth = 1
                self.i += 1
                while self.i < self.n and depth > 0:
                    if self.expr[self.i] == "(":
                        depth += 1
                    elif self.expr[self.i] == ")":
                        depth -= 1
                    self.i += 1
                if depth != 0:
                    raise ValueError("Unclosed platform condition arguments")
                return None
            if ident in ("SHAAR_APPSTORE", "true"):
                return True
            if ident == "false":
                return False
            return None
        raise ValueError(f"Unexpected character {self.expr[self.i]!r}")


def _classify_swift_appstore_condition(expr: str) -> tuple[bool, bool]:
    """Return (excluded_from_appstore, appstore_branch_taken) for a Swift #if expr."""
    try:
        val = _SwiftConditionParser(expr).parse()
    except ValueError:
        return False, False
    if val is False:
        return True, False
    if val is True:
        return False, True
    return False, False


def _parse_package_swift_targets(package_swift: str) -> tuple[list[str], dict[str, str]]:
    """Extract appDependencies and each .target/.executableTarget argument body from Package.swift."""
    # Remove only comments (keep string literals) so target names and dependency names remain intact.
    no_comments_chars: list[str] = []
    i = 0
    n = len(package_swift)
    while i < n:
        if package_swift[i : i + 2] == "//":
            while i < n and package_swift[i] != "\n":
                i += 1
            continue
        if package_swift[i : i + 2] == "/*":
            depth = 1
            i += 2
            while i < n and depth > 0:
                if package_swift[i : i + 2] == "/*":
                    depth += 1
                    i += 2
                elif package_swift[i : i + 2] == "*/":
                    depth -= 1
                    i += 2
                else:
                    i += 1
            continue
        no_comments_chars.append(package_swift[i])
        i += 1
    cleaned = "".join(no_comments_chars)

    app_deps_match = re.search(
        r"let\s+appDependencies\s*:\s*\[Target\.Dependency\]\s*=\s*\[([^\]]*)\]",
        cleaned,
        re.DOTALL,
    )
    app_deps = re.findall(r'"([^"]+)"', app_deps_match.group(1)) if app_deps_match else []

    targets: dict[str, str] = {}
    for match in re.finditer(r"\.(?:executableTarget|target)\s*\(", cleaned):
        depth = 1
        pos = match.end()
        while pos < len(cleaned) and depth > 0:
            if cleaned[pos] == "(":
                depth += 1
            elif cleaned[pos] == ")":
                depth -= 1
            pos += 1
        body = cleaned[match.end() : pos - 1]
        name_match = re.search(r'\bname\s*:\s*"([^"]+)"', body)
        if name_match:
            targets[name_match.group(1)] = body
    return app_deps, targets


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
        self.assertLess(
            mas_block_match.end(),
            package_swift.index("let package = Package("),
            "distributionSwiftSettings must be populated before Package(...) targets evaluate it",
        )

        app_deps, targets = _parse_package_swift_targets(package_swift)
        self.assertIn("Shaar", targets)
        self.assertIn("ArcusisBrowser", targets)

        # Walk all targets transitively compiled into Shaar / ArcusisBrowser (plus ShaarAgentProtocol).
        closure: set[str] = set()
        queue = ["Shaar", "ArcusisBrowser", "ShaarAgentProtocol"]
        while queue:
            target_name = queue.pop()
            if target_name in closure or target_name not in targets:
                continue
            closure.add(target_name)
            body = targets[target_name]
            dep_match = re.search(r"\bdependencies\s*:\s*([^,\n]+|\[[^\]]*\])", body, re.DOTALL)
            if dep_match:
                dep_expr = dep_match.group(1)
                if "appDependencies" in dep_expr:
                    queue.extend(app_deps)
                queue.extend(re.findall(r'"([^"]+)"', dep_expr))

        swift_app_targets = {
            name
            for name in closure
            if (REPO / "Sources" / name).is_dir()
            and any((REPO / "Sources" / name).rglob("*.swift"))
        }
        self.assertTrue(
            {"Shaar", "ArcusisBrowser", "BrowserCore", "ShaarEngineABI", "ShaarAgentProtocol"}.issubset(
                swift_app_targets
            ),
            f"Unexpected Swift target closure compiled into Shaar/ArcusisBrowser: {sorted(swift_app_targets)}",
        )
        for target_name in sorted(swift_app_targets):
            with self.subTest(target=target_name):
                self.assertRegex(
                    targets[target_name],
                    r"\bswiftSettings\s*:\s*distributionSwiftSettings\b",
                    f"Swift target {target_name} compiled into Shaar/ArcusisBrowser must include "
                    "swiftSettings: distributionSwiftSettings so #if SHAAR_APPSTORE takes effect",
                )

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
        # Package.swift does not define SHAAR_APPSTORE for C/C++/Obj-C targets or headers,
        # so any non-comment Unix socket reference in C-family sources and headers is unguarded.
        for suffix in (".m", ".mm", ".c", ".cc", ".cpp", ".cxx", ".h", ".hh", ".hpp", ".hxx", ".inc"):
            self.assertIn(suffix, SOURCE_EXTENSIONS)
            with self.subTest(suffix=suffix):
                self.assertEqual(
                    [line_no for line_no, _ in find_unguarded_unix_socket_lines(objc_source, suffix)],
                    [3],
                )

        # Expanded Unix socket API/type/macro identifiers must be detected.
        expanded_c = "\n".join(
            [
                "struct sockaddr_un addr;",
                "size_t len = SUN_LEN(&addr);",
                "nw_endpoint_t ep = nw_endpoint_create_unix(path);",
            ]
        )
        self.assertEqual(
            [line_no for line_no, _ in find_unguarded_unix_socket_lines(expanded_c, ".h")],
            [1, 2, 3],
        )

    def test_unix_socket_guard_scanner_defeats_raw_string_char_and_interpolation_bypasses(self) -> None:
        swift_bypass = "\n".join(
            [
                'let okLiteral = "AF_UNIX is disabled"',
                'let rawEscapeBypass = #"trailing backslash \\"# + String(Darwin.socket(AF_UNIX, SOCK_STREAM, 0))',
                'let multiHashBypass = ##"inner "# and \\"## + String(PF_UNIX)',
                'let interpBypass = "fd=\\(Darwin.socket(AF_LOCAL, SOCK_STREAM, 0))"',
                'let rawInterpBypass = #"ep=\\#(NWEndpoint.unix(path: p))"#',
                'let nestedStringInterp = "\\(")" + "\\(nw_endpoint_create_unix(p))")"',
                'let commentInInterp = "\\( /* ) */ sockaddr_un() )"',
                'let fakeDirective = #"""',
                "#if !SHAAR_APPSTORE",
                '"""#',
                "let leakedAfterFakeDirective = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)",
                'let fakeEndif = """',
                "#endif",
                '"""',
            ]
        )
        self.assertEqual(
            [line_no for line_no, _ in find_unguarded_unix_socket_lines(swift_bypass, ".swift")],
            [2, 3, 4, 5, 6, 7, 11],
        )

        cpp_bypass = "\n".join(
            [
                'const char* okRaw = R"(AF_UNIX /* not a comment */)";',
                'const char* rawBreak = R"del(" /* )del"; int a = socket(AF_UNIX, SOCK_STREAM, 0);',
                "char quoteChar = '\"'; int b = socket(PF_UNIX, SOCK_STREAM, 0);",
                "char u8Quote = u8'\"'; struct sockaddr_un addr;",
                "int sep = 1'000'000; size_t n = SUN_LEN(&addr);",
                'const char* wideRaw = u8R"x(")x"; nw_endpoint_create_unix(p);',
            ]
        )
        self.assertEqual(
            [line_no for line_no, _ in find_unguarded_unix_socket_lines(cpp_bypass, ".cpp")],
            [2, 3, 4, 5, 6],
        )

    def test_unix_socket_guard_scanner_defeats_balanced_parens_boolean_bypasses(self) -> None:
        # Must NEVER treat !(os(Linux) && !SHAAR_APPSTORE) as excluded: under SHAAR_APPSTORE=true,
        # os(Linux) && false is false, so !(false) is TRUE and the branch compiles into MAS builds!
        self.assertEqual(
            _classify_swift_appstore_condition("!(os(Linux) && !SHAAR_APPSTORE)"),
            (False, True),
        )
        self.assertEqual(_classify_swift_appstore_condition("!(!SHAAR_APPSTORE)"), (False, True))
        self.assertEqual(_classify_swift_appstore_condition("!SHAAR_APPSTORE || os(macOS)"), (False, False))
        self.assertEqual(
            _classify_swift_appstore_condition("os(macOS) && (!SHAAR_APPSTORE || DEBUG)"),
            (False, False),
        )
        # Unbalanced/malformed expressions must fail closed (never treated as excluded).
        self.assertEqual(_classify_swift_appstore_condition("!SHAAR_APPSTORE && !os(Linux"), (False, False))
        self.assertEqual(_classify_swift_appstore_condition("(!SHAAR_APPSTORE"), (False, False))

        # Valid exclusions under SHAAR_APPSTORE=true:
        self.assertEqual(_classify_swift_appstore_condition("!SHAAR_APPSTORE"), (True, False))
        self.assertEqual(_classify_swift_appstore_condition("((!SHAAR_APPSTORE))"), (True, False))
        self.assertEqual(_classify_swift_appstore_condition("os(macOS) && (!SHAAR_APPSTORE)"), (True, False))
        self.assertEqual(_classify_swift_appstore_condition("swift(>=6.0) && !SHAAR_APPSTORE"), (True, False))
        self.assertEqual(_classify_swift_appstore_condition("!(SHAAR_APPSTORE || os(Linux))"), (True, False))

        swift_boolean_bypass = "\n".join(
            [
                "#if !(os(Linux) && !SHAAR_APPSTORE)",
                "let leakedNegatedAnd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)",
                "#else",
                "let deadElse = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)",
                "#endif",
                "#if !(!SHAAR_APPSTORE)",
                "let leakedDoubleNeg = Darwin.socket(PF_UNIX, SOCK_STREAM, 0)",
                "#endif",
                "#if !SHAAR_APPSTORE || os(macOS)",
                "let leakedOr = NWEndpoint.unix(path: p)",
                "#endif",
                "#if !(SHAAR_APPSTORE || os(Linux))",
                "let okDeMorgan = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)",
                "#endif",
                "#if os(macOS) && (!SHAAR_APPSTORE)",
                "let okGrouped = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)",
                "#endif",
            ]
        )
        self.assertEqual(
            [line_no for line_no, _ in find_unguarded_unix_socket_lines(swift_boolean_bypass, ".swift")],
            [2, 7, 10],
        )


if __name__ == "__main__":
    unittest.main()
