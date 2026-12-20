# Versions

The Shaar version, such as `0.3.4`, is the only number you need to install Shaar or report a problem. The other numbers serve the update system and the build scripts.

| Number | Example | What it is | Who needs it |
| --- | --- | --- | --- |
| Shaar version | `0.3.4` | The app you download and install. The release tag is `v0.3.4`. | Everyone |
| Build number | `11` | Rises with every Shaar release, so the updater can tell which copy is newer. It can skip numbers. | The updater |
| Engine build | `engine-157.0.8103.51-shaar.67` | Shaar's own build of Chromium 157.0.8103.51, the 67th in its series. | The build scripts |
| App Store engine build | `engine-157.0.8103.51-mas.6` | The same kind of build, for the Mac App Store edition. | Maintainers who build that edition |
| Mac App Store version | `1.0` | The version of the Mac App Store edition, separate from the Shaar version. | Users of that edition |

The examples date from Shaar 0.3.4. **Shaar → About Shaar** shows your version, with the build number in parentheses.

## Shaar releases

Download Shaar from the [latest release](https://github.com/arcusis/shaar/releases/latest). Each release can contain both new features and fixes. The release after 0.3.5 is 0.3.6.

Planned work is in the [GitHub milestones](https://github.com/arcusis/shaar/milestones): [Shaar 0.3.5](https://github.com/arcusis/shaar/milestone/6), [Shaar 0.3.6](https://github.com/arcusis/shaar/milestone/7) and [Mac App Store 1.0](https://github.com/arcusis/shaar/milestone/8).

## Engine builds

The [full release list](https://github.com/arcusis/shaar/releases) also contains engine builds, marked as prereleases. They are there because the build scripts download them. They are not apps and cannot be installed. The same goes for `framework-devtools-pins`, which holds extension packages the build scripts download.

`ThirdParty/ChromiumEngine/pin.json` names the engine build that the source uses. `appstore-pin.json` in the same folder names the one for the Mac App Store edition. An engine build can be published without ever shipping in a Shaar release.

## Mac App Store edition

This edition has its own version, starting at 1.0, set in `scripts/release-appstore.sh`. Its build number comes from the same setting as the main app, `SHAAR_BUILD_VERSION` in `scripts/release-config.sh`, so a build number alone does not tell you which edition you have.

The release process and the table of published releases are in [[Releasing]]. Related: [[Engine_Source_Build]], [[Engine_MAS_Build]].
