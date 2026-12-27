# The Xcode that CI builds with

Everything that CI compiles uses the newest Xcode, the same one as the app we ship. `.github/xcode.json` names the runner, the version and the build number in one line. An update changes that line and nothing else.

`scripts/ci-plan.py` gives the runner to every job. `ci-setup` runs `scripts/ci_xcode.py`, which selects `/Applications/Xcode_<version>.app` and fails when the build number is another one. Before an update, look up version, build number and link in the [list of the runner image](https://github.com/actions/runner-images/tree/main/images/macos).

## Jobs that stay on macOS 26

`Tests/CIPipelineTests/test_ci_xcode.py` lists them. A new macOS job that is not in the list uses the pinned Xcode.

- **CodeQL for Swift.** CodeQL cannot follow a build with Swift 6.4 ([GitHub's note](https://github.com/orgs/community/discussions/210464)), so it keeps the Xcode of its image. The code has to build with both.
- **Shipping executable excludes verification probes.** It builds with CodeQL's command (`scripts/codeql-build.py full`), so a pull request learns that CodeQL could not compile it. Move it only together with CodeQL.
- **The engine shards.** They run the bundle of the newest Xcode on the oldest macOS that Shaar supports.
- **Tests that read text** and the picture shards. They share one debug build from the job `debug-tests`. They check a picture by reading its text, which the hosted Macs with macOS 27 cannot do.
- **Real window tests.** They drive the finished app; only their small helper is compiled there. See [[Real_Window_Tests]].

## Tests that read text

On the hosted `xcode-27` runner `VNRecognizeTextRequest` fails at the accurate level, and a WebKit canvas comes back empty unless it asks for `willReadFrequently`. Both work on `macos-26` and on a real Mac with macOS 27. The tests that read text are named in `TEXT_READING_TESTS` (`scripts/ci_support.py`); a new one that is missing there fails with `nilError` in the unit tests. A picture test can also report `InvalidTransition`, which is an error that Apple's gesture code throws and catches; the manifest of the pictures names the real one. When the runner image gets a newer macOS, try the pinned Xcode again.

## A build that stands still

The build system can stop while it plans the modules. `build_swift_tests` in `scripts/ci-stage.py` watches it: after five minutes without output it samples, stops and starts the build once more, with a warning. A second standstill fails, and a build with an error is never repeated.

Cache keys contain the identity of the toolchain, so the first runs after an update build everything again.

Related: [[CI_Pipeline]], [[Build_And_Run]].
