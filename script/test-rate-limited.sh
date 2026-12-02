#!/usr/bin/env bash
# SPDX-License-Identifier: BUSL-1.1

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

THREADS="${THREADS:-1}"
CUPS="${CUPS:-25}"
FORK_RETRIES="${FORK_RETRIES:-12}"
FORK_RETRY_BACKOFF="${FORK_RETRY_BACKOFF:-1500}"
SLEEP_SECONDS="${SLEEP_SECONDS:-2}"
VERBOSITY="${VERBOSITY:-1}"
MAX_FILE_RETRIES="${MAX_FILE_RETRIES:-4}"
FILE_RETRY_BACKOFF_SECONDS="${FILE_RETRY_BACKOFF_SECONDS:-5}"
FORK_URL="${FORK_URL:-}"
STOP_ON_TEST_FAILURE="${STOP_ON_TEST_FAILURE:-0}"

# Optional: pick a fork URL from .env if not exported in shell.
if [[ -z "$FORK_URL" && -f ".env" ]]; then
  env_fork_url="$(
    grep -E '^(ALCHEMY_ARBITRUM_URL|ALCHEMY_BASE_URL|ETH_RPC_URL)=' .env | head -n 1 | sed -E 's/^[^=]+=//; s/^"//; s/"$//'
  )"
  if [[ -n "${env_fork_url:-}" ]]; then
    FORK_URL="$env_fork_url"
  fi
fi

if [[ -n "${TEST_PATHS:-}" ]]; then
  # Space-separated list of paths, e.g. TEST_PATHS="test/unit/A.t.sol test/unit/B.t.sol"
  read -r -a TEST_FILES <<<"${TEST_PATHS}"
else
  mapfile -t TEST_FILES < <(find test -type f -name "*.t.sol" | sort)
fi

if [[ "${#TEST_FILES[@]}" -eq 0 ]]; then
  echo "No test files found."
  exit 1
fi

echo "Running rate-limited forge tests with:"
echo "  THREADS=$THREADS"
echo "  CUPS=$CUPS"
echo "  FORK_RETRIES=$FORK_RETRIES"
echo "  FORK_RETRY_BACKOFF=$FORK_RETRY_BACKOFF"
echo "  SLEEP_SECONDS=$SLEEP_SECONDS"
echo "  VERBOSITY=$VERBOSITY"
echo "  MAX_FILE_RETRIES=$MAX_FILE_RETRIES"
echo "  FILE_RETRY_BACKOFF_SECONDS=$FILE_RETRY_BACKOFF_SECONDS"
echo "  STOP_ON_TEST_FAILURE=$STOP_ON_TEST_FAILURE"
if [[ -n "$FORK_URL" ]]; then
  echo "  FORK_URL=provided (CLI throttling enabled)"
else
  echo "  FORK_URL=not provided (CLI throttling flags disabled)"
fi

last_index=$(("${#TEST_FILES[@]}" - 1))
declare -a failed_test_files=()
declare -a failed_test_cases=()
declare -a failed_rate_limit_files=()
declare -a skipped_no_tests_files=()

add_unique_failed_test_case() {
  local entry="$1"
  local existing

  for existing in "${failed_test_cases[@]}"; do
    if [[ "$existing" == "$entry" ]]; then
      return
    fi
  done

  failed_test_cases+=("$entry")
}

extract_test_name_from_fail_line() {
  local line="$1"
  local test_name="$line"

  if [[ "$test_name" == *"] "* ]]; then
    test_name="${test_name#*] }"
  fi

  test_name="${test_name%% (gas:*}"
  test_name="${test_name%% (runs:*}"
  test_name="${test_name%% (fuzz:*}"

  printf '%s' "$test_name"
}

collect_failed_tests_from_log() {
  local test_file="$1"
  local log_file="$2"
  local line
  local test_name
  local found=0

  while IFS= read -r line; do
    test_name="$(extract_test_name_from_fail_line "$line")"
    add_unique_failed_test_case "$test_file :: $test_name"
    found=1
  done < <(grep -E '^\[FAIL' "$log_file" | sed 's/[[:space:]]*$//' | sort -u || true)

  if [[ "$found" -eq 0 ]]; then
    line="$(grep -m1 -E '^Error:' "$log_file" || true)"
    if [[ -n "$line" ]]; then
      add_unique_failed_test_case "$test_file :: ${line#Error: }"
      found=1
    fi
  fi

  if [[ "$found" -eq 0 ]]; then
    add_unique_failed_test_case "$test_file :: unknown test failure (see forge output above)"
  fi
}

for i in "${!TEST_FILES[@]}"; do
  test_file="${TEST_FILES[$i]}"
  echo
  echo ">>> [$(("$i" + 1))/${#TEST_FILES[@]}] $test_file"

  attempt=1
  file_result="passed"
  while true; do
    echo "Attempt ${attempt}/${MAX_FILE_RETRIES}..."

    forge_args=(
      test
      --match-path "$test_file"
      --threads "$THREADS"
    )

    if [[ "$VERBOSITY" -gt 0 ]]; then
      vflag="-"
      for _ in $(seq 1 "$VERBOSITY"); do
        vflag="${vflag}v"
      done
      forge_args+=("$vflag")
    fi

    # In forge 1.3.x these flags require --fork-url, even if tests use vm.createFork.
    if [[ -n "$FORK_URL" ]]; then
      forge_args+=(
        --fork-url "$FORK_URL"
        --compute-units-per-second "$CUPS"
        --fork-retries "$FORK_RETRIES"
        --fork-retry-backoff "$FORK_RETRY_BACKOFF"
      )
    fi

    log_file="$(mktemp)"
    set +e
    forge "${forge_args[@]}" 2>&1 | tee "$log_file"
    status=$?
    set -e

    if [[ "$status" -eq 0 ]]; then
      rm -f "$log_file"
      break
    fi

    if grep -Eqi "No tests to run" "$log_file"; then
      rm -f "$log_file"
      echo "No tests to run for $test_file, skipping."
      file_result="no_tests"
      break
    fi

    if grep -Eqi "429|too many requests|rate limit" "$log_file"; then
      rm -f "$log_file"
      if [[ "$attempt" -lt "$MAX_FILE_RETRIES" ]]; then
        delay=$((FILE_RETRY_BACKOFF_SECONDS * attempt))
        echo "Rate limit detected, retrying in ${delay}s..."
        sleep "$delay"
        attempt=$((attempt + 1))
        continue
      fi
      echo "Rate limit persisted after ${MAX_FILE_RETRIES} attempts."
      file_result="rate_limit_failed"
      break
    fi

    collect_failed_tests_from_log "$test_file" "$log_file"
    rm -f "$log_file"
    echo "Test failure is not a rate-limit error."
    file_result="test_failed"
    break
  done

  if [[ "$file_result" == "test_failed" ]]; then
    failed_test_files+=("$test_file")
    if [[ "$STOP_ON_TEST_FAILURE" == "1" ]]; then
      echo "Stopping due to STOP_ON_TEST_FAILURE=1."
      exit 1
    fi
  elif [[ "$file_result" == "rate_limit_failed" ]]; then
    failed_rate_limit_files+=("$test_file")
    if [[ "$STOP_ON_TEST_FAILURE" == "1" ]]; then
      echo "Stopping due to STOP_ON_TEST_FAILURE=1."
      exit 1
    fi
  elif [[ "$file_result" == "no_tests" ]]; then
    skipped_no_tests_files+=("$test_file")
  fi

  if [[ "$i" -lt "$last_index" ]]; then
    echo "Sleeping ${SLEEP_SECONDS}s before next test file..."
    sleep "$SLEEP_SECONDS"
  fi
done

echo
echo "=== Test run summary ==="
echo "Total files: ${#TEST_FILES[@]}"
echo "Skipped (no tests): ${#skipped_no_tests_files[@]}"
echo "Failed (test assertions/reverts): ${#failed_test_cases[@]}"
echo "Failed (rate limit after retries): ${#failed_rate_limit_files[@]}"

if [[ "${#failed_test_cases[@]}" -gt 0 ]]; then
  echo "Failed tests:"
  for t in "${failed_test_cases[@]}"; do
    echo "  - $t"
  done
fi

if [[ "${#skipped_no_tests_files[@]}" -gt 0 ]]; then
  echo "Skipped files (no tests):"
  for f in "${skipped_no_tests_files[@]}"; do
    echo "  - $f"
  done
fi

if [[ "${#failed_rate_limit_files[@]}" -gt 0 ]]; then
  echo "Files with persistent rate limits:"
  for f in "${failed_rate_limit_files[@]}"; do
    echo "  - $f"
  done
fi

if [[ "${#failed_test_files[@]}" -gt 0 || "${#failed_rate_limit_files[@]}" -gt 0 ]]; then
  exit 1
fi
