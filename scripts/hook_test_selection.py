# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Explicit map from staged paths to the Python and Swift suites the pre-commit hook runs.

The first rule matching a path decides which suites it needs. A rule names suites or FULL. Shared
code, Package files and any path no rule describes fall back to the full suite, so a missing entry
only makes a commit slower, never less checked. Pre-push and CI always run the full Python suite.
"""

from dataclasses import dataclass
import fnmatch


FULL = "full"

CORE, APP, VERIFICATION, ABI, PROTOCOL, CLI = (
    "BrowserCoreTests", "BrowserAppTests", "ShaarVerificationTests", "ShaarEngineABITests",
    "ShaarAgentProtocolTests", "ShaarCLITests")
SWIFT_SUITES = (CORE, APP, VERIFICATION, ABI, PROTOCOL, CLI)

PYTHON_SUITES = (
    "AccessibilityTests", "AppStoreListingTests", "BrowserResourcesTests", "BrowsingEdgeTests",
    "BrowsingQATests", "BundleScriptTests", "CIPipelineTests", "EngineBundleTests",
    "EngineFixtureTests", "EngineMigrationTests", "EnginePatchTests", "EnginePayloadTests",
    "FetchEngineTests", "HookTests", "LicenseHeaderTests", "LocalizationTests", "NotebookTests",
    "PlatformParityTests", "PrivateAPIScanTests", "PrivateTrackerRulesTests", "RealWindowTests", "ReleaseFeedTests",
    "ScrollIndicatorTests", "ShaarEngineSourceBuildTests", "ShaarQuitProbeTests", "SparkleTests", "WidevineTests",
)

SOURCE_BUILD = "ShaarEngineSourceBuildTests"


@dataclass(frozen=True)
class Rule:
    paths: tuple[str, ...]
    python: tuple[str, ...] | str = ()
    swift: tuple[str, ...] | str = ()


RULES = (
    # Documentation and assets no local suite reads. The fast gates and CI still check them.
    Rule(("*.md", "Notebook/*", "LICENSE", "NOTICE", ".gitattributes", ".gitignore", "Branding/*",
          "website/*", "marketing/*", ".github/ISSUE_TEMPLATE/*", ".github/assets/*")),
    # Code shared by every gate or script: run everything.
    Rule(("scripts/ci_support.py", "scripts/ci-checks.py", "scripts/test-python.py",
          "scripts/git_content.py", ".python-version"), python=FULL),
    Rule((".githooks/*", "scripts/hook*", "scripts/install-hooks.py", "scripts/bootstrap.sh",
          "scripts/sensitive_files.py", "scripts/check-sensitive-files.py", "scripts/check-secret-history.py",
          "scripts/leak_check.py", "scripts/leak-allowlist.json", "scripts/check-content-leaks.py",
          ".gitleaks.toml"), python=("HookTests",)),
    # Package manifests and the build plugin change every Swift target.
    Rule(("Package.swift", "Package.resolved", "Plugins/*", "Sources/CSQLite/*"),
         python=FULL, swift=FULL),
    Rule(("Sources/BrowserCore/*",), swift=(CORE, APP, VERIFICATION),
         python=("LocalizationTests", "BrowserResourcesTests", SOURCE_BUILD)),
    Rule(("Sources/ArcusisBrowser/*",), swift=(APP, VERIFICATION),
         python=("AccessibilityTests", "LocalizationTests", "BrowserResourcesTests", SOURCE_BUILD)),
    Rule(("Sources/InspectorScripts/*",), swift=(APP,)),
    Rule(("Sources/ChromiumBridge/*", "Sources/ChromiumBridgeVerification/*"),
         swift=(APP, VERIFICATION), python=("EngineMigrationTests", SOURCE_BUILD)),
    Rule(("Sources/ShaarAgentProtocol/*",), swift=(PROTOCOL, CLI)),
    Rule(("Sources/ShaarCLI/*",), swift=(CLI,)),
    Rule(("Sources/ShaarEngineABI/*", "Sources/ShaarEngineC/*"), swift=(ABI, APP, VERIFICATION),
         python=("EngineMigrationTests", SOURCE_BUILD)),
    Rule(("Sources/ShaarVerification/*",), swift=(VERIFICATION,),
         python=("BrowsingEdgeTests", "BrowsingQATests", "EngineMigrationTests", "EngineFixtureTests")),
    Rule(("Sources/Shaar/*",)),  # Executable shim; no suite links it.
    Rule(("Sources/*",), python=FULL, swift=FULL),
    Rule(("Tests/BrowserCoreTests/*",), swift=(CORE,)),
    Rule(("Tests/BrowserAppTests/*",), swift=(APP,)),
    Rule(("Tests/ShaarVerificationTests/*",), swift=(VERIFICATION,), python=("EngineMigrationTests",)),
    Rule(("Tests/ShaarAgentProtocolTests/*",), swift=(PROTOCOL,)),
    Rule(("Tests/ShaarCLITests/*",), swift=(CLI,)),
    Rule(("Tests/ShaarEngineABITests/*",), swift=(ABI,)),
    Rule(("Tests/TestSupport/*",), swift=(CORE, APP, VERIFICATION)),
    Rule(("Tests/Fixtures/*",), python=FULL, swift=(APP,)),
    # Renderer contracts run under pnpm in CI. The CI test reads their installer; the engine fixture serves
    # their fixtures.
    Rule(("Tests/InspectorContractTests/*",), python=("CIPipelineTests", "EngineFixtureTests")),
    # Scripts, by the suites that exercise them.
    Rule(("scripts/check-localization.py", "scripts/compile-localizations.py",
          "scripts/localization-fixture.py", "scripts/test-localization.py",
          "Resources/Localizations/*"), python=("LocalizationTests",)),
    Rule(("scripts/check-notebook-links.py",), python=("NotebookTests",)),
    Rule(("scripts/check-license-headers.py",), python=("LicenseHeaderTests",)),
    Rule(("scripts/check-private-api.py",), python=("PrivateAPIScanTests",)),
    Rule(("scripts/check-scroll-indicators.py",), python=("ScrollIndicatorTests",)),
    Rule(("scripts/update-private-trackers.py", "Resources/Privacy/*"),
         python=("PrivateTrackerRulesTests",)),
    Rule(("scripts/check-packaged-resources.py", "ThirdParty/PublicSuffix/*"),
         python=("BrowserResourcesTests",)),
    Rule(("scripts/stage-browser-resources.py",), python=("BrowserResourcesTests", "BundleScriptTests")),
    Rule(("scripts/appstore_listing.py",), python=("AppStoreListingTests",)),
    Rule(("scripts/appstore_signing.py", "scripts/passkey_signing.py", "scripts/signing_identity.py",
          "scripts/release-appstore.sh", "scripts/test-passkey-availability.py",
          "Resources/Signing/*"), python=("ReleaseFeedTests",)),
    Rule(("scripts/release_feed.py",),
         python=("ReleaseFeedTests", "EngineBundleTests", "BundleScriptTests")),
    Rule(("scripts/sparkle_fixture.py", "scripts/sparkle-fixture.json", "scripts/ci-sparkle.py",
          "scripts/probe-sparkle-relaunch.py", "scripts/sparkle_relaunch_driver.m",
          "scripts/build-relaunch-test-app.sh"),
         python=("SparkleTests",)),
    Rule(("scripts/release-signing.sh", "scripts/shipping_isolation.py",
          "scripts/prove-shipping-isolation.sh"), python=("ReleaseFeedTests",)),
    Rule(("scripts/release.sh", "scripts/release-config.sh", "scripts/release-requirements.txt"),
         python=("ReleaseFeedTests", "BundleScriptTests", "EngineBundleTests", "EngineFixtureTests",
                 "CIPipelineTests", "HookTests", SOURCE_BUILD)),
    Rule(("scripts/bundle-app.sh",),
         python=("BundleScriptTests", "CIPipelineTests", "EngineFixtureTests", "ReleaseFeedTests")),
    Rule(("scripts/builder-paths.sh",), python=("ReleaseFeedTests", "BundleScriptTests")),
    Rule(("scripts/create-branded-dmg.sh", "scripts/generate-dmg-layout.py", "scripts/engine-signing.sh",
          "scripts/stage-app-intents.sh", "scripts/stage-engine-framework.sh", "scripts/swap-test-engine.sh",
          "scripts/fetch-framework-devtools.py", "scripts/check-shipping-harness.py",
          "scripts/measure-footprint.py"), python=("BundleScriptTests",)),
    Rule(("scripts/fetch-engine.sh", "scripts/fetch-shaar-test-engine.sh", "scripts/test-engine.sh"),
         python=("FetchEngineTests", "BundleScriptTests", "EngineFixtureTests", "CIPipelineTests")),
    Rule(("scripts/engine_fixture.py",),
         python=("EngineFixtureTests", "BrowsingQATests", "CIPipelineTests", "LocalizationTests",
                 "ReleaseFeedTests")),
    Rule(("scripts/engine_patches.py",),
         python=("EngineBundleTests", "EnginePatchTests", "FetchEngineTests", SOURCE_BUILD)),
    Rule(("scripts/engine_payload.py",),
         python=("EngineBundleTests", "EnginePayloadTests", "FetchEngineTests")),
    Rule(("scripts/verify_engine_bundle.py",), python=("EngineBundleTests",)),
    Rule(("scripts/rebrand-engine-framework.py",),
         python=("BundleScriptTests", "CIPipelineTests", "EngineBundleTests", SOURCE_BUILD)),
    Rule(("scripts/test-shaar-save-prompt.py", "scripts/test-web-share.py"),
         python=(SOURCE_BUILD, "BundleScriptTests")),
    Rule(("scripts/build-chromium-157-source.py", "scripts/stage-shaar-devtools-frontend.py",
          "scripts/trim-engine-locales.py", "scripts/test-tab-adoption-shipping.py"),
         python=(SOURCE_BUILD,)),
    Rule(("scripts/check-engine-abi-contract.py",), python=("CIPipelineTests", "EngineMigrationTests")),
    Rule(("scripts/test-browsing-edge-probe.py",), python=("BrowsingEdgeTests",)),
    Rule(("scripts/test-browsing-qa.py",), python=("BrowsingQATests",)),
    Rule(("scripts/real_window/*",), python=("RealWindowTests",)),
    Rule(("scripts/probe-shaar-quit.py",), python=("ShaarQuitProbeTests",)),
    Rule(("scripts/stage-widevine-cdm.py",), python=("WidevineTests",)),
    Rule(("scripts/test-platform-parity.py",), python=("PlatformParityTests", "CIPipelineTests")),
    Rule(("scripts/test-shaar-favicon.py",), python=("CIPipelineTests", "BundleScriptTests")),
    Rule(("scripts/ci-*.py", "scripts/ci_*.py", "scripts/ci-tools.json", "scripts/install-ci-*.py",
          "scripts/check-coverage.py",
          "scripts/check-release-ci.py", "scripts/codeql-build.py", "scripts/check-codeql-extraction.py",
          "scripts/sync-code-scanning-issues.py", "scripts/swift_build_plan.py",
          "scripts/sidebar_dnd_fixture.py", "scripts/probe_runner.py",
          "scripts/test-shaar-*.py", "scripts/test-devtools-f12-route.py",
          "scripts/test-inspector-idle-shipping.py", "scripts/test-platform-prompts.py",
          "scripts/test-beforeunload-quit.py", "scripts/test-save-page.py",
          "scripts/test-local-file-tabs.py",
          "scripts/test-server-log.py", "scripts/test-global-extension-install.py",
          "scripts/test-payment-request.py", "scripts/test-download-bubble.py",
          "scripts/test-popup-windows.py", "scripts/test-tabs-without-local-network.py"),
         python=("CIPipelineTests",)),
    Rule(("scripts/test-fullscreen.py",), python=("CIPipelineTests", "BundleScriptTests")),
    Rule((".github/*",), python=("CIPipelineTests", "ReleaseFeedTests", "EngineMigrationTests")),
    Rule(("ThirdParty/ChromiumEngine/*.json",),
         python=(SOURCE_BUILD, "EnginePatchTests", "EngineBundleTests", "FetchEngineTests",
                 "EngineMigrationTests", "BundleScriptTests")),
    Rule(("ThirdParty/ChromiumEngine/*",),
         python=(SOURCE_BUILD, "EnginePatchTests", "EngineBundleTests", "FetchEngineTests",
                 "EngineMigrationTests")),
    Rule(("Resources/*",),
         python=("BundleScriptTests", "ReleaseFeedTests", "EngineBundleTests", "LocalizationTests")),
    # A test directory no rule describes may be a new Swift target or a new kind of Python suite.
    Rule(("Tests/*",), python=FULL, swift=FULL),
)
FALLBACK = Rule(("*",), python=FULL)


@dataclass(frozen=True)
class Selection:
    python_full: bool = False
    python_suites: tuple[str, ...] = ()
    swift_full: bool = False
    swift_suites: tuple[str, ...] = ()

    @property
    def python_patterns(self) -> list[str]:
        return [f"{suite}/*" for suite in self.python_suites]

    @property
    def swift_arguments(self) -> list[str]:
        if self.swift_full:
            return []
        return [argument for suite in self.swift_suites for argument in ("--filter", rf"^{suite}\.")]

    @property
    def runs_python(self) -> bool:
        return self.python_full or bool(self.python_suites)

    @property
    def runs_swift(self) -> bool:
        return self.swift_full or bool(self.swift_suites)

    def describe(self) -> str:
        python = "full suite" if self.python_full else ", ".join(self.python_suites) or "none"
        swift = "full suite" if self.swift_full else ", ".join(self.swift_suites) or "none"
        return f"Python tests: {python}. Swift tests: {swift}."


def rule_for(path: str) -> Rule:
    parts = path.split("/")
    if len(parts) > 2 and parts[0] == "Tests" and parts[1] in PYTHON_SUITES:
        return Rule((path,), python=(parts[1],))
    for rule in RULES:
        if any(fnmatch.fnmatchcase(path, pattern) for pattern in rule.paths):
            return rule
    return FALLBACK


def select_suites(paths: list[str]) -> Selection:
    python_suites, swift_suites = set(), set()
    python_full = swift_full = False
    for rule in map(rule_for, paths):
        python_full |= rule.python == FULL
        swift_full |= rule.swift == FULL
        python_suites.update(() if rule.python == FULL else rule.python)
        swift_suites.update(() if rule.swift == FULL else rule.swift)
    return Selection(python_full, tuple(sorted(python_suites)), swift_full, tuple(sorted(swift_suites)))
