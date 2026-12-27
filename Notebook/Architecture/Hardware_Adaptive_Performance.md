# Hardware-adaptive performance

**0.3.7 design decision.** Derive work budgets from the current Mac, power state and window display. The reference range extends from an 8 GB M1 MacBook Air to a 512 GB Mac Studio with an Ultra chip. These are test configurations, not measured capacity guarantees.

## Runtime policy

- Start with physical memory and available cores. Bound live renderers, caches and parallel background jobs separately. On memory pressure, reclaim speculative work first. Preserve unsaved state, active media and explicit Keep Alive policy.
- Reassess on AC connection, battery use, Low Power Mode and thermal-state changes. AC power alone cannot justify additional work during thermal throttling. Restore concurrency gradually after recovery to avoid repeated eviction and warmup.
- Evaluate the display for each window. At 120 Hz, ProMotion allows about 8.33 ms per frame. At 60 Hz, a 5K Studio Display or 6K Pro Display XDR allows about 16.67 ms, with potentially more pixels to composite. Use actual cadence and back off when occluded.
- Keep layout in points. Recompute backing pixels at the destination window’s `backingScaleFactor`. Treat Display P3 gamut and extended dynamic range (EDR) as independent capabilities. Preserve color profiles and provide an SDR path when EDR headroom disappears.

## Regression checks

Move a playing page and a Split View between displays, then disconnect a display and repeat after sleep. Record frame intervals, dropped frames, peak memory and energy use under each power state. Check pixel alignment and color conversion separately. A high-memory workstation cannot establish the battery or thermal behavior of a fanless laptop.

See [[120Hz_Rendering_And_Resize_Guardrails]], [[Workspace_Scale_Benchmarks]] and [[Engine_74_Performance_And_PGO]].
