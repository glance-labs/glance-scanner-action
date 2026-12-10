#!/usr/bin/env bash
# Runs glance-scanner for action.yml and records the result as step outputs.
# It exits 0 after a scan, so action.yml can upload SARIF before it fails the
# step. Inputs pass through as scanner flags: glance-scanner rejects a bad value
# or combination with exit 2.
set -euo pipefail

fail() {
  echo "::error::$1"
  echo "exit-code=2" >> "$GITHUB_OUTPUT"
  exit 2
}

# --- 1. Check the inputs this script uses itself --------------------------------

# A newline in output would let it write extra step outputs, such as upload=true.
[[ "$INPUT_OUTPUT" != *$'\n'* ]] || fail "output must be one line"
case "$INPUT_FORMAT" in text | json | sarif) ;; *) fail "format must be text, json or sarif, got '$INPUT_FORMAT'" ;; esac

# --- 2. Install glance-scanner, and semgrep for analyze -------------------------

# Install outside the workspace. Inside it, npm would prefer a glance-scanner or
# an .npmrc registry that the scanned tree ships.
install_dir="$RUNNER_TEMP/glance-scanner-action"
mkdir -p "$install_dir"
if [ -z "$INPUT_VERSION" ]; then
  cp "$GITHUB_ACTION_PATH/package.json" "$GITHUB_ACTION_PATH/package-lock.json" "$install_dir/"
  (cd "$install_dir" && npm ci --ignore-scripts --no-audit --no-fund --loglevel=error)
else
  (cd "$install_dir" && npm install --ignore-scripts --no-audit --no-fund --loglevel=error "glance-scanner@$INPUT_VERSION")
fi
glance_scanner="$install_dir/node_modules/.bin/glance-scanner"
"$glance_scanner" --version

if [ "$INPUT_SCAN_TYPE" = analyze ] && ! command -v semgrep > /dev/null; then
  command -v pipx > /dev/null || fail "analyze needs semgrep, and the runner has neither semgrep nor pipx to install it. Install either one in an earlier step."
  pipx install --quiet "semgrep==$INPUT_SEMGREP_VERSION"
fi

# --- 3. Build the scanner flags -------------------------------------------------

# Flags for every run: what to scan, and how.
shared_flags=("$INPUT_SCAN_TYPE")
if [ "$INPUT_SCAN_TYPE" = analyze ]; then
  shared_flags+=(--path "$INPUT_DIR")
else
  shared_flags+=(--dir "$INPUT_DIR")
fi
[ -z "$INPUT_POLICY" ] || shared_flags+=(--policy "$INPUT_POLICY")
[ -z "$INPUT_BASELINE" ] || shared_flags+=(--baseline "$INPUT_BASELINE")
while IFS= read -r exclude_glob; do
  [ -z "$exclude_glob" ] || shared_flags+=(--exclude "$exclude_glob")
done <<< "$INPUT_EXCLUDE"
[ "$INPUT_IGNORE_TREE_CONFIG" != true ] || shared_flags+=(--ignore-tree-config)
read -ra extra_flags <<< "$INPUT_EXTRA_ARGS"
# The guarded form, because macOS ships bash 3.2, where an empty array trips set -u.
shared_flags+=(${extra_flags[@]+"${extra_flags[@]}"})

sarif_flags=(--sarif)
[ -z "$INPUT_SARIF_CATEGORY" ] || sarif_flags+=(--sarif-category "$INPUT_SARIF_CATEGORY")

# Flags for the main run, whose exit code decides the step.
main_run_flags=("${shared_flags[@]}")
[ -z "$INPUT_FAIL_ON" ] || main_run_flags+=(--fail-on "$INPUT_FAIL_ON")
[ "$INPUT_ALLOW_INCOMPLETE" != true ] || main_run_flags+=(--allow-incomplete)
[ "$INPUT_EVIDENCE" != true ] || main_run_flags+=(--evidence)
case "$INPUT_FORMAT" in
  json) main_run_flags+=(--json) ;;
  sarif) main_run_flags+=("${sarif_flags[@]}") ;;
esac

# --- 4. Choose where the report goes --------------------------------------------

# The scanned tree can commit a symlink where a report goes, to make the action
# overwrite a file outside the workspace. Default reports go to $RUNNER_TEMP,
# which the tree can't reach, and a chosen output must resolve inside.
default_report_prefix="$RUNNER_TEMP/glance-$INPUT_SCAN_TYPE"
report_file=$INPUT_OUTPUT
if [ -n "$report_file" ]; then
  [ ! -L "$report_file" ] || fail "output $report_file is a symlink. The action doesn't write through one."
  report_dir=$(cd "$(dirname "$report_file")" 2> /dev/null && pwd -P) || fail "the directory for output $report_file doesn't exist"
  case "$report_dir/" in
    "$(cd "$GITHUB_WORKSPACE" && pwd -P)/"* | "$(cd "$RUNNER_TEMP" && pwd -P)/"*) ;;
    *) fail "output $report_file resolves outside the workspace and \$RUNNER_TEMP" ;;
  esac
elif [ "$INPUT_FORMAT" != text ]; then
  report_file="$default_report_prefix.$INPUT_FORMAT"
fi

# --- 5. Scan --------------------------------------------------------------------

# Report text comes from the scanned tree. Pausing workflow commands stops a file
# name or line in it from being read as ::error:: or ::add-mask::.
pause_token=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')

# Usage: run_scanner OUTPUT_FILE FLAG... Returns the scanner's exit code.
# stderr joins stdout before stdout moves to the file, so both reach the log on
# one stream, after the pause marker.
run_scanner() {
  local output_file=$1
  shift
  echo "::stop-commands::$pause_token"
  set +e
  # shellcheck disable=SC2069
  "$glance_scanner" "$@" 2>&1 > "$output_file"
  local exit_code=$?
  set -e
  echo "::$pause_token::"
  return "$exit_code"
}

scan_exit_code=0
run_scanner "${report_file:-/dev/stdout}" "${main_run_flags[@]}" || scan_exit_code=$?
[ -z "$report_file" ] || echo "Report written to $report_file"

sarif_file=""
if [ "$INPUT_FORMAT" = sarif ]; then
  sarif_file=$report_file
elif [ "$INPUT_UPLOAD_SARIF" = true ]; then
  # A second run, because a SARIF report has no text for the log. Its exit code
  # doesn't matter: the checks below read the file it wrote.
  sarif_file="$default_report_prefix.sarif"
  run_scanner "$sarif_file" "${shared_flags[@]}" "${sarif_flags[@]}" --fail-on none || true
fi

# --- 6. Decide the SARIF upload and record the outputs --------------------------

upload_sarif=false
if [ "$INPUT_UPLOAD_SARIF" = true ]; then
  if [ -n "$UPLOAD_BLOCKED" ]; then
    echo "::notice::SARIF not uploaded. $UPLOAD_BLOCKED"
  elif ! node -e 'JSON.parse(require("fs").readFileSync(process.argv[1]))' "$sarif_file" 2> /dev/null; then
    echo "::warning::SARIF not uploaded. The SARIF run wrote no report; its error is above."
  elif ! node -e 'process.exit(JSON.parse(require("fs").readFileSync(process.argv[1])).runs[0].invocations[0].executionSuccessful ? 0 : 1)' "$sarif_file"; then
    # An upload of a partial scan closes the open alerts for every file it skipped.
    echo "::warning::SARIF not uploaded because the scan was incomplete. Fix the causes printed above as scan incomplete."
  else
    upload_sarif=true
  fi
fi

{
  echo "exit-code=$scan_exit_code"
  echo "report=$report_file"
  echo "sarif-file=$sarif_file"
  echo "upload=$upload_sarif"
} >> "$GITHUB_OUTPUT"
