# Versions

Use the Shaar application version (for example, `0.3.8`) for installation and bug reports. The updater and build scripts use separate identifiers.

| Number | Example | What it is | Who needs it |
| --- | --- | --- | --- |
| Shaar version | `0.3.8` | The app you download and install. The release tag is `v0.3.8`. | Everyone |
| Build number | `15` | Increases with each release to establish update order. Gaps are valid. | The updater |
| Engine build | `engine-159.0.8154.113-shaar.84` | Shaar's own build of Chromium 159.0.8154.113, the 84th in its series. | The build scripts |
| App Store engine build | `engine-157.0.8103.51-mas.6` | The same kind of build, for the Mac App Store edition. | Maintainers who build that edition |
| Mac App Store version | `1.0` | The version of the Mac App Store edition, separate from the Shaar version. | Users of that edition |

These examples follow the Shaar 0.3.8 release configuration. See [[Releasing]] for published builds. **Shaar → About Shaar** shows your version, with the build number in parentheses.

## Shaar releases

Download Shaar from the [latest release](https://github.com/arcusis/shaar/releases/latest). Each release can contain both new features and fixes. Planned work is in the [GitHub milestones](https://github.com/arcusis/shaar/milestones).

## Engine builds

The [full release list](https://github.com/arcusis/shaar/releases) also contains engine builds, marked as prereleases. Build scripts consume these archives directly. They contain no installable application. The same restriction applies to `framework-devtools-pins`, which holds extension packages the build scripts download.

`ThirdParty/ChromiumEngine/pin.json` names the engine build that the source uses. `appstore-pin.json` in the same folder names the one for the Mac App Store edition. An engine build can be published without ever shipping in a Shaar release.

## Mac App Store edition

This edition has its own version, starting at 1.0, set in `scripts/release-appstore.sh`. Its build number comes from the same setting as the main app, `SHAAR_BUILD_VERSION` in `scripts/release-config.sh`, so a build number alone does not tell you which edition you have.

The release process and the table of published releases are in [[Releasing]]. Related: [[Engine_Source_Build]], [[Engine_MAS_Build]].
