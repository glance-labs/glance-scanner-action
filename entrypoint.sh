#!/usr/bin/env bash
# Exits 0 after a scan and records the scanner's exit code as a step output, so
# action.yml can upload SARIF before it fails the step.
set -euo pipefail

fail() {
  echo "::error::$1"
  echo "exit-code=2" >> "$GITHUB_OUTPUT"
  exit 2
}

is_true() { [ "$1" = true ]; }

case "$INPUT_SCAN_TYPE" in surfaces | analyze) ;; *) fail "scan-type must be surfaces or analyze, got '$INPUT_SCAN_TYPE'" ;; esac
case "$INPUT_FORMAT" in text | json | sarif) ;; *) fail "format must be text, json or sarif, got '$INPUT_FORMAT'" ;; esac
case "$INPUT_POLICY" in balanced | strict) ;; *) fail "policy must be balanced or strict, got '$INPUT_POLICY'" ;; esac
case "$INPUT_FAIL_ON" in critical | high | medium | none) ;; low)
  [ "$INPUT_SCAN_TYPE" = analyze ] || fail "fail-on low applies to analyze only. For surfaces, use critical, high, medium or none."
  ;;
*) fail "fail-on must be critical, high, medium, low or none, got '$INPUT_FAIL_ON'" ;;
esac
for pair in "upload-sarif=$INPUT_UPLOAD_SARIF" "evidence=$INPUT_EVIDENCE" \
  "ignore-tree-config=$INPUT_IGNORE_TREE_CONFIG" "allow-incomplete=$INPUT_ALLOW_INCOMPLETE"; do
  case "${pair#*=}" in true | false) ;; *) fail "${pair%%=*} must be true or false, got '${pair#*=}'" ;; esac
done
# An input that applies to one scan-type fails on the other, rather than being dropped.
if [ "$INPUT_SCAN_TYPE" = analyze ]; then
  [ "$INPUT_POLICY" = balanced ] || fail "policy applies to surfaces only"
  [ -z "$INPUT_BASELINE" ] || fail "baseline applies to surfaces only"
  ! is_true "$INPUT_EVIDENCE" || fail "evidence applies to surfaces only"
else
  [ -z "$INPUT_EXCLUDE" ] || fail "exclude applies to analyze only"
fi
[ "$INPUT_FORMAT" != sarif ] || ! is_true "$INPUT_EVIDENCE" || fail "evidence never goes in SARIF. Use format text or json."
semver='^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$'
[ -z "$INPUT_VERSION" ] || [[ "$INPUT_VERSION" =~ $semver ]] || fail "version must look like 3.0.0, got '$INPUT_VERSION'"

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
  [[ "$INPUT_SEMGREP_VERSION" =~ $semver ]] || fail "semgrep-version must look like 1.189.0, got '$INPUT_SEMGREP_VERSION'"
  command -v pipx > /dev/null || fail "analyze needs semgrep, and the runner has neither semgrep nor pipx to install it. Install either one in an earlier step."
  pipx install --quiet "semgrep==$INPUT_SEMGREP_VERSION"
fi

args=("$INPUT_SCAN_TYPE")
if [ "$INPUT_SCAN_TYPE" = surfaces ]; then
  args+=(--dir "$INPUT_DIR" --policy "$INPUT_POLICY")
  [ -z "$INPUT_BASELINE" ] || args+=(--baseline "$INPUT_BASELINE")
else
  args+=(--path "$INPUT_DIR")
  while IFS= read -r glob; do
    [ -z "$glob" ] || args+=(--exclude "$glob")
  done <<< "$INPUT_EXCLUDE"
fi
! is_true "$INPUT_IGNORE_TREE_CONFIG" || args+=(--ignore-tree-config)
read -ra extra <<< "$INPUT_EXTRA_ARGS"
# The guarded form, because macOS ships bash 3.2, where an empty array trips set -u.
args+=(${extra[@]+"${extra[@]}"})

# Report text comes from the scanned tree. Pausing workflow commands stops a file
# name or line in it from being read as ::error:: or ::add-mask::.
token=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
run() {
  local out=$1
  shift
  echo "::stop-commands::$token"
  set +e
  "$glance" "$@" > "$out"
  local code=$?
  set -e
  echo "::$token::"
  return "$code"
}

default_file="glance-$INPUT_SCAN_TYPE"
sarif_args=(--sarif)
[ -z "$INPUT_SARIF_CATEGORY" ] || sarif_args+=(--sarif-category "$INPUT_SARIF_CATEGORY")

report=$INPUT_OUTPUT
[ -n "$report" ] || [ "$INPUT_FORMAT" = text ] || report="$default_file.$INPUT_FORMAT"

scan_args=("${args[@]}" --fail-on "$INPUT_FAIL_ON")
! is_true "$INPUT_ALLOW_INCOMPLETE" || scan_args+=(--allow-incomplete)
! is_true "$INPUT_EVIDENCE" || scan_args+=(--evidence)
case "$INPUT_FORMAT" in
  json) scan_args+=(--json) ;;
  sarif) scan_args+=("${sarif_args[@]}") ;;
esac

code=0
run "${report:-/dev/stdout}" "${scan_args[@]}" || code=$?
[ -z "$report" ] || echo "Report written to $report"

sarif=""
sarif_code=$code
if [ "$INPUT_FORMAT" = sarif ]; then
  sarif=$report
elif is_true "$INPUT_UPLOAD_SARIF"; then
  # A second run, because a SARIF report has no text for the log. Its exit code
  # only decides the upload; the first run's decides the step.
  sarif="$default_file.sarif"
  sarif_code=0
  run "$sarif" "${args[@]}" "${sarif_args[@]}" --fail-on none || sarif_code=$?
fi

upload=false
if is_true "$INPUT_UPLOAD_SARIF"; then
  if [ -n "$UPLOAD_BLOCKED" ]; then
    echo "::notice::SARIF not uploaded. $UPLOAD_BLOCKED"
  elif ! node -e 'JSON.parse(require("fs").readFileSync(process.argv[1]))' "$sarif" 2> /dev/null; then
    echo "::warning::SARIF not uploaded. The SARIF run exited $sarif_code without a report; its error is above. A flag in extra-args that SARIF refuses, such as --evidence, causes this."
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
