# AI speed, token economy and full browser control

**0.3.7 design decisions.** The performance figures below are reported observations without a reproducible benchmark in this revision. [[AI_Control]] describes the current CLI and MCP contract.

## Latency and backpressure

| Failure mode | Required behavior | Regression check |
| --- | --- | --- |
| Large replies occupy the main thread | Copy borrowed bytes before the callback returns in [ChromiumDevTools.mm](../../Sources/ChromiumBridge/ChromiumDevTools.mm). Decode JSON off the main thread and revalidate the target before completing once. | Compare main-thread occupancy with the same payload. The reported change was 45 ms to 0.29 ms. Measure end-to-end latency separately. |
| A background click stalls Chromium for about 5 s | Omit the preliminary `mouseMoved` in background tabs. Retain hit testing, explicit hover and button release on cancellation. | Compare foreground and background clicks, including obscured and stale targets. |
| A text wait repeatedly forces layout | Install a `MutationObserver`, check immediately, then reevaluate on relevant changes with zero polling. Disconnect on success, timeout, cancellation or navigation. | Test hidden text and rendered line breaks. Never short-circuit with `textContent && innerText`. DOM text and rendered text can differ. |
| A slow client occupies a worker | Use nonblocking Unix sockets (`O_NONBLOCK`), 256 KB buffers and `DispatchSourceWrite` to resume partial writes after `EAGAIN`. Never block `DispatchQueue.global()` on a peer. | Stop reading a large reply. A second client must remain responsive. Disconnect must release the source and descriptor exactly once. |

## Command and context budget

- Route snapshots through a six-plugin distiller. Keep stable references, expose truncation with `--max-tokens`, invalidate `--diff` baselines on navigation and report each result in a batch. Compare tokens per completed task and round trips against a full snapshot.
- Generate Set-of-Mark overlays in pure Swift. Bind marks to a document and viewport. Use CDP drag events for page interaction and evaluate W3C WebMCP tools through the same permission and cancellation checks.
- Define **100% full browser control** as a coverage target. Exercise nested folder operations, tab pinning, Profile create/read/update/delete (CRUD) and Settings through both CLI and MCP. Verify outcomes against native state, including partial failures and restart. Private windows, user stop and consent restrictions remain mandatory.

See [[Agent_Background_Pages]], [[Agent_Page_Record]] and [[Profile_Space_Isolation]].
