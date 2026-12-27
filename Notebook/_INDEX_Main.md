# Shaar engineering notebook

Shaar (שער, “gateway”) is a native macOS browser. SwiftUI and AppKit own the windows and controls. A pinned Chromium framework renders most pages.

Start with [project state](Architecture/Project_State.md), [build and run](Architecture/Build_And_Run.md) or [verification boundaries](Verification/Source_And_Native_Verification.md). The [version guide](Release_And_CI/Versions.md) distinguishes application releases from engine builds.

## Engineering domains

- **[Browser architecture](Architecture/_INDEX_Architecture.md)** — Product scope, build prerequisites, window ownership and session durability. [[Architecture/_INDEX_Architecture]]
- **[Chromium engine](Engine/_INDEX_Engine.md)** — Chromium 157, patch maintenance, ABI compatibility and distribution builds. [[Engine/_INDEX_Engine]]
- **[AI agents](AI_Agents/_INDEX_AI_Agents.md)** — CLI and MCP commands, background automation and page records. [[AI_Agents/_INDEX_AI_Agents]]
- **[Developer tools](Developer_Tools/_INDEX_Developer_Tools.md)** — Inspector, Localhost Studio and the F12 workbench. [[Developer_Tools/_INDEX_Developer_Tools]]
- **[User experience and localization](UX_And_Localization/_INDEX_UX_And_Localization.md)** — First launch, keyboard and VoiceOver controls, Hebrew and right-to-left layout. [[UX_And_Localization/_INDEX_UX_And_Localization]]
- **[Security and the Mac App Store](Security_And_AppStore/_INDEX_Security_And_AppStore.md)** — Sandbox boundaries, private browsing, consent, compliance and legal disclosures. [[Security_And_AppStore/_INDEX_Security_And_AppStore]]
- **[Releases and CI](Release_And_CI/_INDEX_Release_And_CI.md)** — Versioning, release gates, automation and the public website. [[Release_And_CI/_INDEX_Release_And_CI]]
- **[Verification](Verification/_INDEX_Verification.md)** — Source tests, native probes, real windows, scale benchmarks and shipping evidence. [[Verification/_INDEX_Verification]]

## Contributing

Follow [notebook maintenance](Verification/Notebook_Maintenance.md) when a change affects behavior or design. See [third-party credits](../CREDITS.md) for acknowledgements.
