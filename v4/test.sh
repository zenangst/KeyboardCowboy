#!/bin/bash
set -euo pipefail

root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
components_color=""
features_color=""
reset=""
if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-}" != "dumb" ]]; then
  components_color=$'\033[1;35m'
  features_color=$'\033[1;32m'
  reset=$'\033[0m'
fi

run_tests() {
  printf '\n%s=== Testing Components ===%s\n' "$components_color" "$reset"
  "$root_dir/Components/test.sh" "$@"
  printf '\n%s=== Testing Features ===%s\n' "$features_color" "$reset"
  "$root_dir/Features/test.sh" "$@"
  for manifest in "$root_dir"/Triggers/*/Package.swift; do
    [[ -f "$manifest" ]] || continue
    package_dir="${manifest%/Package.swift}"
    description="$(swift package --package-path "$package_dir" describe)"
    if grep -q '^[[:space:]]*Type: test$' <<< "$description"; then
      printf '\n=== Testing Trigger: %s ===\n' "${package_dir##*/}"
      swift test --package-path "$package_dir" "$@"
    fi
  done
  for package in WorkflowEditor Service CLI; do
    printf '\n=== Testing %s ===\n' "$package"
    swift test --package-path "$root_dir/$package" "$@"
  done
}

# Count test functions, not suites or parameterized cases. Parallel XCTest
# may only report launches, in which case its skipped cases are not visible.
run_tests "$@" 2>&1 | LC_ALL=C awk '
  function finish_xctest() {
    if (launches) {
      total += launches - skipped
      if (launches > finished + skipped) parallel_summary = 1
    } else {
      total += finished
    }
    launches = finished = skipped = 0
  }
  {
    print
    fflush()
    line = $0
    gsub(/\033\[[0-9;]*m/, "", line)
    if (line ~ /^(==> \[|=== Testing )/) finish_xctest()
    if (line ~ /^[^[:space:]]+[[:space:]]+Test .* (passed|failed) after [0-9.]+ seconds/ &&
        line !~ /[[:space:]]Test run with /) total++
    if (line ~ /^Test Case .* (passed|failed) \(/) finished++
    if (line ~ /^Test Case .* skipped \(/) skipped++
    if (line ~ /^\[[0-9]+\/[0-9]+\] Testing /) launches++
  }
  END {
    finish_xctest()
    printf "\nTotal tests run: %d\n", total
    if (parallel_summary) print "Parallel XCTest counts launches when individual results are not shown."
  }
'
