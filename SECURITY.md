# Security policy

This action runs a security scanner in your CI, often on pull requests from
people you don't know. We hold its own code to the same bar the scanner holds
the code it reads. Thank you for helping keep it, and the repositories that run
it, safe.

## Supported versions

We fix security issues in the latest release only. A fix ships as a new release,
and the major tag, such as `v1`, moves to it.

| Version | Supported |
| ------- | --------- |
| Latest `v1` release | ✅ |
| Older releases | ❌ |

If you pin the action to a commit SHA, update the pin to get the fix.
Dependabot's `github-actions` ecosystem opens that pull request for you.

A vulnerability in glance-scanner itself goes to
[glance-scanner's security policy](https://github.com/glance-labs/glance-scanner/security/policy).
If you can't tell which project it belongs to, report it here.

## Reporting a vulnerability

**Don't report security vulnerabilities through public issues, discussions, or
pull requests.**

Report it privately through GitHub instead:
**[Report a vulnerability](https://github.com/glance-labs/glance-scanner-action/security/advisories/new)**.
You can also open the Security tab and choose **Report a vulnerability**. For
how the form works, see
[GitHub's guide](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/report-privately).
That is the only channel. We don't take vulnerability reports by email.

A good report includes:

- the action version or commit SHA, and the runner OS
- the workflow step, with its `with:` inputs
- the files in the scanned repository that trigger the issue
- what happened, and what you expected to happen
- a minimal proof of concept, and the impact as you see it
- whether you think someone is exploiting it already

Use test data. Don't send us real secrets, and redact tokens and private paths
from any log you paste.

## What happens next

We are a small team, so these are targets, not guarantees:

- **3 business days:** we acknowledge your report.
- **10 business days:** we tell you whether we accept it, and our plan.
- **90 days:** the longest we aim to take to ship a fix for an accepted issue.
  Most take much less.

We keep you posted in the advisory thread. When the fix ships, we publish a
GitHub Security Advisory, with a CVE where one applies. We credit you in the
advisory unless you ask us not to. Give us the chance to ship a fix before you
disclose publicly. If we go quiet past these targets, say so in the thread and
we will agree on a date with you.

## Scope

In scope: anything where a scanned repository, or a pull request to it, harms
the workflow that runs the action, or breaks a promise the README makes. For
example:

- code from the scanned repository runs, or changes which glance-scanner gets
  installed (a planted `node_modules`, `.npmrc`, or `package.json`)
- text from the scanned repository runs as a workflow command, such as
  `::add-mask::`, `::set-env::`, or `::error::`, or sets a step output
- the action writes outside the workspace and `$RUNNER_TEMP`, for instance by
  following a symlink the repository commits
- the action exposes the workflow's `GITHUB_TOKEN`, or uses it for more than
  the SARIF upload
- an input value runs as shell code, or reaches the scanner as a flag the
  workflow author didn't write
- the action uploads a SARIF report from an incomplete scan, which closes open
  alerts
- a vulnerability in our release path or our own CI workflows

Out of scope, but please open a normal issue:

- **missed detections and false positives.** Report those to
  [glance-scanner](https://github.com/glance-labs/glance-scanner/issues).
- a finding that a pull request hides by editing `.glance/baseline.yml` or
  `.glance/allow.yml`, when the workflow doesn't set `ignore-tree-config: true`.
  The README documents this, and the change shows in the pull request's diff.
- vulnerabilities in actions we call, such as `actions/setup-node` and
  `github/codeql-action`, or in semgrep. Report those upstream, and tell us if
  our use of one makes it worse.
- issues that need an attacker who can already edit the workflow file, its
  inputs, or the runner
- denial of service from deliberately huge input, unless it harms the runner
  beyond the scan itself

## Safe harbor

If you act in good faith, test only against your own repositories and runners,
and follow this policy, we will not pursue legal action against you. We will
work with you to understand and fix the issue.

## No bug bounty

This is an MIT-licensed project with no bug bounty. What we can offer is public
credit and our thanks.
