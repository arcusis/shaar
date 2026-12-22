# The Xcode that CI builds with

Everything that CI compiles uses the newest Xcode, the same one as the app we ship. `.github/xcode.json` names the runner, the version and the build number in one line. An update changes that line and nothing else.

How it gets to the jobs: `scripts/ci-plan.py` gives the runner to every job (`needs.plan.outputs.xcode_runner`, or the input `runner` of a reusable workflow). `ci-setup` runs `scripts/ci_xcode.py`, which selects `/Applications/Xcode_<version>.app` for the following steps and fails when the build number is another one. The version has to be named because the default of the image can be older.

Before an update, look at the [list of the image](https://github.com/actions/runner-images/tree/main/images/macos) for the version, the build number and the link in `/Applications`.

## Jobs that stay on macOS 26

`Tests/CIPipelineTests/test_ci_xcode.py` lists them. A new macOS job that is not in the list has to use the pinned Xcode.

- **CodeQL for Swift.** CodeQL cannot follow a build with Swift 6.4, on any macOS, and no build at all on macOS 27 ([GitHub's note](https://github.com/orgs/community/discussions/210464)). It keeps the Xcode of its image, 26.6 with Swift 6.3.3 in December 2026. So the code has to build with both.
- **Shipping executable excludes verification probes.** CodeQL runs only after a merge. This job runs before it, on the same Xcode, and also builds with the command of CodeQL (`scripts/codeql-build.py full`). It is what tells a pull request that CodeQL could not compile it. Move it only together with CodeQL.
- **The four engine shards.** They run the bundle that the newest Xcode built, on the oldest macOS that Shaar supports. The bundle is bound to the toolchain of the job that built it, which passes its identity on (`CI_BUNDLE_TOOLCHAIN_ID`).
- **Real window tests.** They drive the finished app. Only their small helper is compiled there. See [[Real_Window_Tests]].

## A build that stands still

Its build system can stand still while it plans the modules: no output and no processor time. We saw it twice with 27.3, on a busy Mac with two builds at once. [Another project](https://github.com/jubishop/podhaven/issues/1091) reports the same picture. The builds of the test targets are therefore watched (`build_swift_tests` in `scripts/ci-stage.py`). After five minutes without output the build is sampled, stopped and started once more, and the run shows a warning. A second standstill fails, and a build with an error is never repeated.

The nightly dead-code scan no longer starts the build itself. It reads the index of a watched build.

## What a new version changes

Cache keys contain the identity of the toolchain, so the first runs after an update build everything again. Coverage builds the old commit and the new one in the same run with the same Xcode, so their numbers stay comparable from the first run on.

A run of "Source checks" by hand includes the check for CodeQL and the browsing smoke, so an update can be tried on a branch before it is merged.

Related: [[CI_Pipeline]], [[CI_Parallel_Verification]], [[Build_And_Run]].
