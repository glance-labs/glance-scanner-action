#!/usr/bin/env bash
# Exits 0 after a scan and records the scanner's exit code as a step output, so
# action.yml can upload SARIF before it fails the step. Flags pass through as
# given: glance-scanner rejects a bad value or combination with exit 2.
set -euo pipefail

fail() {
  echo "::error::$1"
  echo "exit-code=2" >> "$GITHUB_OUTPUT"
  exit 2
}

# A newline in output would let it write extra step outputs, such as upload=true.
[[ "$INPUT_OUTPUT" != *$'\n'* ]] || fail "output must be one line"
case "$INPUT_FORMAT" in text | json | sarif) ;; *) fail "format must be text, json or sarif, got '$INPUT_FORMAT'" ;; esac

# Install outside the workspace. Inside it, npm would prefer a glance-scanner or
# an .npmrc registry that the scanned tree ships.
tool_dir="$RUNNER_TEMP/glance-scanner-action"
mkdir -p "$tool_dir"
if [ -z "$INPUT_VERSION" ]; then
  cp "$GITHUB_ACTION_PATH/package.json" "$GITHUB_ACTION_PATH/package-lock.json" "$tool_dir/"
  (cd "$tool_dir" && npm ci --ignore-scripts --no-audit --no-fund --loglevel=error)
else
  (cd "$tool_dir" && npm install --ignore-scripts --no-audit --no-fund --loglevel=error "glance-scanner@$INPUT_VERSION")
fi
glance="$tool_dir/node_modules/.bin/glance-scanner"
"$glance" --version

if [ "$INPUT_SCAN_TYPE" = analyze ] && ! command -v semgrep > /dev/null; then
  command -v pipx > /dev/null || fail "analyze needs semgrep, and the runner has neither semgrep nor pipx to install it. Install either one in an earlier step."
  pipx install --quiet "semgrep==$INPUT_SEMGREP_VERSION"
fi

# Flags for every run.
args=("$INPUT_SCAN_TYPE")
if [ "$INPUT_SCAN_TYPE" = analyze ]; then args+=(--path "$INPUT_DIR"); else args+=(--dir "$INPUT_DIR"); fi
[ -z "$INPUT_POLICY" ] || args+=(--policy "$INPUT_POLICY")
[ -z "$INPUT_BASELINE" ] || args+=(--baseline "$INPUT_BASELINE")
while IFS= read -r glob; do
  [ -z "$glob" ] || args+=(--exclude "$glob")
done <<< "$INPUT_EXCLUDE"
[ "$INPUT_IGNORE_TREE_CONFIG" != true ] || args+=(--ignore-tree-config)
read -ra extra <<< "$INPUT_EXTRA_ARGS"
# The guarded form, because macOS ships bash 3.2, where an empty array trips set -u.
args+=(${extra[@]+"${extra[@]}"})

sarif_args=(--sarif)
[ -z "$INPUT_SARIF_CATEGORY" ] || sarif_args+=(--sarif-category "$INPUT_SARIF_CATEGORY")

# Flags for the run that decides the step.
scan_args=("${args[@]}")
[ -z "$INPUT_FAIL_ON" ] || scan_args+=(--fail-on "$INPUT_FAIL_ON")
[ "$INPUT_ALLOW_INCOMPLETE" != true ] || scan_args+=(--allow-incomplete)
[ "$INPUT_EVIDENCE" != true ] || scan_args+=(--evidence)
case "$INPUT_FORMAT" in
  json) scan_args+=(--json) ;;
  sarif) scan_args+=("${sarif_args[@]}") ;;
esac

# Report text comes from the scanned tree. Pausing workflow commands stops a file
# name or line in it from being read as ::error:: or ::add-mask::.
token=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
# stderr joins stdout before stdout moves to the file, so both reach the log on
# one stream, after the pause marker.
run() {
  local out=$1
  shift
  echo "::stop-commands::$token"
  set +e
  # shellcheck disable=SC2069
  "$glance" "$@" 2>&1 > "$out"
  local code=$?
  set -e
  echo "::$token::"
  return "$code"
}

# The scanned tree can commit a symlink where a report goes, to make the action
# overwrite a file outside the workspace. Default reports go to $RUNNER_TEMP,
# which the tree can't reach, and a chosen output must resolve inside.
default_file="$RUNNER_TEMP/glance-$INPUT_SCAN_TYPE"
report=$INPUT_OUTPUT
if [ -n "$report" ]; then
  [ ! -L "$report" ] || fail "output $report is a symlink. The action doesn't write through one."
  report_dir=$(cd "$(dirname "$report")" 2> /dev/null && pwd -P) || fail "the directory for output $report doesn't exist"
  case "$report_dir/" in
    "$(cd "$GITHUB_WORKSPACE" && pwd -P)/"* | "$(cd "$RUNNER_TEMP" && pwd -P)/"*) ;;
    *) fail "output $report resolves outside the workspace and \$RUNNER_TEMP" ;;
  esac
elif [ "$INPUT_FORMAT" != text ]; then
  report="$default_file.$INPUT_FORMAT"
fi

code=0
run "${report:-/dev/stdout}" "${scan_args[@]}" || code=$?
[ -z "$report" ] || echo "Report written to $report"

sarif=""
sarif_code=$code
if [ "$INPUT_FORMAT" = sarif ]; then
  sarif=$report
elif [ "$INPUT_UPLOAD_SARIF" = true ]; then
  # A second run, because a SARIF report has no text for the log. Its exit code
  # only decides the upload; the first run's decides the step.
  sarif="$default_file.sarif"
  sarif_code=0
  run "$sarif" "${args[@]}" "${sarif_args[@]}" --fail-on none || sarif_code=$?
fi

upload=false
if [ "$INPUT_UPLOAD_SARIF" = true ]; then
  if [ -n "$UPLOAD_BLOCKED" ]; then
    echo "::notice::SARIF not uploaded. $UPLOAD_BLOCKED"
  elif ! node -e 'JSON.parse(require("fs").readFileSync(process.argv[1]))' "$sarif" 2> /dev/null; then
    echo "::warning::SARIF not uploaded. The SARIF run exited $sarif_code without a report; its error is above."
  elif ! node -e 'process.exit(JSON.parse(require("fs").readFileSync(process.argv[1])).runs[0].invocations[0].executionSuccessful ? 0 : 1)' "$sarif"; then
    # An upload of a partial scan closes the open alerts for every file it skipped.
    echo "::warning::SARIF not uploaded because the scan was incomplete. Fix the causes printed above as scan incomplete."
  else
    upload=true
  fi
fi

{
  echo "exit-code=$code"
  echo "report=$report"
  echo "sarif-file=$sarif"
  echo "upload=$upload"
} >> "$GITHUB_OUTPUT"
