#!/bin/bash
# Build + upstream's test suite. A failing test blocks only if it keeps failing here and keeps
# passing on the pristine upstream commit, so upstream's own flaky or environment-bound tests
# never stall the sync.
# Since upstream 36d0ff7 the suite is the TinycastTests target (Swift Testing, `xcodebuild test`);
# a tag from before it still has Scripts/run-tests.sh, which the release of that tag runs.
# Usage: gate.sh <upstream-sha>
set -uo pipefail
UP="${1:?upstream sha}"
cd "$(git rev-parse --show-toplevel)"
TMP="${RUNNER_TEMP:-$(mktemp -d)}"
retries=3

echo "::group::xcodebuild"
if ! xcodebuild -project Tinycast.xcodeproj -scheme Tinycast -configuration Release \
  -derivedDataPath "$TMP/gate-dd" ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- build > "$TMP/gate-build.log" 2>&1; then
  echo "::endgroup::"
  grep -E 'error:' "$TMP/gate-build.log" | head -40
  tail -40 "$TMP/gate-build.log"
  echo "::error::build failed"
  exit 1
fi
echo "::endgroup::"

wt="$TMP/gate-upstream"
upstream_worktree() {
  [ -d "$wt" ] || git worktree add --force --detach "$wt" "$UP" > /dev/null
}

if [ ! -f Scripts/run-tests.sh ]; then
  # run_tests <dir> <name> [test-id…]: runs the suite (or only the given tests) in <dir> and prints
  # the identifiers of the tests that failed. Returns 2 when the run left no results at all (the
  # test target did not build, or the host never started).
  run_tests() {
    local dir=$1 name=$2; shift 2
    local only=() id
    for id in "$@"; do only+=("-only-testing:TinycastTests/$id"); done
    rm -rf "$TMP/$name.xcresult"
    (cd "$dir" && xcodebuild test -project Tinycast.xcodeproj -scheme Tinycast \
      -destination "platform=macOS,arch=arm64" -derivedDataPath "$TMP/gate-test-dd-$(basename "$dir")" \
      -resultBundlePath "$TMP/$name.xcresult" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- \
      ${only[@]+"${only[@]}"}) > "$TMP/$name.log" 2>&1
    xcrun xcresulttool get test-results tests --path "$TMP/$name.xcresult" > "$TMP/$name.json" 2> /dev/null \
      || return 2
    python3 - "$TMP/$name.json" <<'PY'
import json, sys
seen = set()
def walk(node):
    if node.get("nodeType") == "Test Case":
        ident = node.get("nodeIdentifier")
        if node.get("result") == "Failed" and ident and ident not in seen:
            seen.add(ident)
            print(ident)
        return
    for child in node.get("children", []):
        walk(child)
for node in json.load(open(sys.argv[1])).get("testNodes", []):
    walk(node)
PY
  }

  # lines <array> <text>: the text's non-empty lines into the array (macOS's bash 3.2 has no mapfile).
  lines() {
    local line
    eval "$1=()"
    while IFS= read -r line; do [ -n "$line" ] && eval "$1+=(\"\$line\")"; done <<< "$2"
  }

  echo "::group::xcodebuild test"
  failed=$(run_tests . gate-tests); status=$?
  echo "::endgroup::"
  if [ $status = 2 ]; then
    grep -E 'error:|\*\* TEST' "$TMP/gate-tests.log" | head -40
    tail -40 "$TMP/gate-tests.log"
    echo "::error::the test suite did not run"
    exit 1
  fi
  [ -z "$failed" ] && exit 0
  echo "failed in the full run:"; echo "$failed" | sed 's/^/  /'

  # Upstream has timing-bound tests that miss on a loaded runner. A test only counts as broken by us
  # if it fails every retry here and passes every run upstream.
  still=$failed
  for i in $(seq $retries); do
    lines ids "$still"
    still=$(run_tests . "gate-retry-$i" "${ids[@]}") || true
    [ -z "$still" ] && break
  done
  while read -r t; do
    grep -qxF -- "$t" <<< "$still" || echo "::warning::$t is flaky: failed in the full run, passed on a retry"
  done <<< "$failed"
  [ -z "$still" ] && exit 0

  upstream_worktree
  regressions=$still
  for i in $(seq $retries); do
    lines ids "$regressions"
    upstream_failed=$(run_tests "$wt" "gate-upstream-$i" "${ids[@]}"); status=$?
    if [ $status = 2 ]; then
      echo "::warning::the upstream suite did not run; counting every remaining failure as ours"
      break
    fi
    [ -z "$upstream_failed" ] && continue
    while read -r t; do echo "::warning::$t fails on upstream ${UP:0:7} too — not ours, ignored"; done <<< "$upstream_failed"
    regressions=$(grep -vxF -f <(printf '%s\n' "$upstream_failed") <<< "$regressions" || true)
    [ -z "$regressions" ] && break
  done
  git worktree remove --force "$wt"
  [ -z "$regressions" ] && exit 0
  echo "::error::the patch breaks: $(echo $regressions)"
  exit 1
fi

./Scripts/run-tests.sh 2>&1 | tee "$TMP/gate-tests.log"
failed=$(sed 's/\x1b\[[0-9;]*m//g' "$TMP/gate-tests.log" | sed -n 's/.*harness(es) failed in [0-9]*s: //p')
[ -z "$failed" ] && exit 0

# Upstream has timing-based harnesses (fixed sleeps around async work) that miss on a loaded runner.
# A harness only counts as broken by us if it fails every retry here and passes every run upstream.
still=()
for t in $failed; do
  passed=0
  for _ in $(seq $retries); do ./Scripts/run-tests.sh "$t" > /dev/null 2>&1 && { passed=1; break; }; done
  [ $passed = 1 ] && echo "::warning::$t is flaky: failed in the full run, passed on a retry" || still+=("$t")
done
[ ${#still[@]} -eq 0 ] && exit 0

upstream_worktree
regressions=()
for t in "${still[@]}"; do
  upstream_ok=1
  for _ in $(seq $retries); do
    (cd "$wt" && ./Scripts/run-tests.sh "$t" > /dev/null 2>&1) || { upstream_ok=0; break; }
  done
  if [ $upstream_ok = 1 ]; then
    regressions+=("$t")
  else
    echo "::warning::$t fails on upstream ${UP:0:7} too — not ours, ignored"
  fi
done
git worktree remove --force "$wt"
[ ${#regressions[@]} -eq 0 ] && exit 0
echo "::error::the patch breaks: ${regressions[*]}"
exit 1
