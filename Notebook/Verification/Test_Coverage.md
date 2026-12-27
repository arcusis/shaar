# Test coverage

The merge queue compares module coverage against the base commit. This guide maps features to test suites and documents the measurement procedure.

## Reproduce

```sh
swift test --enable-code-coverage
xcrun llvm-cov report \
  -instr-profile .build/debug/codecov/default.profdata \
  .build/debug/BrowserAppTests.xctest/Contents/MacOS/BrowserAppTests \
  -object .build/debug/BrowserCoreTests.xctest/Contents/MacOS/BrowserCoreTests \
  -ignore-filename-regex='(\.build|Tests|ThirdParty)/'
```

Use `xcrun llvm-cov export -summary-only` with the same arguments for JSON. Both test bundles must be passed, or BrowserCore lines exercised only by `BrowserCoreTests` count as missed.

ChromiumBridge and the engine-facing parts of the app (`BrowserEngine`, `NativeBrowserHost`, `BrowserRuntimeEvents`, `PrivateBrowserHost`) need a loaded Chromium runtime. The native engine fixture verifies them (see [[Source_And_Native_Verification]]), not line coverage. Probes are in the separate `ShaarVerification` target; see [[Verification_Harness]]. Some capture suites run only on GitHub's Macs with `ARCUSIS_SIDEBAR_VISUAL_CI=1`; a skipped capture is not visual proof.

## Feature to test map

App tests live in `Tests/BrowserAppTests`, core tests in `Tests/BrowserCoreTests`, harness tests in `Tests/ShaarVerificationTests`, and tooling/release/packaging tests in the Python suites under `Tests/`. Native probes run inside the engine fixture. Site-control tests and `SiteControlsProbe` are described in [[Site_Control_Center]].

| Feature | Unit tests | Native probe |
| --- | --- | --- |
| Profiles and Spaces, shared profiles, profile reassignment | `WorkspaceProfileTests`, `SpaceProfileReassignmentTests`, `SpaceProfileStoreTests`, `SessionLifecycleTests`, `BrowserSettingsProfileTests`, `SettingsProfilesPaneTests` | `WorkspaceProbe`, `NativeHostProbe` |
| Space and profile editors: name, symbol, colour, theme | `SpaceColorTests`, `HSBColorTests`, `SpaceColorEditorTests`, `SpaceChromeTintTests`, `SymbolCatalogTests`, `ThemeColorPickerModelTests`, `SpaceEditorVisualTests`, `SpaceIconPickerVisualTests`, `ProfileEditorVisualTests` | — |
| Switching Spaces: pager, shortcuts, swipe | `SpacePagerTests`, `SpaceShortcutTests`, `SpaceSwipeNavigationTests`, `SpaceScaleTests` | — |
| Sidebar tabs: pin, order, drag and drop, visibility | `SessionOrderingTests`, `SidebarOrganizationTests`, `SidebarTabIndexTests`, `SidebarDropTests`, `SidebarTransferTests`, `SidebarVisibilityTests`, `SidebarChromeLayoutTests` | `OrderingProbe` |
| Sidebar folders | `SessionFolderTests`, `FolderStoreTests`, `SidebarFoldersVisualTests` | `FolderProbe` |
| Tidy tabs | `SidebarTidyTests` (site grouping fallback) | — |
| Favorites | `BrowserFavoritesTests`, `WorkspaceFavoritesTests`, `WorkspaceCatalogTests`, `FavoriteCommandSearchTests`, `FavoriteConsentMatchingTests`, `FavoriteCommandActionTests`, `FavoriteSelectedPageTests`, `FavoriteStoreLifecycleTests`, `FavoriteWorkspaceStoreTests`, `ProfileFavoritesGridTests`, `SidebarFavoritesLayoutTests` | `NativeFavoritesProbe` |
| Split view | `SessionSplitTests`, `SplitLayoutPresetTests`, `BrowserSplitStoreTests`, `SplitPageVisualTests` | — |
| Command launcher and filters | `CommandLauncherTests`, `CommandSearchScaleTests`, `CommandSearchLimitTests`, `CommandLauncherStoreTests`, `CommandPanelSurfaceTests`, `CommandPanelVisualTests`, `CommandPanelClickTests` | — |
| Address input and search engines | `SearchEngineTests`, `BrowserPreferencesTests` | `NativeHostProbe` |
| Copy clean link | `CleanLinkTests` | — |
| Windows: placement, geometry, tab selection, drag region | `BrowserWorkspaceTests`, `BrowserWorkspaceStoreTests`, `NativeWindowPlacementTests`, `NativeTabSelectionTests`, `WindowDragRegionTests`, `ChromiumPageContainerHandoffTests` | `NativeWindowProbe`, `WindowClientProbe`, `NativeSelectionProbe` |
| Page chrome and layout | `BrowserChromeLayoutTests`, `PageChromeLayoutTests`, `ChromiumPageLayoutTests`, `PageResizeLayoutTests`, `TabMaterializationPolicyTests` | `NativeHostProbe` |
| Mini browser window | `MiniBrowserTests` | — |
| Private window | `PrivateBrowserStoreTests`, `PrivateBrowserHostTests`, `PrivatePageOutputTests`, `test_private_window_fixture.py` | `PrivateWindowProbe`, `PrivateProductHostProbe` |
| Tab switcher and recency | `TabRecencyTests`, `ControlTabTests` | — |
| Recently closed tabs | `ClosedTabTests`, `ClosedTabStoreTests` | `ReopenProbe` |
| Workspace persistence and restart recovery | `BrowserCoreTests`, `SnapshotFileTests`, `WorkspaceProcessLockTests`, `SnapshotSaveSchedulerTests`, `BrowserWorkspaceStoreTests`, `AbruptCheckpointTests`, `SavedTabCapacityTests` | `WorkspaceProbe`, `SavedTabCapacityProbe`, `SessionRecoveryProbe`, abrupt restart run |
| Quit exit and background mode | `BackgroundModeLocalStateTests`, `QuitExitRunnerTests` | `QuitExitProbe` |
| Find in page | `PageFindTests` | `PageFindProbe` |
| Renderer crash recovery | `RendererRecoveryTests` | `RendererRecoveryProbe` |
| Bookmarks and history | `BrowserLibraryTests` (core and app) | `LibraryProbe` |
| Library drawer and Spaces overview | `LibraryDrawerTests`, `LibrarySpacesOverviewTests` | — |
| Downloads: panel, library, recent popover | `BrowserDownloadTests`, `DownloadsTests`, `LibraryDownloadTests`, `RecentDownloadsTests`, `RecentDownloadsInteractionTests`, `BrowserEngineDownloadOpenTests` | `DownloadProbe` |
| Extensions: install consent, management, toolbar pins, Web Store | `BrowserExtensionTests`, `ExtensionConsentTests`, `ExtensionManagementTests`, `ProfileExtensionsSectionTests`, `InstalledExtensionTests`, `SettingsExtensionsPaneTests`, `ExtensionGridTests`, `ExtensionManagerPanelTests`, `ExtensionManagerVisualTests`, `ExtensionToolbarLayoutTests`, `WebStoreFitTests`, `GlobalExtensionPromotionTests` (engine global-set wiring), `ShaarExtensionsAdapterTests`; engine side `shaar_global_extension_storage_unittest.cc` and `ExtensionProbe` (shared versus isolated storage) | `ExtensionProbe` |
| Password manager extensions | — | `BitwardenProbe` |
| Camera, microphone and screen consent | `WebsitePermissionRequestTests`, `WebsitePermissionConsentTests` | `MediaPermissionProbe` |
| Media Session bridge and sidebar mini player | `MediaPlaybackModelTests`, `SidebarMediaPlayerVisualTests` | `MediaSessionProbe` |
| Automatic picture-in-picture and controls | `AutoPictureInPictureTests`, `SiteSettingKeyTests`, `PictureInPictureControlsTests` | `MediaSessionProbe` |
| External app links | `ExternalAppRequestTests`, `ExternalAppConsentTests`, `ExternalAppConsentLayoutTests`, `ExternalAppRoutingTests`, `ExternalAppProbeConfigurationTests` | `ExternalAppConsentProbe` |
| Profile accounts (Google, Microsoft) | `ProfileAccountsTests`, `ProfileAccountParsingTests` | — |
| Settings window | `BrowserSettingsIntegrationTests`, `BrowserSettingsLayoutTests`, `SettingsVisualTests` | `NativeHostProbe` |
| Keyboard shortcuts and menus | `ShortcutCatalogTests`, `ShortcutCoverageTests`, `ShortcutVisualTests`, `BrowserShortcutTests`, `NativeMenuStructureTests` | `NativeHostProbe` |
| Engine event routing and probe harness | `BrowserRuntimeRouterTests`, `SwitchProbeMetricsTests`, `ProbeTLSConfigurationTests` | `EngineProbe`, `EngineTLSProbe` |
| Automatic updates | `UpdateFeedTests`, `test_release_feed.py`, `test_release_script.py` | — |
| App bundle, engine payload and resources | `test_bundle_app.py`, `test_verify_engine_bundle.py`, `test_engine_payload.py`, `test_fetch_engine.py`, `test_engine_source_build.py`, `test_browser_resources.py`, `test_engine_fixture.py` | — |
| Notebook index membership | `test_notebook_links.py` | — |

## Known gaps

These features have model or engine coverage but no unit test of the code listed:

- Copy URL menu command (`SpaceCommands.swift`). The cleaning it applies is covered by `CleanLinkTests`; the menu wiring and pasteboard write are not.
- Active capture indicator (`MediaCaptureIndicator.swift`). Consent is covered; the indicator menu is a view over engine state.
- macOS privacy permission status in Settings (`MacPermissions.swift`). It reads system TCC state, which a unit test cannot set.
- Tidy tabs with the on-device language model (`SidebarTidy.swift`). Only the site-grouping fallback runs in tests, because the model is not available on every test machine.
- Account sign-in flow (`ProfileAccountSignIn.swift`) and extension list refresh (`ExtensionManagerModel.refresh`). Both call the engine; their parsing and state rules are covered.
- Sparkle wiring (`AppUpdater.swift`). Feed generation and release checks are covered by the release tests.
- Password manager extensions have only the opt-in `BitwardenProbe`.
- Hosted-only visual capture suites skip outside GitHub Actions macOS CI. Local offscreen captures from other suites do not establish those skipped layouts or physical interaction.

Related: [[Source_And_Native_Verification]], [[Project_State]].

## Deleted files in the coverage comparison

The merge queue compares the average coverage of each module with the base commit (`scripts/check-coverage.py`). A source file that the change deletes does not count in the base. Otherwise deleting well tested code would fail although no test was lost. The limit is 0.025 percentage points.

Nothing else is less strict:

- The sources of the candidate decide what is deleted, not its report. A file that exists but is missing from the report still counts in the base.
- A moved or renamed file counts as deleted and new. New code has to reach the average of the files that stay.
- A module of which no measured line is left still fails.

It also works the other way: deleting badly tested code no longer makes room for new code without tests.
