#!/usr/bin/env bash
# Pure helpers for Scripts/fork_sync_gate.sh; sourced by it and by Scripts/fork/test_fork_sync_gate.sh.

# Nearest reachable upstream-based tag; the fork's own release tags (-audi.N) are not a rebase base.
detect_base_tag() {
  git describe --tags --abbrev=0 --match 'v*-mobile.*' --exclude '*-audi.*' "$@" 2>/dev/null || true
}

# Make a fresh worktree usable by the gate. `.build/` is gitignored, so a new worktree has neither the
# pinned lint tools nor `.build/debug`; CodexBarCoreResources looks for the debug resource bundles under
# `<package root>/.build/debug`, while the gate builds into the shared scratch path. Link the two.
# ensure_worktree_debug_link <root> <scratch>: a real `.build/debug` directory is left alone.
ensure_worktree_debug_link() {
  local root=$1 scratch=$2 link="$1/.build/debug"
  if [[ -d "$link" && ! -L "$link" ]]; then return 0; fi
  if [[ -L "$link" && "$(readlink "$link")" == "$scratch/debug" ]]; then return 0; fi
  mkdir -p "$root/.build" && ln -sfn "$scratch/debug" "$link"
}

# Print failing test names the way the baseline files were produced.
# The grouped runner needs os.waitid (3.13+); PATH python3 may be older and Homebrew versions come and go.
gate_python() {
  local c
  for c in python3.15 python3.14 python3.13 python3; do
    command -v "$c" >/dev/null 2>&1 && "$c" -c 'import os, sys; sys.exit(not hasattr(os, "waitid"))' 2>/dev/null &&
      { command -v "$c"; return 0; }
  done
  echo "gate: no python3 with os.waitid (3.13+) on PATH" >&2
  return 1
}

mac_fail_list() { grep -E '✘ Test .* failed|Test [Cc]ase .* failed' "$1" | grep -vE '^◇| started\.$' | sed -E 's/ (after|\().*//' | sort -u; }
ios_fail_list() { grep -E 'Test [Cc]ase .* failed|✘ Test .* failed' "$1" | grep -vE '^◇| started\.$' | sed -E 's/ (after|on |\().*//' | sort -u; }

# Compare a failure list against its baseline file, or require it to be empty.
check_new_failures() {
  local label=$1 list=$2 base=${3:-} new tmp
  if [[ -n "$base" ]]; then
    [[ -f "$base" ]] || { echo "baseline file missing: $base"; return 1; }
    # The "Test run with N tests ... failed" summary line changes whenever tests are added; drop it.
    # comm needs both inputs in one collation, so sort them here instead of trusting how they were stored.
    tmp=$(mktemp -d)
    grep -v 'Test run with' "$base" | LC_ALL=C sort -u >"$tmp/base"
    grep -v 'Test run with' "$list" | LC_ALL=C sort -u >"$tmp/list"
    new=$(LC_ALL=C comm -13 "$tmp/base" "$tmp/list")
    rm -rf "$tmp"
  else
    new=$(grep -v 'Test run with' "$list")
  fi
  if [[ -n "$new" ]]; then
    echo "$label: new failing tests:"
    echo "$new"
    return 1
  fi
  echo "$label: no new failures ($(wc -l <"$list" | tr -d ' ') failing, baseline-tolerated)"
}

# Markers a crashed, restarted or timed-out test run leaves in its log. Any of them fails the stage
# whatever the exit code or parsed failure list says: a run that dies after printing one
# baseline-known failure must not read as "no new failures".
CRASH_MARKER_RE='Exited with (unexpected )?signal|unexpected signal code|Restarting after unexpected exit|[Ee]arly unexpected exit|Test crashed with signal|encountered an error \(|Fatal error:|::warning::Command timed out'

# Did the run finish? check_test_completion <label> <log>
# ios: xcodebuild verdict plus the XCTest and swift-testing summaries.
# mac: either the grouped runner (Scripts/fork/gate_mac_groups.py) reached its BADGROUPS summary having
# started every group 1..K, or a plain `swift test` printed both of its summaries.
check_test_completion() {
  local label=$1 log=$2 total
  if [[ "$label" == ios ]]; then
    grep -qE '\*\* TEST (FAILED|SUCCEEDED) \*\*' "$log" &&
      grep -qE "^Test Suite 'All tests' (passed|failed)" "$log" &&
      grep -qE '^(✔|✘) Test run with [0-9]+ tests?' "$log" && return 0
    echo "$label: run did not complete (missing xcodebuild verdict, XCTest summary or swift-testing summary; see $log)"
    return 1
  fi
  if grep -qE '^::group::Swift test group [0-9]+/[0-9]+' "$log"; then
    total=$(grep -oE '^::group::Swift test group [0-9]+/[0-9]+' "$log" | head -1 | sed -E 's|.*/||')
    if grep -q '^BADGROUPS ' "$log" &&
       [[ $(grep -oE '^::group::Swift test group [0-9]+/' "$log" | grep -oE '[0-9]+' | sort -un | wc -l | tr -d ' ') -eq $total ]]; then
      return 0
    fi
    echo "$label: grouped run did not complete all $total groups (see $log)"
    return 1
  fi
  grep -qE "^Test Suite 'All tests' (passed|failed)" "$log" && grep -qE '^(✔|✘) Test run with [0-9]+ tests?' "$log" && return 0
  echo "$label: run did not complete (no group summary and no swift-testing summary; see $log)"
  return 1
}

# Decide a test stage: check_test_outcome <label:mac|ios> <tool-rc> <fail-list> <baseline-file-or-empty> <log>
# 1. A crash/timeout marker in the log fails. 2. The run must have completed. 3. A non-zero tool exit
# with no parsed failure (compile error, crashed runner) fails with or without a baseline.
# 4. Otherwise new failures are judged against the baseline.
check_test_outcome() {
  local label=$1 rc=$2 list=$3 base=${4:-} log=${5:-}
  if grep -qE "$CRASH_MARKER_RE" "$log"; then
    echo "$label: crash or timeout marker in $log:"
    grep -E "$CRASH_MARKER_RE" "$log" | head -5
    return 1
  fi
  # The grouped runner's own verdict: a signal (rc < 0) or timeout (124) is a crash even without a marker line.
  if grep -qE '^GROUPRESULT [0-9]+ (-[0-9]+|124)$' "$log"; then
    echo "$label: a test group was killed by a signal or timed out in $log:"
    grep -E '^GROUPRESULT [0-9]+ (-[0-9]+|124)$' "$log" | head -5
    return 1
  fi
  check_test_completion "$label" "$log" || return 1
  if [[ $rc -ne 0 && ! -s "$list" ]]; then
    echo "$label: tool exited $rc without a parsable test failure (see $log)"
    return 1
  fi
  check_new_failures "$label" "$list" "$base"
}
