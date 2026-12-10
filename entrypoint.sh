#!/usr/bin/env bash
# Installs glance-scanner, runs it, and records the exit code as a step output.
# It always exits 0 after a scan, so action.yml can upload SARIF before failing the step.
set -euo pipefail

fail() {
  echo "::error::$1"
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
for name in UPLOAD_SARIF EVIDENCE IGNORE_TREE_CONFIG ALLOW_INCOMPLETE; do
  var="INPUT_$name" input=${name,,}
  case "${!var}" in true | false) ;; *) fail "${input//_/-} must be true or false, got '${!var}'" ;; esac
done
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
sarif_args=(--sarif)
[ -z "$INPUT_SARIF_CATEGORY" ] || sarif_args+=(--sarif-category "$INPUT_SARIF_CATEGORY")
read -ra extra <<< "$INPUT_EXTRA_ARGS"
args+=("${extra[@]}")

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

report=$INPUT_OUTPUT
[ -n "$report" ] || [ "$INPUT_FORMAT" = text ] || report="glance-$INPUT_SCAN_TYPE.$INPUT_FORMAT"

main=("${args[@]}" --fail-on "$INPUT_FAIL_ON")
! is_true "$INPUT_ALLOW_INCOMPLETE" || main+=(--allow-incomplete)
case "$INPUT_FORMAT" in
  json) main+=(--json) ;;
  sarif) main+=("${sarif_args[@]}") ;;
  text) ! is_true "$INPUT_EVIDENCE" || [ "$INPUT_SCAN_TYPE" != surfaces ] || main+=(--evidence) ;;
esac

code=0
run "${report:-/dev/stdout}" "${main[@]}" || code=$?
[ -z "$report" ] || echo "Report written to $report"

sarif=""
if [ "$INPUT_FORMAT" = sarif ]; then
  sarif=$report
elif is_true "$INPUT_UPLOAD_SARIF"; then
  # A second run, because a SARIF report has no text for the log. Its exit code
  # only decides the upload; the first run's decides the step.
  sarif="glance-$INPUT_SCAN_TYPE.sarif"
  run "$sarif" "${args[@]}" "${sarif_args[@]}" --fail-on none || true
fi

upload=false
if is_true "$INPUT_UPLOAD_SARIF"; then
  if [ "$IS_FORK_PR" = true ]; then
    echo "::notice::SARIF not uploaded. A pull request from a fork cannot write to code scanning."
  elif ! node -e 'process.exit(JSON.parse(require("fs").readFileSync(process.argv[1])).runs[0].invocations[0].executionSuccessful ? 0 : 1)' "$sarif" 2> /dev/null; then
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
