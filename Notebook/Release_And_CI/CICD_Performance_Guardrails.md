# CI/CD performance guardrails

**0.3.7 decisions for the pipeline redesign.** [Base coverage](../../scripts/ci_base_coverage.py) currently permits a 25-minute wait, [stage commands](../../scripts/ci-stage.py) include fixed job counts and [CI setup](../../.github/actions/ci-setup/action.yml) caches both products and dependencies. Apply these criteria when replacing those paths.

## Reuse inputs safely

- Cache a compact `coverage.json` below 200 KB by exact base commit SHA. Validate toolchain, schema, producer and coverage configuration before comparison. Never poll for 25 minutes and then rebuild the base in each candidate job. On a miss, identify the missing baseline and use one trusted producer. A missing baseline cannot pass a coverage gate.
- Cache immutable `org.swift.swiftpm` dependencies by platform, architecture, toolchain and package inputs. Avoid repeated transfers and eviction of a roughly 10 GB `.build` tree. Compare cold and warm restores, including a lockfile change.
- Calculate Swift `--jobs` from available CPUs and memory with headroom for linking. Never hard-code `--jobs 2` as the CI concurrency policy. Keep deliberately serialized timing tests independent of build parallelism.

## Queue and fork behavior

Use **HEADGREEN** to require passing checks on the actual merge-queue head. Invalidate evidence when the candidate SHA changes. Verify the exact production commit before reusing queue results for a release.

Route external forks to an accessible `macos-26` runner before scheduling. Never leave fork checks queued on a restricted `xcode-27` label. Select a compatible toolchain, report the effective versions and withhold privileged credentials. Test fork, same-repository, merge-group and production events independently, including an unavailable runner and stale coverage.

See [[CI_Pipeline]], [[CI_Xcode]], [[Coverage_Determinism]] and [[Releasing]].
