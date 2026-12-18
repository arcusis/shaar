# DevTools Server log panel

The Server log panel (`front_end/panels/shaar/server-log/`, #1594) replaces the log tap of the retired SwiftUI Console. It tails one local log file and adds each new line to the inspected page's Console, so dev server output and page logs share one list.

## How it reads the file

Connect log file… calls `showOpenFilePicker` in the DevTools frontend. Chromium shows the system open panel, which also grants the App Store sandbox read access to the picked file. Do not switch to a typed path read through `loadNetworkResource`. Chromium allows `file://` there for the local frontend, but the sandboxed build cannot read a path the user did not pick.

`LogTail` keeps the old reader's limits: it reads at most 128,000 bytes and returns at most 80 lines per poll, and it keeps at most 4,096 characters per line. A file that grew past that window skips to its newest bytes and drops the partial first line. A file that got shorter is read again from the start. UTF-8 is decoded across reads, so a character split between two polls stays whole. `ServerLogTap` polls every 250 ms and stops when the user disconnects, when a read fails, or when DevTools closes. It keeps running while the panel is hidden.

## How lines show in the Console

Each line is a `ConsoleMessage` with source `other`, level `info`, no runtime model, and the URL `server-log:///<file name>`. The Console sidebar groups the lines under the file name, and `url:server-log:///dev.log` in the filter shows only those lines. Without a runtime model the row has no source link. The lines belong to the page target's console model, so they clear on navigation unless Preserve log is on. With no page target the lines are dropped and not counted.

## Verification

The unit suite runs in a standalone `devtools-frontend` checkout, as [[Shaar_DevTools_Frontend_Panel]] describes. A headless capture can load `out/Default/gen/front_end/devtools_app.html?ws=…` over local HTTP against a Chrome for Testing page started with `--remote-allow-origins=*`, then connect the tap to a stand-in handle whose `getFile()` returns a `Blob`. That check covers the tap and the Console rows. It does not cover the system open panel, which needs a visible window. It also does not prove the shipped Shaar engine, which carries the panel only after the next engine build.

Related: [[Shaar_DevTools_SwiftUI_Retirement]], [[Shaar_DevTools_Frontend_Panel]].
