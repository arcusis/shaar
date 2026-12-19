# Security policy

Shaar is under active development. No fixed support window or security update
service is currently promised. The bundled Chromium engine is pinned; a pin does
not provide ongoing security updates.

## Report a vulnerability

Report suspected vulnerabilities privately through
[GitHub Security Advisories](https://github.com/arcusis/shaar/security/advisories/new).
Include the affected Shaar version (**Shaar → About Shaar**) or commit, impact, and reproducible steps when safe.
Do not open a public issue for an unpatched vulnerability.

The maintainers will review reports and coordinate a response through the
advisory. Do not include secrets or unrelated personal information in reports.

## Accepted Scorecard findings

These OpenSSF Scorecard results fall short of a perfect score on purpose.
Each one is a posture signal about project process. Adding a tool whose only
job is to move the number is out of scope.

Fuzzing. Shaar does not yet have a parser of its own that a fuzzer should
target. The pinned Chromium engine is already fuzzed by the Chromium project.
A placeholder fuzz target in this repository would not exercise Shaar.

CII Best Practices. The project has no OpenSSF Best Practices badge. Publishing
a badge before the criteria are met, including required review and project age,
would not make the release safer.

Maintained. Scorecard scores this at 0 until a repository is 90 days old. This
repository was created on 2026-10-24, so the score cannot rise before
2027-01-22 no matter how often the code changes. Development is active.

Code review. Some recent production commits do not have a second person's
approval. The repository ruleset requires the CI status check and the merge
queue. Pull-request review is a separate setting that the ruleset leaves unset.

SAST and CI tests. CodeQL for Swift, Python, and Actions, and the pull-request
test workflows, are already running. Scorecard gives both checks 9 because 28
of the last 30 commits were covered. The missing two are historical. A second
scanner would not close that gap.
