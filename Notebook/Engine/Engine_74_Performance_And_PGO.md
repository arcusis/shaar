# Engine 74 performance and PGO

**Shaar 0.3.7.** [The engine pin](../../ThirdParty/ChromiumEngine/pin.json) selects Chromium 157.0.8103.51 build `shaar.74`. [The source builder](../../scripts/build-chromium-157-source.py) enables profile-guided optimization (`chrome_pgo_phase = 2`) and ThinLTO (`use_thin_lto = true`) for Apple silicon. Verify the build receipt and the embedded framework against the pin before publishing.

## Build and graphics policy

- Use `chrome_pgo_phase = 2` for profile-guided optimization (PGO) with a compatible, pinned profile. Record the profile identity, toolchain and target architecture. Never substitute `-Ofast` or `-ffast-math`. Changes to floating-point semantics can alter observable results.
- Treat Skia Graphite (`SkiaGraphite`) over Dawn Metal as a measured backend choice. With `disable_fieldtrial_testing_config` enabled, a testing field trial cannot establish the shipping default. Record the active backend and verify fallback, rendering fidelity and memory pressure.

## C++ changes and regression tests

| Area | Decision | Evidence required |
| --- | --- | --- |
| Navigation | Gate `WarmupSpare` renderer creation on resources and power state. Drop speculative work under pressure. | Compare cold and warm navigation latency, idle memory and energy. |
| Native views | Eliminate the reported 3–4 redundant `NSView` reparenting passes. Keep a stable owner through layout. | Count attach and detach operations per selection, including fullscreen return. |
| Live resize | Coalesce `UpdateCovers()` work during `inLiveResize`. Repeated full scans across W windows produce O(W²) work. Reconcile final visibility on exit. | Vary window count and check both call counts and final occlusion. |
| DevTools | Transfer owned results with `std::move` in `shaar_devtools.cc` instead of deep `Clone()` calls. Never move from borrowed or shared state. | Compare large reply bytes, allocations and cancellation behavior. |
| Network tooling | Add capability-scoped `Fetch.*` handling and native server-sent events (SSE). Release paused requests on detach. | Exercise redirects, split UTF-8 chunks, cancellation and target loss. |

See [[Engine_Source_Build]], [[Engine_ABI_Conventions]], [[120Hz_Rendering_And_Resize_Guardrails]] and [[Engine_Test_Strategy]].
