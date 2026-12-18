# Security posture

The accepted OpenSSF Scorecard findings, and the reason each one is accepted, are in [SECURITY.md](../SECURITY.md). This note records which Scorecard checks that decision covers.

| Check | Issue | Decision |
| --- | --- | --- |
| Fuzzing | #1022 | Accept. No Shaar-owned fuzz target. |
| CII Best Practices | #1023 | Accept. No badge until the criteria are met. |
| Maintained | #1024 | Accept until 2027-01-22. Scorecard scores this check at 0 until a repository is 90 days old, and the repository was created on 2026-10-24. |
| Code review | #1025 | Accept. The check needs a second person's approval on commits. |
| SAST | none | Accept. CodeQL already covers 28 of the last 30 commits. |
| CI tests | none | Accept. Pull-request tests already cover 28 of the last 30 commits. |

The production merge-queue ruleset is checked in as `.github/production-ruleset.json`. It requires the `CI required` status check and a merge queue. It does not require pull-request review, so it does not change the Code review score.

`scripts/check-release-ci.py` blocks a release while any code-scanning alert is open. Dismissing an accepted alert, with the reason in SECURITY.md, clears that gate. A later Scorecard upload can reopen an alert when GitHub treats the same finding as new.

Secret scanning in this repository uses Gitleaks in the commit and CI gates; see [[Commit_Gates]]. Release signing, the hardened runtime, helper entitlements and the Sparkle signature check are described in [[Releasing]]. They run on the release host. This repository does not contain a notarized release artifact.

Unsafe navigation blocking and private-window disk isolation are proven before each upload on a verification bundle signed with the release signing steps (ad hoc on the probe host); see [[Shipping_Isolation_Proof]].

Related: [[Releasing]], [[CI_Pipeline]], [[Build_And_Run]].
