# glance-scanner-action

The `glance-labs/glance-scanner-action` GitHub Action. A composite action that runs
[glance-scanner](https://github.com/glance-labs/glance-scanner). Public and Apache
2.0 licensed.

## Layout

- `action.yml`: inputs, outputs and steps. Every input reaches the script
  through `env:`, never through `${{ }}` inside `run:`.
- `entrypoint.sh`: checks `format`, `output` and the deprecated `scan-type`,
  installs the scanner, runs it, and decides the SARIF upload.
- `package.json` and `package-lock.json`: the glance-scanner version the
  action installs by default. Dependabot bumps it.
- `tests/fixtures/`: trees CI scans. `.glance/baseline.yml` covers the
  findings planted in them, so the self-scan stays green.

## Rules

- In `action.yml`, pin every `uses:` to a full commit SHA with a version
  comment. Callers' lockfiles don't cover it.
- In workflows, reference actions by tag. After adding a workflow or changing a
  `uses:`, run `gh actions-lock` and commit `.github/workflows/actions.lock`.
  Never edit the lockfile by hand.
- Test the action as `uses: $/`, not `./`. The lockfile can't cover `./`.
- Scanner output comes from the scanned tree. Keep it inside the
  `::stop-commands::` wrapper so it cannot run workflow commands.
- Write default reports to `$RUNNER_TEMP`, never the workspace. The scanned tree
  can plant a symlink there.
- Pass inputs to glance-scanner as flags. Don't validate scanner flags here: the
  scanner rejects a bad one with exit 2. If its error is unclear, fix it there.
- Never upload to code scanning from CI or tests. `tests/entrypoint.test.sh`
  checks the upload decision through the step outputs.
- Run `pre-commit run --all-files` before committing. CI runs the same hooks.
- A new input needs a row in the README's inputs table and a case in
  `.github/workflows/ci.yml` when it changes behavior.

## Git

Treat `main` as protected: changes reach it through pull requests that pass
CI, merged by squash. Pull request titles follow Conventional Commits.
