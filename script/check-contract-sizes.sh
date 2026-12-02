#!/usr/bin/env bash
# SPDX-License-Identifier: BUSL-1.1

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

log_file="$(mktemp)"
cleanup() {
  rm -f "$log_file"
}
trap cleanup EXIT

set +e
forge build --sizes 2>&1 | tee "$log_file"
build_status=$?
set -e

trim() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

rows=0
declare -a violations=()
ignored_rows=0

is_test_contract() {
  local contract="$1"
  local contract_name="${contract%% (*}"

  case "$contract_name" in
    *[Tt][Ee][Ss][Tt]*)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

while IFS='|' read -r _ contract _ _ runtime_margin initcode_margin _; do
  contract="$(trim "${contract:-}")"
  runtime_margin="$(trim "${runtime_margin:-}")"
  initcode_margin="$(trim "${initcode_margin:-}")"

  if [[ -z "$contract" || "$contract" == "Contract" ]]; then
    continue
  fi

  if [[ ! "$runtime_margin" =~ ^-?[0-9][0-9,]*$ || ! "$initcode_margin" =~ ^-?[0-9][0-9,]*$ ]]; then
    continue
  fi

  rows=$((rows + 1))

  if is_test_contract "$contract"; then
    ignored_rows=$((ignored_rows + 1))
    continue
  fi

  runtime_margin_num="${runtime_margin//,/}"
  initcode_margin_num="${initcode_margin//,/}"

  if (( runtime_margin_num < 0 || initcode_margin_num < 0 )); then
    violations+=("$contract | runtime margin: $runtime_margin | initcode margin: $initcode_margin")
  fi
done <"$log_file"

if (( rows == 0 )); then
  echo "size check: failed to parse contract size table from forge output." >&2
  exit 1
fi

if [[ "$build_status" -ne 0 && "${#violations[@]}" -eq 0 ]]; then
  echo "size check: forge reported size-limit failures, but only ignored test contracts exceeded the limit."
fi

if (( ${#violations[@]} > 0 )); then
  echo
  echo "size check: contract size limit exceeded:"
  for violation in "${violations[@]}"; do
    echo "  - $violation"
  done
  exit 1
fi

echo "size check: all contract sizes are within limits."
if (( ignored_rows > 0 )); then
  echo "size check: ignored $ignored_rows test contract(s)."
fi
