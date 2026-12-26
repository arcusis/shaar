# Third-party notices

Choose **Shaar → About Shaar → Acknowledgements** to read the complete licenses
and notices for your edition offline. Search by component name to find individual
Chromium dependencies. The build extracts their notices from the bundled engine.

## Chromium and bundled dependencies

- **Component:** Chromium 157.0.8103.51 in Chromium Framework.
- **Source:** [Website download](ThirdParty/ChromiumEngine/pin.json) and [Mac App Store](ThirdParty/ChromiumEngine/appstore-pin.json) engine versions.
- **License:** Chromium uses BSD-style terms and includes components under
  additional licenses. Preserve the framework's component credits with any
  redistributed build.
- **License text of Chromium itself**, from the pinned commit:

- **Source:** <https://github.com/chromium/chromium/blob/653674df293788cf4932c40d914e9e15b41a2d31/LICENSE>

~~~text
// Copyright 2015 The Chromium Authors
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are
// met:
//
//    * Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//    * Redistributions in binary form must reproduce the above
// copyright notice, this list of conditions and the following disclaimer
// in the documentation and/or other materials provided with the
// distribution.
//    * Neither the name of Google LLC nor the names of its
// contributors may be used to endorse or promote products derived from
// this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
// "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
// LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
// A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
~~~

## ungoogled-chromium

- **Component:** Patches of this project, compiled into the engine.
- **License:** BSD-3-Clause.
- **Source:** <https://github.com/ungoogled-software/ungoogled-chromium/blob/f5d393f22a60fa4f79f42dbb26acd0bcc01995ae/LICENSE>

~~~text
BSD 3-Clause License

Copyright (c) 2015-2026, The ungoogled-chromium Authors
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
   contributors may be used to endorse or promote products derived from
   this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
~~~

## ungoogled-chromium for macOS

- **Component:** Patches of this project, compiled into the engine.
- **License:** BSD-3-Clause.
- **Source:** <https://github.com/ungoogled-software/ungoogled-chromium-macos/blob/31f01756a43d55b2c4211e73ca329bfab4ebfcb2/LICENSE>

~~~text
Copyright 2023 The ungoogled-chromium Authors. All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

* Redistributions of source code must retain the above copyright
  notice, this list of conditions and the following disclaimer.
* Redistributions in binary form must reproduce the above
  copyright notice, this list of conditions and the following disclaimer
  in the documentation and/or other materials provided with the
  distribution.
* Neither the name of the copyright holder nor the names of its
  contributors may be used to endorse or promote products derived from
  this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
~~~

## Cocoa display patch

- **Component:** `0008-native-cocoa-display.patch` from Ardia, compiled into the engine.
  Copyright 2026 Mantra Patel.
- **License:** Apache-2.0.
- **License text and notice:** [license](ThirdParty/ChromiumEngine/notices/cocoa-display-LICENSE) and
  [notice](ThirdParty/ChromiumEngine/notices/cocoa-display-NOTICE), also inside the engine framework.

## Electron patches

The Mac App Store engine adapts parts of Electron's macOS patches. See the
[MIT license](ThirdParty/ChromiumEngine/notices/electron-LICENSE) and
[patch notes](ThirdParty/ChromiumEngine/notices/README.md).

## Sparkle

- **Component:** Sparkle 2.11.0, the update framework. Not in the Mac App Store edition.
- **License:** MIT; the code bundled with it is under BSD-2-Clause, MIT and zlib terms.
- **License text:** in the app at `Contents/Resources/Sparkle/LICENSE`, and
  [upstream](https://github.com/sparkle-project/Sparkle/blob/2.11.0/LICENSE).

## Public Suffix List

- **Component:** `effective_tld_names.dat`, included as a BrowserCore resource.
- **Source:** Chromium source repository, commit and source path recorded in
  [Public Suffix pin](ThirdParty/PublicSuffix/pin.json).
- **License:** MPL-2.0.
- **License text:** [ThirdParty/PublicSuffix/LICENSE](ThirdParty/PublicSuffix/LICENSE).

## Built-in framework DevTools

Shaar bundles the official Chrome Web Store CRX packages for local development pages. Those CRX bytes are not stored in git. [scripts/fetch-framework-devtools.py](scripts/fetch-framework-devtools.py) downloads each pinned archive from the `framework-devtools-pins` GitHub release, checks its SHA-256, and stages it. The app keeps the original code and assets, removes the upstream update URL, narrows host and content-script matches to loopback, and adds a Shaar DevTools bootstrap.

- **React Developer Tools 8.0.0:** [React source](https://github.com/facebook/react/tree/1d34f91dfde6bba84d08b683aaba164c7194dacb/packages/react-devtools-extensions), MIT; [license text](ThirdParty/FrameworkDevTools/licenses/react-LICENSE).
- **Vue.js DevTools 7.7.7:** [Vue DevTools source](https://github.com/vuejs/devtools/tree/v7.7.7), MIT; [license text](ThirdParty/FrameworkDevTools/licenses/vue-LICENSE). Vue DevTools v7 supports Vue 3.
- **Angular DevTools 1.22.1:** [Angular DevTools source](https://github.com/angular/angular/tree/5ac4cf7b546df2d26c7fe33ac70934c2f26ede84/devtools), MIT; [license text](ThirdParty/FrameworkDevTools/licenses/angular-LICENSE). The bundled Material Symbols Outlined font has an Apache-2.0 license at `FrameworkDevTools/angular/third_party/fonts.google.com/material-symbols-outlined/LICENSE`.

## axe-core

- **Component:** axe-core 4.14.0, bundled for on-demand Inspector audits.
- **Source:** [dequelabs/axe-core v4.14.0](https://github.com/dequelabs/axe-core/releases/tag/v4.14.0); package integrity and the bundled file hash are recorded in [the pin](ThirdParty/axe-core/pin.json).
- **License:** MPL-2.0.
- **License text:** [ThirdParty/axe-core/LICENSE](ThirdParty/axe-core/LICENSE).
- **Third-party notices:** [ThirdParty/axe-core/LICENSE-3RD-PARTY.txt](ThirdParty/axe-core/LICENSE-3RD-PARTY.txt).
- **Use:** injected into the inspected page only for the duration of a user-started audit; its `window.axe` global is restored or removed afterward.

## EasyPrivacy tracker domain rules

- **Component:** domain rules from EasyPrivacy tracking-server lists, with a short supplemental list, bundled as `Resources/Privacy/tracker-domains.json` for private-window tracker protection.
- **Source:** [easylist/easylist](https://github.com/easylist/easylist); the upstream revision and source file hashes are recorded in the data file.
- **License:** [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/).
- **License text:** [Creative Commons legal code](ThirdParty/TrackerRules/CC-BY-SA-3.0.txt).
- **Attribution:** The EasyList authors (https://easylist.to/).

## Arcusis Sans

- **Component:** `ArcusisSans.ttf`, the variable font of the launch animation, bundled in `Resources/Fonts`.
- **Source:** Arcusis Sans is based on [Rubik](https://github.com/googlefonts/rubik).
- **License:** SIL Open Font License 1.1. Copyright 2015 The Rubik Project Authors.
- **License text:** [Resources/Fonts/OFL.txt](Resources/Fonts/OFL.txt), also included in the app bundle beside the font.
