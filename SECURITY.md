# Security policy

## Report a vulnerability

Use [GitHub Security Advisories](https://github.com/arcusis/shaar/security/advisories/new)
to report a suspected vulnerability privately. Keep details out of public issues,
pull requests and discussions until a fix is available.

Please include the following information when safe to share.

- Shaar version and build number from **Shaar → About Shaar**, or the commit you built
- macOS version and whether you use the website download or the Mac App Store edition
- Potential impact, steps to reproduce and any necessary settings
- A minimal example with synthetic data, if available

Remove credentials, cookies, access tokens, private URLs and personal information
from reports and attachments. Maintainers will follow up through the advisory.

## Updates and support

Shaar is under active development. The project has no fixed support window or
guaranteed security update schedule. Each release includes a specific Chromium
build. Updating Shaar also installs any engine updates included in that release.

For the website download, choose **Shaar → Check for Updates…**. For the
Mac App Store edition, check for updates in the App Store.

## Security checks and limitations

The repository runs CodeQL for Swift, Python and GitHub Actions, along with
pull request tests and secret scans. The merge queue requires CI to pass.
Independent review is not required for every change.

Chromium runs its own fuzz tests. Shaar has no dedicated fuzz target for
its browser import code and has no OpenSSF Best Practices badge.
