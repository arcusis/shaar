# Shaar engine ABI conventions

The C ABI defines the contract between the app and Chromium. The header `ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h`, with the patches applied, is authoritative where it differs from this note. See [[Engine_Layer]].

## Version and naming

- Export C linkage only, with `shaar_` function/type names, `SHAAR_` constants, and default visibility limited to reviewed functions. Keep Chromium C++ and Objective-C types private. The macOS host view is the one opaque `void *` exception; the ObjC bridge treats it as a **borrowed** `NSView *`.
- The ABI major is 1. Major breaks layout or meaning; minor only appends struct fields, enum values, operations or event kinds. Never renumber or reuse a published number. Every exposed enum member has an explicit value.
- `shaar_config`, `shaar_scope`, `shaar_error`, `shaar_result`, and `shaar_event` carry a `uint32_t size` field. The caller supplies its known size; the engine checks the minimum known prefix and writes no more than the supplied size. Negotiate major/minor at engine creation before any handle is used. Reject an unsupported major with `SHAAR_UNSUPPORTED_ABI`; gate newer operations and fields by negotiated minor.
- All strings and JSON are UTF-8, length-delimited `shaar_bytes` with no reliance on NUL termination. Define per-operation JSON schemas and `schemaVersion` for payloads. Unknown fields that could change authorization, ownership or persistence must fail validation. Keep an explicit C enum dispatch or typed C function for each capability; do not use dynamic method-name strings.


What each newer minor version added, where the app still asks for it:

| Minor | Adds |
| --- | --- |
| 25 | `on_bounded_window_request` in `shaar_config`, read only when `size` covers it ([[Native_Window_Ownership]]). |
| 26 | `shaar_tab_open_file` for local files that the app opens; `shaar_tab_open` stays closed to `file:` ([[File_Tabs]]). |
| 27 | `decision` (`allow`, `dismiss`, `block`) in the answer to a media permission ([[Media_Consent]]). |
| 28 | DevTools capability for automation by AI agents. |
| 29 | Files dropped on a page ([[Dropped_File_Tab_Provenance]]); pages that a private page opens. |
| 30 | The `installDeclined` extension event ([[Extension_Consent]]); `all: true` in `SHAAR_OP_HISTORY_DELETE`; an answer after clearing cache or site data. |
| 31 | Tabs without the local network ([[Tabs_Without_Local_Network]]); the layout metrics command for agents ([[Agent_Background_Pages]]). |
| 32 | The system picker for sharing a window or a screen ([[Media_Consent]]). |
| 33 | Every website question is bound to its document, so a page in another Space can ask and wait. |
| 34 | The history is kept for the time the app names, listed by day, and deleted by time or website ([[Engine_Module_history]]). |
| 35 | The number of pages of each day. |

## Handles and scope

- A process owns one `shaar_engine`; it owns many regular `shaar_profile` handles. Each profile is bound to one canonical directory and one Shaar UUID for its lifetime. Opening the same directory under a different ID, or rebinding an ID to a different directory, is a typed conflict. There is no default-profile fallback.
- A `shaar_private_session` is a first-class OTR handle created from exactly one regular profile, with its own Shaar UUID and explicit close. It is not a path alias, `offTheRecord` Boolean, or inferred tab property. The ABI permits one live private session per parent profile; its multiple private windows/tabs attach explicitly to that session, matching their shared OTR store. A different concurrent session ID is a conflict. Closing the session destroys its OTR state after owned windows/tabs and pending requests finish or cancel.
- Every profile/session operation takes an explicit `shaar_scope` containing **exactly one** regular profile or private-session handle; engine creation and scope opening are lifecycle exceptions. A regular native window may host tab groups from several regular profiles and switch its active profile, while a private window stays bound to one private session. A tab's scope and the window's allowed binding are checked before work starts and again before asynchronous completion. A stale handle returns `SHAAR_NOT_FOUND`; a live handle in another scope returns `SHAAR_WRONG_PROFILE` or `SHAAR_WRONG_SESSION`. No lookup by a download, bookmark, extension or tab ID can silently choose a profile.
- Engine handles own child handles; `close` is explicit and idempotent only where the header says so. After a final close event, no callback may expose the closed handle. Shutdown cancels requests, emits final close events, invalidates children and detaches borrowed views before releasing callback contexts. State whether each per-module operation is legal for private sessions; persistence-sensitive operations should return `SHAAR_PRIVATE_DISALLOWED` unless explicitly designed for OTR.

## Errors and requests

- Every synchronous call returns `shaar_error_code` and can fill a size-checked `shaar_error`. Asynchronous calls report the same typed code in `shaar_result`; immediate argument/scope failure returns synchronously and must **not** later invoke the completion. Accepted requests receive one completion, including cancellation, unless engine shutdown explicitly invalidates the caller's callback context under a documented teardown rule.
- Core codes: `SHAAR_OK`, `SHAAR_INVALID_ARGUMENT`, `SHAAR_UNSUPPORTED_ABI`, `SHAAR_NOT_READY`, `SHAAR_NOT_FOUND`, `SHAAR_WRONG_PROFILE`, `SHAAR_WRONG_SESSION`, `SHAAR_PRIVATE_DISALLOWED`, `SHAAR_POLICY_BLOCKED`, `SHAAR_PERMISSION_DENIED`, `SHAAR_CONFLICT`, `SHAAR_CANCELLED`, `SHAAR_IO_ERROR`, `SHAAR_CHROMIUM_ERROR`, `SHAAR_SHUTTING_DOWN`, and `SHAAR_UNSUPPORTED_CAPABILITY`. The last code means this ABI exists but the pinned engine or platform has no implementation of the requested capability; it is distinct from ABI negotiation and managed policy. Module specs may propose more codes with a concrete recovery distinction. `platform_code` is diagnostic; `message` is for logs, not localized UI copy. Never turn a malformed response or an empty payload into success.
- The ObjC++ bridge applies these rules. One parser, `ShaarPayloadObject` in `ChromiumShaarReplyRegistry.h`, turns a reply into a JSON object; an empty or malformed payload is a failure, never `{}` or `ok`, so every successful reply carries a versioned object. A refusal keeps the engine's own code as the `NSError` code up to Swift, and the engine's message goes to the debug description, because it is for logs.
- Every request goes through `-submitScope:window:tab:operation:json:reply:error:`. An answer to a prompt that needs no reply passes `nil` as completion, never an empty block; its failure is still written to the unified log (subsystem `com.arcusis.browser`, category `EngineRequests`) and passed to `onRequestFailure`. Source checks are in `Tests/ShaarEngineSourceBuildTests/test_bridge_failure_propagation_source.py`.

- Caller-generated `shaar_request_id` values are unique among outstanding requests in one engine instance. Completion carries the same ID. Cancellation is best effort but yields one terminal completion; the Swift adapter rejects stale responses by request ID and scope/generation. Prompt events carry a request ID, target scope/handles and expiry, and only the matching live target may answer.

## Threading and one event stream

- Startup entry points run on the macOS main thread; after Chromium initializes its UI thread, engine operations, callbacks and borrowed view access stay serialized there. The adapter asserts the appropriate phase/thread. An accepted async request never calls its completion inline; events are emitted after the relevant state mutation, not while a tab strip observer is reenterable. Preserve the current deferred tab-strip reconciliation behavior.
- Register **one** `shaar_event_fn` at engine creation. All module events flow through it: engine, profile, private session, window, tab, navigation, find, permission, download, bookmark, history, site data, extension, DevTools and media. There are no second per-module sinks. Event `sequence` increases monotonically within the engine instance; the adapter copies borrowed payloads during callback and dispatches to existing Swift models afterward.
- Every profile-scoped event carries the parent regular profile UUID; a private event also carries its private-session UUID. Only engine-wide events may omit the profile UUID. Window/tab IDs are included when relevant. The dispatcher rejects mismatched ownership and never routes a private event into regular downloads, history, bookmarks or settings caches. Event payloads have a `kind` and `schemaVersion`, contain no secrets or raw profile paths, and distinguish change, removal, failure and final close.
- A result callback and event can arrive in either order unless a module contract explicitly defines the ordering. Module specs must state mutation acknowledgement, watch invalidation, cancellation, navigation/close race and restart behavior. Swift model updates coalesce invalidations and discard stale generations.

## Numeric IDs copied into the app

The bridge holds hand-copied engine numbers: the `shaar_devtools_command` IDs sent with `SHAAR_OP_DEVTOOLS_CALL` (an explicit method-to-ID table in `ChromiumDevTools.mm`), and `SHAAR_OP_DEVICE_CHOOSER_DECISION` 1600, which the layer header does not declare. Never derive a command ID from list position: patches insert members, and `Page.handleJavaScriptDialog` is 45, so `DOM.requestChildNodes` is 46 and `Page.disable` is 63 (patches 0022, 0031, 0034).

`Tests/EngineMigrationTests/test_devtools_command_ids.py` applies the `source-build.json` patch series to the layer's `shaar_engine.h` and `shaar_devtools.cc` and compares every ID the app sends with the result, so a renumbered patch fails the test instead of sending another command. When a patch adds a command, add its entry to the bridge table.
