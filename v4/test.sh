#!/bin/bash
set -euo pipefail

run_tests() {
  local root_dir="$1" failed=0 components_color="" features_color="" reset=""
  shift
  if [[ -t 1 ]]; then
    components_color=$'\033[1;35m'
    features_color=$'\033[1;32m'
    reset=$'\033[0m'
  fi

  printf '\n%s=== Testing Components ===%s\n' "$components_color" "$reset"
  "$root_dir/Components/test.sh" "$@" || failed=1
  printf '\n%s=== Testing Features ===%s\n' "$features_color" "$reset"
  "$root_dir/Features/test.sh" "$@" || failed=1
  for manifest in "$root_dir"/Triggers/*/Package.swift; do
    [[ -f "$manifest" ]] || continue
    package_dir="${manifest%/Package.swift}"
    if ! description="$(swift package --package-path "$package_dir" describe)"; then
      failed=1
      continue
    fi
    if grep -q '^[[:space:]]*Type: test$' <<< "$description"; then
      printf '\n=== Testing Trigger: %s ===\n' "${package_dir##*/}"
      swift test --package-path "$package_dir" "$@" || failed=1
    fi
  done
  for package in WorkflowEditor Service CLI; do
    printf '\n=== Testing %s ===\n' "$package"
    swift test --package-path "$root_dir/$package" "$@" || failed=1
  done
  return "$failed"
}

root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
runner=(run_tests)
color=0
# Keep terminal detection working in child runners despite the counting pipe.
if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-}" != "dumb" ]]; then
  color=1
  export -f run_tests
  runner=(script -q /dev/null /bin/bash -c 'run_tests "$@"' bash)
fi

# Count test functions, not suites or parameterized cases. Parallel XCTest
# may only report launches, in which case its skipped cases are not visible.
status=0
"${runner[@]}" "$root_dir" "$@" 2>&1 | LC_ALL=C awk -v color="$color" '
  function finish_xctest() {
    if (launches > xctest_passed + xctest_failed + skipped)
      unreported += launches - xctest_passed - xctest_failed - skipped
    passed += xctest_passed
    failed += xctest_failed
    launches = xctest_passed = xctest_failed = skipped = 0
  }
  {
    print
    fflush()
    line = $0
    gsub(/\033\[[0-9;]*m/, "", line)
    if (line ~ /^(==> \[|=== Testing )/) finish_xctest()
    if (line ~ /^[^[:space:]]+[[:space:]]+Test .* (passed|failed) after [0-9.]+ seconds/ &&
        line !~ /[[:space:]]Test run with /) {
      if (line ~ / failed after [0-9.]+ seconds/) failed++
      else passed++
    }
    if (line ~ /^Test Case .* passed \(/) xctest_passed++
    if (line ~ /^Test Case .* failed \(/) xctest_failed++
    if (line ~ /^Test Case .* skipped \(/) skipped++
    if (line ~ /^\[[0-9]+\/[0-9]+\] Testing /) launches++
  }
  END {
    finish_xctest()
    if (color) {
      total_prefix = "\033[1;36m  "
      passed_prefix = "\033[1;32m  "
      failed_prefix = failed ? "\033[1;31m  " : passed_prefix
      reset = "\033[0m"
    }
    printf "\n%sTotal tests run: %d%s\n", total_prefix, passed + failed + unreported, reset
    printf "%sTests passed: %d%s\n", passed_prefix, passed, reset
    printf "%sTests failed: %d%s\n", failed_prefix, failed, reset
    if (unreported) printf "Parallel XCTest launches without individual results: %d\n", unreported
  }
' || status=$?

if [[ -t 1 && -n "${REX_BLOCK:-}" && -z "${CI:-}" ]]; then
  result=passed
  if (( status != 0 )); then
    result=failed
  fi
  printf '\033]777;notify;Keyboard Cowboy;v4 tests %s.\007' "$result" || :
fi
exit "$status"
