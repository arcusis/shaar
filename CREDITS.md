# Third-party credits

## Arc design inspiration

Shaar's primary design inspiration is Arc, made by The Browser Company. Public Arc documentation and help pages consulted:

- [Arc Help Center](https://resources.arc.net/hc/en-us)
- [Arc release notes](https://start.arc.net/release-notes)

Shaar is an independent project. It is not affiliated with, sponsored, or endorsed by The Browser Company. Arc and related marks are the property of their respective owners.

## Software and data sources

Choose **Shaar → About Shaar → Acknowledgements** to read the licenses and notices for your edition offline. The [third-party notices](THIRD_PARTY_NOTICES.md) list sources and versions.

- [Ardia and Electron patches](ThirdParty/ChromiumEngine/notices/README.md) support native display and the Mac App Store engine, respectively.
- [axe-core](https://github.com/dequelabs/axe-core) powers accessibility audits in Inspector.
- [EasyPrivacy](https://easylist.to/) by the EasyList authors supplies tracker domains for private windows.
- [Chromium](https://www.chromium.org/): browser engine, web platform implementation and bundled dependencies.
- [ungoogled-chromium](https://github.com/ungoogled-software/ungoogled-chromium): privacy patches for Chromium, including the macOS patch set.
- [Bitwarden](https://bitwarden.com/): extension compatibility.
- [Public Suffix List](https://publicsuffix.org/): data for identifying registrable domains.
- Arcusis Sans, based on [Rubik](https://github.com/googlefonts/rubik) by The Rubik Project Authors: the launch animation and website font, distributed under the [SIL Open Font License 1.1](Resources/Fonts/OFL.txt).
- [Sparkle](https://sparkle-project.org/): software update framework for the website download.
- [React Developer Tools](https://github.com/facebook/react/tree/main/packages/react-devtools-extensions), [Vue DevTools](https://github.com/vuejs/devtools), and [Angular DevTools](https://github.com/angular/angular/tree/main/devtools): MIT-licensed built-in extensions for local development pages; versions and licenses are in the [third-party notices](THIRD_PARTY_NOTICES.md). Angular DevTools includes Material Symbols Outlined.
- [Playwright](https://playwright.dev/): Apache-2.0 test-only browser automation for Inspector renderer contracts; not bundled in the app.
- [React](https://github.com/facebook/react), [Vue](https://github.com/vuejs/core), [Svelte](https://github.com/sveltejs/svelte) and [esbuild](https://github.com/evanw/esbuild): MIT-licensed test-only framework fixtures and their build tool. Pinned versions and upstream licenses are in `ThirdParty/InspectorFixtures`; these fixtures are not bundled in the app.

Each project retains its own trademarks and licensing. See the relevant upstream project and bundled third-party notices for license terms.
