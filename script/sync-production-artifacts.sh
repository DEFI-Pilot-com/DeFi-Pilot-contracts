#!/usr/bin/env bash
# SPDX-License-Identifier: BUSL-1.1

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

CONFIG_FILE="${CONFIG_FILE:-foundry.toml}"
DESTINATION="public/v2"
declare -a ARTIFACTS=()
declare -a COPIED=()
declare -a EXPECTED_DESTINATIONS=()
declare -a PRESERVED_DESTINATIONS=("public/v2/reader-addresses.json")

trim() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

append_quoted_values() {
  local segment="$1"
  local rest="$segment"

  while [[ "$rest" =~ \"([^\"]+)\" ]]; do
    ARTIFACTS+=("${BASH_REMATCH[1]}")
    rest="${rest#*"${BASH_REMATCH[0]}"}"
  done
}

parse_production_config() {
  local in_production=0
  local in_artifacts_list=0

  while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
    local line="${raw_line%%#*}"
    local trimmed
    trimmed="$(trim "$line")"

    if [[ -z "$trimmed" ]]; then
      continue
    fi

    if [[ "$trimmed" =~ ^\[[^]]+\]$ ]]; then
      if [[ "$trimmed" == "[production]" || "$trimmed" == "[profile.production]" || "$trimmed" == "[profile.default.production]" ]]; then
        in_production=1
      else
        in_production=0
      fi
      in_artifacts_list=0
      continue
    fi

    if [[ "$in_production" -ne 1 ]]; then
      continue
    fi

    if [[ "$in_artifacts_list" -eq 1 ]]; then
      append_quoted_values "$trimmed"
      if [[ "$trimmed" == *"]"* ]]; then
        in_artifacts_list=0
      fi
      continue
    fi

    if [[ "$trimmed" =~ ^artifacts[[:space:]]*=[[:space:]]*\[(.*)$ ]]; then
      local remainder="${BASH_REMATCH[1]}"
      append_quoted_values "$remainder"
      if [[ "$remainder" != *"]"* ]]; then
        in_artifacts_list=1
      fi
      continue
    fi

    if [[ "$trimmed" =~ ^destination[[:space:]]*=[[:space:]]*\"([^\"]+)\"$ ]]; then
      DESTINATION="${BASH_REMATCH[1]}"
      continue
    fi
  done <"$CONFIG_FILE"
}

ensure_unique_destination() {
  local destination_path="$1"
  local source_path="$2"
  local pair existing_destination existing_source

  for pair in "${COPIED[@]}"; do
    existing_destination="${pair%%|*}"
    existing_source="${pair##*|}"

    if [[ "$existing_destination" == "$destination_path" && "$existing_source" != "$source_path" ]]; then
      echo "production sync: destination collision '$destination_path' for:" >&2
      echo "  - $existing_source" >&2
      echo "  - $source_path" >&2
      echo "Use unique artifact file names or a different destination layout." >&2
      return 1
    fi
  done
}

sync_artifacts() {
  mkdir -p "$DESTINATION"

  local source_path destination_path artifact
  local copied_count=0
  for artifact in "${ARTIFACTS[@]}"; do
    source_path="$artifact"
    if [[ ! -f "$source_path" ]]; then
      echo "production sync: missing artifact '$source_path'. Run 'forge build' first." >&2
      return 1
    fi

    destination_path="$DESTINATION/$(basename "$source_path")"
    ensure_unique_destination "$destination_path" "$source_path"
    cp "$source_path" "$destination_path"
    git add "$destination_path"
    COPIED+=("$destination_path|$source_path")
    EXPECTED_DESTINATIONS+=("$destination_path")

    copied_count=$((copied_count + 1))
    echo "production sync: $source_path -> $destination_path"
  done

  echo "production sync: copied $copied_count artifacts."
}

prune_destination_artifacts() {
  local file expected
  local keep
  local removed_count=0

  while IFS= read -r file; do
    keep=0
    for expected in "${EXPECTED_DESTINATIONS[@]}"; do
      if [[ "$file" == "$expected" ]]; then
        keep=1
        break
      fi
    done

    if [[ "$keep" -eq 1 ]]; then
      continue
    fi

    for expected in "${PRESERVED_DESTINATIONS[@]}"; do
      if [[ "$file" == "$expected" ]]; then
        keep=1
        break
      fi
    done

    if [[ "$keep" -eq 1 ]]; then
      continue
    fi

    rm -f "$file"
    git add -u "$file"
    removed_count=$((removed_count + 1))
    echo "production sync: removed stale artifact $file"
  done < <(find "$DESTINATION" -maxdepth 1 -type f -name "*.json" | sort)

  echo "production sync: removed $removed_count stale artifacts."
}

main() {
  if [[ ! -f "$CONFIG_FILE" ]]; then
    echo "production sync: config file '$CONFIG_FILE' not found." >&2
    exit 1
  fi

  parse_production_config

  if [[ "${#ARTIFACTS[@]}" -eq 0 ]]; then
    echo "production sync: no artifacts configured in production section."
    exit 0
  fi

  sync_artifacts
  prune_destination_artifacts
}

main "$@"
