<div align="center">

<h1>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/glance-labs/glance-scanner/main/docs/assets/glance-scanner-logo-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/glance-labs/glance-scanner/main/docs/assets/glance-scanner-logo-light.svg">
  <img src="https://raw.githubusercontent.com/glance-labs/glance-scanner/main/docs/assets/glance-scanner-logo-light.svg" alt="Glance scanner" width="300">
</picture>
<br>
glance-scanner-action
</h1>

</div>

This action runs [glance-scanner](https://github.com/glance-labs/glance-scanner)
in a GitHub Actions workflow. It scans a repository's agent surfaces, such as
skills, MCP configs, hooks, and instruction files. It can also scan the code.

By default, the action runs `glance-scanner surfaces` on the repository root
with the `balanced` policy. It prints a text report to the log. A high or
critical finding fails the step.

## Contents

- [Quick start](#quick-start)
- [Recipes](#recipes)
  - [Upload to code scanning](#upload-to-code-scanning)
  - [Add an `analyze` job](#add-an-analyze-job)
  - [Strict policy](#strict-policy)
  - [JSON report as an artifact](#json-report-as-an-artifact)
  - [Pull requests from untrusted contributors](#pull-requests-from-untrusted-contributors)
  - [A subdirectory or a monorepo](#a-subdirectory-or-a-monorepo)
- [Inputs](#inputs)
- [Outputs](#outputs)
- [Exit codes](#exit-codes)
- [Development](#development)
- [Releasing](#releasing)
- [License](#license)

## Quick start

```yaml
# .github/workflows/glance.yml
name: glance
on:
  push:
    branches: [main]
  pull_request:

permissions:
  contents: read

jobs:
  surfaces:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - uses: glance-labs/glance-scanner-action@v1
```

Pin the action to a full commit SHA, with the version in a comment, such as
`glance-labs/glance-scanner-action@<sha> # v1.0.0`. Anyone with push access can move a
tag, but a SHA always names the same code. Dependabot's `github-actions`
ecosystem updates the SHA and the comment together.

The action installs glance-scanner into `$RUNNER_TEMP`, outside the workspace.
A `package.json` or `.npmrc` in the scanned tree therefore can't change what
gets installed. This action's `package-lock.json` locks the version, and
Dependabot bumps it here. To install another version, set `version`.

## Recipes

### Upload to code scanning

Findings show up as alerts in the Security tab and as annotations on pull
requests. The upload needs `security-events: write`. A private repository also
needs GitHub Code Security.

```yaml
permissions:
  contents: read
  security-events: write

jobs:
  surfaces:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - uses: glance-labs/glance-scanner-action@v1
        with:
          upload-sarif: true
```

With the default `format: text`, the action scans twice. The first run writes
the readable report to the log. The second writes `$RUNNER_TEMP/glance-surfaces.sarif`
for the upload. It runs with your `extra-args`, so a flag SARIF refuses, such as
`--evidence`, stops it. The action skips the upload in three cases:

- A pull request from a fork or a Dependabot run, with a notice. GitHub gives
  both a read-only token.
- An incomplete scan, with a warning. Uploading a partial scan closes the open
  alerts for every file it skipped.
- A SARIF run that wrote no report, with a warning. Its error is in the log.

For what the SARIF report holds, see
[Upload to GitHub code scanning](https://github.com/glance-labs/glance-scanner#upload-to-github-code-scanning).

### Add an `analyze` job

`analyze` scans code with semgrep, npm audit and a malicious-package denylist.
It's slower than `surfaces`, and it uses the network. semgrep fetches its rules
from semgrep.dev. npm audit sends your lockfile's package names to your
registry. Run it as its own job, so a slow or failed `analyze` doesn't hold up
the `surfaces` result.

```yaml
  analyze:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - uses: glance-labs/glance-scanner-action@v1
        with:
          scan-type: analyze
          exclude: |
            vendor/**
            dist/**
```

If the runner has no semgrep, the action installs `semgrep-version` with
`pipx`. For the engines and what each one sends, see
[Scanning code](https://github.com/glance-labs/glance-scanner#scanning-code-analyze) and
[What reaches the network](https://github.com/glance-labs/glance-scanner#what-reaches-the-network).

### Strict policy

`balanced` lowers the severity of some findings, such as a directive inside a
fenced code block or a finding only in a skill's test files. `strict` reports
them at full severity.

```yaml
      - uses: glance-labs/glance-scanner-action@v1
        with:
          policy: strict
```

### JSON report as an artifact

```yaml
      - id: glance
        uses: glance-labs/glance-scanner-action@v1
        with:
          format: json
      - if: ${{ !cancelled() }}
        uses: actions/upload-artifact@v7
        with:
          name: glance-surfaces
          path: ${{ steps.glance.outputs.report }}
```

The report goes to `$RUNNER_TEMP`, and the `report` output gives its path. The
`if:` keeps the upload running when the scan step fails on findings.

### Pull requests from untrusted contributors

A pull request can edit `.glance/baseline.yml` or `.glance/allow.yml` and hide
its own finding. `ignore-tree-config: true` leaves both files unread:

```yaml
on:
  pull_request:

jobs:
  surfaces:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - uses: glance-labs/glance-scanner-action@v1
        with:
          ignore-tree-config: true
```

Findings you baselined or allowed count again in this job. Expect them in its
report. Use `pull_request`, not `pull_request_target`, so the scanned code
runs with a read-only token. For how the baseline and allowlist work, see
[Allow a reviewed finding](https://github.com/glance-labs/glance-scanner#allow-a-reviewed-finding).

### A subdirectory or a monorepo

`dir` scans one directory. When one workflow uploads several scans with the
same `scan-type`, give each its own `sarif-category`. Otherwise each upload
replaces the alerts from the one before.

```yaml
      - uses: glance-labs/glance-scanner-action@v1
        with:
          dir: services/api
          upload-sarif: true
          sarif-category: glance/api
      - uses: glance-labs/glance-scanner-action@v1
        if: ${{ !cancelled() }}
        with:
          dir: services/web
          upload-sarif: true
          sarif-category: glance/web
```

## Inputs

| Name | Default | Description |
| --- | --- | --- |
| `scan-type` | `surfaces` | `surfaces` scans agent surfaces. `analyze` scans code with semgrep and npm audit. |
| `dir` | `.` | Directory to scan, relative to the workspace. |
| `policy` | `''` | `balanced` or `strict`. `surfaces` only. Empty uses the scanner default, `balanced`. |
| `fail-on` | `''` | Lowest severity that fails the step: `critical`, `high`, `medium`, `low` (`analyze` only) or `none`. Empty uses the scanner default, `high`. |
| `format` | `text` | `text` prints the report to the log. `json` and `sarif` write it to `output`. |
| `output` | `''` | File to write the report to. Defaults to `$RUNNER_TEMP/glance-<scan-type>.<format>` for `json` and `sarif`, and to the log for `text`. |
| `upload-sarif` | `false` | Upload a SARIF report to GitHub code scanning. Needs `security-events: write`. The action skips the upload on pull requests from forks and on Dependabot runs. |
| `sarif-category` | `''` | SARIF run category. Set it when one workflow scans several directories with the same `scan-type`. |
| `evidence` | `false` | Include matched text in a text or JSON report. `surfaces` only. |
| `baseline` | `''` | Baseline file to read instead of `.glance/baseline.yml` in the scanned directory. `surfaces` only. |
| `ignore-tree-config` | `false` | Ignore `.glance/baseline.yml` and `.glance/allow.yml` in the scanned tree, so a pull request cannot hide its own findings. |
| `allow-incomplete` | `false` | When part of the scan did not run, decide pass or fail on findings alone instead of exiting 2. |
| `exclude` | `''` | Directory globs to skip, one per line. `analyze` only. |
| `extra-args` | `''` | Extra glance-scanner flags, added to every run. Each space starts a new argument, and quotes don't group words. |
| `version` | `''` | glance-scanner version to install, such as `3.0.0`. Empty installs the version locked in this action. |
| `semgrep-version` | `1.189.0` | semgrep version to install for `analyze` when the runner has none. |

The action passes inputs to glance-scanner as flags. glance-scanner rejects a bad value, or a flag that doesn't fit the `scan-type`, such as `exclude` on `surfaces`. The step then fails with exit code 2 and the scanner's error.
Inputs reach the script through environment variables, never through `${{ }}`
in a shell line. The action wraps the scanner's output in `::stop-commands::`.
A file name or line from the scanned tree then can't run as a workflow command,
such as `::add-mask::`. For the flags `extra-args` can pass, see
[Every flag](https://github.com/glance-labs/glance-scanner#every-flag).

## Outputs

| Name | Description |
| --- | --- |
| `exit-code` | glance-scanner exit code: 0 clean, 1 findings at or above `fail-on`, 2 incomplete scan or error. |
| `report` | Path of the report file. Empty when the report went to the log. |
| `sarif-file` | Path of the SARIF file, when one was written. |

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | Scan complete, nothing at or above `fail-on`. |
| 1 | Findings at or above `fail-on`. |
| 2 | Scan incomplete, bad input, or tool error. |

The step fails on 1 and 2. A 2 wins over a 1, so "couldn't check" never reads
as "checked, fine". `fail-on: none` still fails on an incomplete scan. To fail
on findings alone, add `allow-incomplete: true`. For what counts as incomplete,
see [Exit codes](https://github.com/glance-labs/glance-scanner#exit-codes).

## Development

```bash
pre-commit run --all-files
```

That runs actionlint, zizmor, shellcheck, shfmt, codespell, and markdownlint.
It also checks `action.yml`, the workflows, and `dependabot.yml` against their
schemas, plus the standard file checks. CI runs the same hooks.

Workflows reference actions by tag. `.github/workflows/actions.lock` pins each
tag to a commit, and CI fails when a `uses:` isn't locked or a locked tag has
moved. After you add a workflow or change a `uses:`, run `gh actions-lock` and
commit the lockfile. Install the extension with
`gh extension install github/gh-actions-lock --pin v0.5.1`.

`action.yml` pins its actions to full commit SHAs instead. A caller's lockfile
doesn't cover them.

Other CI checks:

- **Secret scanning:** TruffleHog checks each pull request's commits. Only a
  secret it verifies with its issuer fails the job.
- **CodeQL:** analyzes the workflows and `action.yml`.

CI tests the action with `uses: $/` against the trees in `tests/fixtures`. A
`$/` reference runs the action at the workflow's own commit. The trees are a
clean tree, a tree with planted findings, and code for `analyze`. CI also builds
a baselined tree and a broken one. `tests/entrypoint.test.sh` checks the SARIF
upload decision and the output path guards without uploading anything.
A self-scan job also runs the action with its defaults on this repository.
`.glance/baseline.yml` lists the planted fixture findings, so any other finding
fails that job.

## Releasing

When `main` is green, publish a release. It creates the tag. Then move the
major tag, which callers use as `@v1`, to it:

```bash
gh release create v1.2.3 --target main --generate-notes
git fetch --tags && git tag -f v1 v1.2.3 && git push -f origin v1
```

Then edit the release in the browser, tick **Publish this Action to the GitHub
Marketplace**, and click **Update release**. Do this for every release: the
Marketplace listing shows the last release published this way, and the API
can't publish one.

## License

MIT. See [LICENSE](LICENSE).
