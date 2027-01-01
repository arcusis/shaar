# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Unit tests for password_secure_input and tab_sound_ducking real-window scenarios."""

from __future__ import annotations

import ast
from contextlib import contextmanager
import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))

from evidence import Evidence, FAIL, PASS  # noqa: E402
from scenarios import password_secure_input as psi  # noqa: E402
from steps import Case  # noqa: E402


class ScenarioIntegrityTests(unittest.TestCase):
    def test_no_unconditional_true_checks(self) -> None:
        for name in ("password_secure_input.py", "tab_sound_ducking.py"):
            path = ROOT / "scripts/real_window/scenarios" / name
            tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
            for node in ast.walk(tree):
                if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute):
                    if node.func.attr == "check" and len(node.args) >= 2:
                        arg = node.args[1]
                        self.assertFalse(
                            isinstance(arg, ast.Constant) and arg.value is True,
                            f"{name}:{node.lineno} has hardcoded case.check(..., True)",
                        )

    def test_extension_field_poll_returns_only_click_success(self) -> None:
        case = SimpleNamespace(browser=object(), desktop=mock.Mock())
        field = {"role": "AXSecureTextField", "value": "fixture",
                 "frame": {"x": 10, "y": 20, "width": 80, "height": 30}}
        with mock.patch.object(psi, "extension_popup_area", side_effect=[None, field]):
            self.assertIs(psi.click_extension_field(case), False)
            case.desktop.click.assert_not_called()
            self.assertIs(psi.click_extension_field(case), True)
        case.desktop.click.assert_called_once_with(50, 35)

    def test_make_password_extension_creates_valid_mv3_popup(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            folder = psi.make_password_extension(Path(tmp))
            manifest = json.loads((folder / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["manifest_version"], 3)
            self.assertEqual(manifest["name"], psi.EXT_NAME)
            self.assertEqual(manifest["action"]["default_popup"], "popup.html")
            popup = (folder / "popup.html").read_text(encoding="utf-8")
            self.assertIn("id=\"ext-pw\"", popup)
            self.assertIn("type=\"password\"", popup)


class FakeDesktop:
    def __init__(self, secure_values: list[bool], frontmost_pids: list[int] | None = None) -> None:
        self._secure = list(secure_values)
        self._frontmost = list(frontmost_pids or [1234])
        self.keys: list[tuple[str, str]] = []
        self.typed: list[str] = []
        self.clicks: list[tuple[float, float]] = []
        self.calls: list[tuple[object, ...]] = []

    def secure_input(self) -> dict:
        val = self._secure.pop(0) if len(self._secure) > 1 else self._secure[0]
        return {"enabled": val, "pid": 1234 if val else None}

    def key(self, name: str, modifiers: str = "") -> None:
        self.keys.append((name, modifiers))

    def type(self, text: str) -> str:
        self.typed.append(text)
        return f"typed {text}"

    def click(self, x: float, y: float) -> None:
        self.clicks.append((x, y))

    def call(self, *args: object) -> dict:
        self.calls.append(args)
        return {"activated": True}

    def session(self) -> dict:
        pid = self._frontmost.pop(0) if len(self._frontmost) > 1 else self._frontmost[0]
        return {"frontmostPID": pid}

    def windows(self) -> list[dict]:
        return []

    def assert_no_modifiers(self, _when: str) -> None:
        return None


class FakeSite:
    def __init__(self, input_value: str | None = "x") -> None:
        self._input_value = input_value

    def wait(self, page: str, event: str, since: float = 0, timeout: float = 5) -> dict | None:
        if event == "focus":
            return {"data": {"id": "pw"}}
        if event == "input":
            if self._input_value is None:
                return None
            return {"data": {"id": "pw", "value": self._input_value, "length": len(self._input_value)}}
        return None


class FakeBrowser:
    pid = 1234

    def __init__(self, desktop: FakeDesktop, site: FakeSite) -> None:
        self.desktop = desktop
        self.site = site

    def open(self, path: str, page: str, shortcut: str = "t") -> dict:
        return {}

    def click_page(self, page: str, name: str) -> float:
        return 0.0

    def close_address_field(self) -> bool:
        return True

    def bring_to_front(self) -> None:
        return None

    def start_clean(self) -> None:
        return None


class PasswordSecureInputBehaviorTests(unittest.TestCase):
    def _make_case(
        self,
        secure_values: list[bool],
        input_value: str | None = "x",
        frontmost_pids: list[int] | None = None,
    ) -> tuple[Case, Evidence, FakeDesktop]:
        desktop = FakeDesktop(secure_values, frontmost_pids=frontmost_pids)
        site = FakeSite(input_value=input_value)
        browser = FakeBrowser(desktop, site)
        with tempfile.TemporaryDirectory() as tmp:
            evidence = Evidence(Path(tmp))
        return Case(browser, evidence, "test"), evidence, desktop

    def test_address_panel_requires_secure_off_then_on(self) -> None:
        case, evidence, _ = self._make_case([True, False, True])
        with mock.patch.object(psi, "wait_for_control"):
            psi.address_panel_and_back(case)
        statuses = {c.name: c.status for c in evidence.checks}
        self.assertEqual(statuses["opening address panel disables Secure Event Input"], PASS)
        self.assertEqual(statuses["address panel and back restores Secure Event Input"], PASS)

    def test_address_panel_fails_if_secure_stays_on(self) -> None:
        case, evidence, _ = self._make_case([True, True, True])
        with mock.patch.object(psi, "wait_for_control"), \
             mock.patch.object(psi, "secure_off", return_value=False):
            psi.address_panel_and_back(case)
        statuses = {c.name: c.status for c in evidence.checks}
        self.assertEqual(statuses["opening address panel disables Secure Event Input"], FAIL)

    def test_app_switch_verifies_frontmost_other_app_and_typed_char(self) -> None:
        case, evidence, desktop = self._make_case(
            [True, False, False, True, True],
            input_value="x",
            frontmost_pids=[9999, 1234],
        )

        @contextmanager
        def fake_other(_case: Case, _place: str):
            yield SimpleNamespace(pid=9999)

        with mock.patch.object(psi, "another_app_active", fake_other):
            psi.app_switch_and_back(case)
        self.assertEqual(desktop.typed, ["x"])
        statuses = {c.name: c.status for c in evidence.checks}
        self.assertEqual(statuses["control: another app is frontmost before checking Secure Event Input"], PASS)
        self.assertEqual(statuses["switching to another app disables Secure Event Input"], PASS)
        self.assertEqual(statuses["typed character arrives in password field after app switch"], PASS)

    def test_app_switch_fails_when_typed_character_missing(self) -> None:
        case, evidence, _ = self._make_case(
            [True, False, False, True, True],
            input_value=None,
            frontmost_pids=[9999, 1234],
        )

        @contextmanager
        def fake_other(_case: Case, _place: str):
            yield SimpleNamespace(pid=9999)

        with mock.patch.object(psi, "another_app_active", fake_other):
            psi.app_switch_and_back(case)
        statuses = {c.name: c.status for c in evidence.checks}
        self.assertEqual(statuses["typed character arrives in password field after app switch"], FAIL)

    def test_run_uses_real_with_new_profile_and_run_cases_signature(self) -> None:
        from scenarios import tab_sound_ducking as tsd

        desktop = FakeDesktop([True])
        site = FakeSite()
        browser = FakeBrowser(desktop, site)
        started: list[str] = []
        browser.start_clean = lambda: started.append("clean")
        ran: list[str] = []

        with tempfile.TemporaryDirectory() as tmp:
            evidence = Evidence(Path(tmp))
            with mock.patch.dict(psi.CASES, {"smoke": lambda case: ran.append(case.name)}, clear=True):
                psi.run(browser, evidence)
            with mock.patch.object(tsd, "require_hosted_runner"), \
                 mock.patch.dict(tsd.CASES, {"duck-smoke": lambda case: ran.append(case.name)}, clear=True):
                tsd.run(browser, evidence)

        self.assertEqual(started, ["clean", "clean"])
        self.assertEqual(ran, ["smoke", "duck-smoke"])


if __name__ == "__main__":
    unittest.main()
