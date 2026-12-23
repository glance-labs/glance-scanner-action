#!/usr/bin/env bash
# Runs entrypoint.sh the way action.yml does and checks the step outputs it writes.
# The SARIF upload decision is tested here, because CI never uploads to code scanning.
# Also runs the Node version check from action.yml, because CI has only one Node.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/broken" "$tmp/runner"
echo '{' > "$tmp/broken/.mcp.json"
failures=0

# Usage: scan NAME [INPUT_X=value ...]. Leaves the step outputs in $tmp/out.
scan() {
  name=$1
  shift
  : > "$tmp/out"
  (cd "$root" && env \
    GITHUB_WORKSPACE="$root" RUNNER_TEMP="$tmp/runner" GITHUB_ACTION_PATH="$root" GITHUB_OUTPUT="$tmp/out" \
    INPUT_SCAN_TYPE=surfaces INPUT_DIR=tests/fixtures/dirty INPUT_POLICY=balanced INPUT_FAIL_ON=high \
    INPUT_FORMAT=text INPUT_OUTPUT= INPUT_UPLOAD_SARIF=true INPUT_SARIF_CATEGORY= INPUT_EVIDENCE=false \
    INPUT_BASELINE= INPUT_IGNORE_TREE_CONFIG=false INPUT_ALLOW_INCOMPLETE=false \
    INPUT_EXTRA_ARGS= INPUT_VERSION= UPLOAD_BLOCKED= \
    "$@" bash entrypoint.sh) > "$tmp/log" 2> "$tmp/err" || true # the outputs carry the result
}

# Usage: expect KEY VALUE
expect() {
  actual=$(sed -n "s/^$1=//p" "$tmp/out" | tail -n 1)
  if [ "$actual" = "$2" ]; then
    echo "ok   $name: $1=$2"
  else
    echo "FAIL $name: $1=$actual, expected $2"
    cat "$tmp/log" "$tmp/err" | sed 's/^/     | /'
    failures=$((failures + 1))
  fi
}

scan "complete scan uploads"
expect exit-code 1
expect upload true
expect sarif-file "$tmp/runner/glance-surfaces.sarif"

scan "format sarif uploads its own report" INPUT_FORMAT=sarif INPUT_OUTPUT=
expect upload true
expect sarif-file "$tmp/runner/glance-surfaces.sarif"

scan "a blocked token skips the upload" "UPLOAD_BLOCKED=A Dependabot run cannot write to code scanning."
expect exit-code 1
expect upload false

scan "a failed SARIF run skips the upload" INPUT_EXTRA_ARGS=--evidence INPUT_FAIL_ON=none
expect exit-code 0
expect upload false

scan "an incomplete scan skips the upload" INPUT_DIR="$tmp/broken"
expect exit-code 2
expect upload false
# The scanner's stderr carries text from the scanned tree, so it must reach the
# log on stdout, inside the pause: after ::stop-commands::, before the token.
if ! awk '/^::stop-commands::/ {open = 1} /^scan incomplete:/ && open {found = 1} /^::[0-9a-f]+::$/ {open = 0} END {exit !found}' "$tmp/log"; then
  echo "FAIL $name: scanner stderr appeared outside the paused block"
  failures=$((failures + 1))
fi

scan "allow-incomplete still skips the upload" INPUT_DIR="$tmp/broken" INPUT_ALLOW_INCOMPLETE=true
expect exit-code 0
expect upload false

scan "upload-sarif off writes no SARIF" INPUT_UPLOAD_SARIF=false
expect upload false
expect sarif-file ""

scan "a default JSON report goes to RUNNER_TEMP" INPUT_FORMAT=json INPUT_UPLOAD_SARIF=false
expect report "$tmp/runner/glance-surfaces.json"

scan "a newline in output is refused" INPUT_FORMAT=json INPUT_OUTPUT=$'a.json\nupload=true'
expect exit-code 2
expect upload ""

scan "the removed analyze scan-type is refused" INPUT_SCAN_TYPE=analyze
expect exit-code 2
expect upload ""

node_check=$(sed -n "s/.*node -e '\(.*\)'; then\$/\1/p" "$root/action.yml")

# Usage: expect_node VERSION EXIT_CODE. 0 keeps the runner's Node, 1 sets one up.
expect_node() {
  name="Node $1"
  actual=$(node -e 'new Function("process", process.argv[1])({ versions: { node: process.argv[2] }, exit: console.log })' "$node_check" "$1")
  if [ "$actual" = "$2" ]; then
    echo "ok   $name: $2"
  else
    echo "FAIL $name: $actual, expected $2"
    failures=$((failures + 1))
  fi
}

expect_node 20.19.0 1
expect_node 22.11.0 1
expect_node 22.12.0 0
expect_node 23.0.0 0
expect_node 24.0.0 0

[ "$failures" -eq 0 ] || {
  echo "$failures check(s) failed"
  exit 1
}
