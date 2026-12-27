# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Standalone probe runners that join the engine shards, selected by changed paths.

Each runner is an existing `scripts/test-*.py` script that launches the shared
verification bundle against loopback fixtures and exits non-zero on failure.
See Notebook/Verification/Engine_Test_Strategy.md for why each runner is here and which
runners are deliberately left out.
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, Sequence

ROOT = Path(__file__).resolve().parents[1]
LAYER = "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar"
PROBES = "Sources/ShaarVerification"

# A change to any of these can break every runner, so it selects all of them.
SHARED_TRIGGERS = (
    "Package.swift",
    ".github/workflows/ci-engine.yml",
    ".github/workflows/ci-engine-bundle.yml",
    "Sources/ChromiumBridge/",
    "Sources/ShaarEngineC/",
    f"{LAYER}/BUILD.gn",
    f"{LAYER}/engine/",
    f"{LAYER}/lifecycle/",
    f"{LAYER}/public/",
    f"{LAYER}/windows_tabs/",
    f"{PROBES}/ProbeHelpers.swift",
    f"{PROBES}/ShaarVerificationMain.swift",
    "ThirdParty/ChromiumEngine/patches/",
    "ThirdParty/ChromiumEngine/pin.json",
    "ThirdParty/ChromiumEngine/source-build.json",
    "scripts/bundle-app.sh",
    "scripts/ci-plan.py",
    "scripts/ci-stage.py",
    "scripts/ci_engine.py",
    "scripts/engine_probe_runners.py",
    "scripts/probe_runner.py",
)


@dataclass(frozen=True)
class ProbeRunner:
    """One standalone probe script and the paths that make it worth running."""

    name: str
    script: str
    # Planning estimate in seconds, used only to balance shards. Replace with the
    # observed `seconds` from the shard's commands.json once a run has recorded it.
    weight_seconds: int
    triggers: tuple[str, ...]
    # How the script receives its output location: a receipt file, an evidence
    # directory, a screenshot directory, or nothing.
    output: str | None = None
    # The issue for a known product bug that makes this runner fail. CI skips a
    # blocked runner until the issue is fixed; the script still runs locally.
    blocked_by: str | None = None

    def command(self, python: str, app: Path, output_directory: Path) -> list[str]:
        command = [python, f"scripts/{self.script}", "--app", str(app)]
        destination = {
            "receipt": ("--receipt", output_directory / f"{self.name}.receipt.json"),
            "evidence": ("--evidence", output_directory / f"{self.name}-evidence"),
            "screenshots": ("--screenshot-dir", output_directory / f"{self.name}-screenshots"),
        }.get(self.output or "")
        if destination:
            command += [destination[0], str(destination[1])]
        return command

    def selected_by(self, paths: Iterable[str]) -> bool:
        triggers = (*SHARED_TRIGGERS, self.script_path, *self.triggers)
        return any(path.startswith(triggers) for path in paths)

    @property
    def script_path(self) -> str:
        return f"scripts/{self.script}"


PROBE_RUNNERS: tuple[ProbeRunner, ...] = (
    ProbeRunner(
        "https-only", "test-shaar-https-only.py", 45,
        (f"{PROBES}/HttpsOnlyProbe.swift",)),
    ProbeRunner(
        "website-permission", "test-shaar-permission-prompt.py", 90,
        (f"{PROBES}/WebsitePermissionPromptProbe.swift",
         "Sources/ArcusisBrowser/WebsitePermissionConsent.swift",
         "Sources/BrowserCore/WebsitePermissionRequest.swift", f"{LAYER}/permissions/"),
        output="evidence"),
    ProbeRunner(
        "save-prompt", "test-shaar-save-prompt.py", 120,
        (f"{PROBES}/ShaarSavePromptProbe.swift", f"{PROBES}/ShaarSavePromptStrikeProbe.swift",
         "Sources/ArcusisBrowser/SavePromptPanel.swift",
         "Sources/BrowserCore/SavePromptRequest.swift", f"{LAYER}/save_prompts/",
         f"{LAYER}/login/"),
        output="receipt"),
    ProbeRunner(
        "device-choosers", "test-device-choosers.py", 60,
        (f"{PROBES}/DeviceChooserProbe.swift", "Sources/ArcusisBrowser/DeviceChooser"),
        output="screenshots"),
    ProbeRunner(
        "web-share", "test-web-share.py", 45,
        (f"{PROBES}/WebShareProbe.swift", "Sources/ArcusisBrowser/WebShare",
         f"{LAYER}/webshare/"),
        output="receipt"),
    ProbeRunner(
        "platform-prompts", "test-platform-prompts.py", 75,
        (f"{PROBES}/PlatformPromptProbe.swift",),
        output="receipt"),
    ProbeRunner(
        "beforeunload-quit", "test-beforeunload-quit.py", 300,
        (f"{PROBES}/BeforeUnloadQuitProbe.swift", "Sources/ArcusisBrowser/JavaScriptDialog",
         f"{LAYER}/javascript_dialogs/"),
        output="receipt"),
    ProbeRunner(
        "payment-request", "test-payment-request.py", 90,
        (f"{PROBES}/PaymentProbe.swift", f"{PROBES}/ProbeSurfaceGuard.swift",
         f"{LAYER}/payments/"),
        output="receipt"),
    ProbeRunner(
        "download-bubble", "test-download-bubble.py", 60,
        (f"{PROBES}/DownloadBubbleProbe.swift", f"{PROBES}/ProbeSurfaceGuard.swift",
         f"{LAYER}/downloads/"),
        output="receipt"),
    ProbeRunner(
        "popup-windows", "test-popup-windows.py", 60,
        (f"{PROBES}/PopupWindowProbe.swift", "Sources/ArcusisBrowser/BrowserChromeLayout.swift",
         "Sources/ArcusisBrowser/NativeWindowPlacement.swift", f"{LAYER}/media/"),
        output="receipt"),
    ProbeRunner(
        "tabs-without-local-network", "test-tabs-without-local-network.py", 60,
        (f"{PROBES}/LocalNetworkMarkProbe.swift", f"{LAYER}/local_network/",
         f"{LAYER}/navigation/"),
        output="receipt"),
    ProbeRunner(
        "favicon", "test-shaar-favicon.py", 60,
        (f"{PROBES}/ShaarFirstTabProbe.swift", "Sources/ArcusisBrowser/FaviconCache.swift",
         "Sources/ArcusisBrowser/BrowserStoreFavicons.swift")),
    ProbeRunner(
        "extension-update", "test-extension-update.py", 45,
        (f"{PROBES}/ExtensionUpdateProbe.swift",
         "Sources/ArcusisBrowser/ExtensionManagerModel.swift", f"{LAYER}/extensions/"),
        output="receipt"),
    ProbeRunner(
        "devtools-f12-route", "test-devtools-f12-route.py", 90,
        (f"{PROBES}/ShaarDevToolsF12RouteSmoke.swift",
         "Sources/ArcusisBrowser/BrowserEngineDevTools.swift",
         f"{LAYER}/devtools/"),
        output="receipt"),
    ProbeRunner(
        "save-page", "test-save-page.py", 240,
        (f"{PROBES}/SavePageProbe.swift", "Sources/ArcusisBrowser/SavePageCommand.swift",
         "Sources/ArcusisBrowser/ShortcutCatalog.swift"),
        output="receipt"),
    ProbeRunner(
        "local-file-tabs", "test-local-file-tabs.py", 90,
        (f"{PROBES}/LocalFileTabProbe.swift", f"{PROBES}/LocalFileTabProbeEvaluation.swift",
         "Sources/ArcusisBrowser/FileTabAccess.swift",
         "Sources/ArcusisBrowser/BrowserExternalDrop.swift",
         "Sources/ArcusisBrowser/IncomingFileOpenPolicy.swift",
         f"{LAYER}/navigation/"),
        output="receipt"),
    ProbeRunner(
        "server-log", "test-server-log.py", 120,
        (f"{PROBES}/ServerLogProbe.swift",
         "ThirdParty/ChromiumEngine/devtools-frontend/front_end/panels/shaar/server-log/"),
        output="receipt"),
    ProbeRunner(
        "fullscreen", "test-fullscreen.py", 240,
        (f"{PROBES}/FullscreenProbe.swift", f"{PROBES}/FullscreenTransitionProbe.swift",
         f"{PROBES}/FullscreenPrivateWindowCases.swift",
         f"{PROBES}/SimulatedFullscreenWindow.swift", f"{PROBES}/HiddenWindowOrderGuard.swift",
         "Sources/ArcusisBrowser/HTMLFullscreenPresentation.swift",
         "Sources/ArcusisBrowser/HTMLFullscreenWindowController.swift",
         "Sources/ArcusisBrowser/HTMLFullscreenWindowState.swift",
         "Sources/ArcusisBrowser/ChromiumPage.swift",
         "Sources/ArcusisBrowser/AutoPictureInPicture.swift",
         "Sources/ArcusisBrowser/WindowPresence.swift",
         "Sources/ArcusisBrowser/BrowserEngineMedia.swift",
         "Sources/ArcusisBrowser/BrowserStore.swift",
         "Sources/ArcusisBrowser/NativeBrowserHost.swift", f"{LAYER}/media/"),
        output="receipt"),
)

RUNNERS_BY_NAME = {runner.name: runner for runner in PROBE_RUNNERS}


def runners_for_paths(paths: Sequence[str] | None) -> list[str]:
    """Names of the unblocked runners a diff selects. No diff means every runner."""
    active = [runner for runner in PROBE_RUNNERS if runner.blocked_by is None]
    if paths is None:
        return [runner.name for runner in active]
    return [runner.name for runner in active if runner.selected_by(paths)]


def blocked_runners() -> list[str]:
    """Runners CI skips, with the issue that blocks each, for the step summary."""
    return [f"{runner.name} ({runner.blocked_by})" for runner in PROBE_RUNNERS if runner.blocked_by]


def parse_runner_names(value: str) -> list[str]:
    """Parse the comma separated list that CI passes between jobs."""
    names = [name for name in value.split(",") if name]
    unknown = sorted(set(names) - set(RUNNERS_BY_NAME))
    if unknown:
        raise ValueError(f"Unknown engine probe runners: {', '.join(unknown)}")
    return list(dict.fromkeys(names))
