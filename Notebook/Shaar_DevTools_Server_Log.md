# DevTools Server log panel

The Server log panel (`front_end/panels/shaar/server-log/`, #1594) replaces the log tap of the retired SwiftUI Console. It tails one local log file and adds each new line to the inspected page's Console, so dev server output and page logs share one list.

## How it reads the file

Connect log file… calls `showOpenFilePicker` in the DevTools frontend. Chromium shows the system open panel, which also grants the App Store sandbox read access to the picked file. Do not switch to a typed path read through `loadNetworkResource`. Chromium allows `file://` there for the local frontend, but the sandboxed build cannot read a path the user did not pick.

`LogTail` keeps the old reader's limits: it reads at most 128,000 bytes and returns at most 80 lines per poll, and it keeps at most 4,096 characters per line. A file that grew past that window skips to its newest bytes and drops the partial first line. A file that got shorter is read again from the start. A file rotated and refilled past the old size between two polls cannot be told apart by size, so reading goes on from the old offset; the Swift reader did the same. UTF-8 is decoded across reads, so a character split between two polls stays whole. The read position, the partial line and the decoder only change after the bytes arrive, so a failed read leaves the tail where it was.

`ServerLogTap` polls every 250 ms and keeps running while the panel is hidden. The `File` from `getFile()` is a snapshot: if the writer changes the file before the slice is read, the read fails with `NotReadableError`. A busy dev log does that often, so the tap retries on the next poll and gives up only after 40 such failures in a row (ten seconds). Any other failure, such as `NotFoundError` for a deleted file or `NotAllowedError` for lost permission, stops the tap and the panel says so. The tap also stops on disconnect and when DevTools closes. A read that finishes after a disconnect or a reconnect to another file is dropped.

## How lines show in the Console

Each line is a `ConsoleMessage` with source `other`, level `info`, no runtime model, and the URL `server-log:///<file name>`. The Console sidebar groups the lines under the file name, and `url:server-log:///dev.log` in the filter shows only those lines. Without a runtime model the row has no source link. The lines belong to the page target's console model, so they clear on navigation unless Preserve log is on. With no page target (between navigations, or when inspecting a worker or Node target) the tap keeps the newest 80 lines, sends them once a page target is back, and the panel says no page is open to show them.

The `url:` filter matches a case-insensitive substring of the message URL, and the sidebar names each URL group with `ParsedURL.displayName`, which is the file name for `server-log:///dev.log`. The file name is percent-encoded in the URL, so the filter hint for `my server.log` is `url:server-log:///my%20server.log` and stays one filter token.

## Verification

The unit suite runs in a standalone `devtools-frontend` checkout, as [[Shaar_DevTools_Frontend_Panel]] describes. A headless capture can load `out/Default/gen/front_end/devtools_app.html?ws=…` over local HTTP against a Chrome for Testing page started with `--remote-allow-origins=*`, then connect the tap to a stand-in handle whose `getFile()` returns a `Blob`. That check covers the tap and the Console rows. The `url:` filter and the sidebar group were checked with the real `ConsoleFilter` and `ConsoleFilterGroup` in a scratch unit test in `panels/console`, not with a capture. Neither check covers the system open panel, which needs a visible window.

Engine 66 is the first engine that carries the panel. `scripts/test-server-log.py` (registry runner `server-log`, flag `--probe-server-log`, `ServerLogProbe.swift`) proves it in the shipped frontend: a hidden launch opens the engine's DevTools for a loopback page that logs one line, checks the frontend registers `shaar-server-log` and has `showOpenFilePicker`, then answers the picker with a stand-in handle and connects through the panel's own `connectLogFile()`. It checks the two startup lines and a line appended later reach the page target's `ConsoleModel` with the `server-log:///dev.log` URL, source `other` and level `info`, next to the page's own message, and captures the panel and the Console. The probe drives the frontend with two testing-only operations added in ABI 1.24: `SHAAR_OP_PROBE_DEVTOOLS_FRONTEND_EVALUATE` (1088) runs `Runtime.evaluate` in the DevTools frontend of a selected, owned fixture tab, and `SHAAR_OP_PROBE_DEVTOOLS_FRONTEND_CAPTURE` (1089) captures it; both need `SHAAR_ENGINE_TESTING=1`. DevTools is English only, so there is no Hebrew case.

Related: [[Shaar_DevTools_SwiftUI_Retirement]], [[Shaar_DevTools_Frontend_Panel]].
