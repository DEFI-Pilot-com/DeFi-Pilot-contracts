#!/usr/bin/env bash
# SPDX-License-Identifier: BUSL-1.1

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

if [[ -f .env ]]; then
  set -a
  source .env
  set +a
fi
unset PRIVATE_KEY

reader="${1:-both}"
hash1=-
hash2=-
case "$reader" in
  1|2|both) ;;
  *) echo "Choose reader 1, 2 or both" >&2; exit 1 ;;
esac
if [[ "$reader" != 2 ]]; then
  hash1="$(PRINT_HASH=1 ./script/deploy-prodreader1-if-needed.sh)"
fi
if [[ "$reader" != 1 ]]; then
  hash2="$(PRINT_HASH=1 ./script/deploy-prodreader2-if-needed.sh)"
fi

registry=public/v2/reader-addresses.json
networks=(
  'arbitrum:42161:ALCHEMY_ARBITRUM_URL'
  'optimism:10:ALCHEMY_OP_URL'
  'base:8453:ALCHEMY_BASE_URL'
  'polygon:137:ALCHEMY_POLYGON_URL'
  'bsc:56:ALCHEMY_BSC_URL'
  'robinhood:4663:ALCHEMY_ROBINHOOD_URL'
)
for entry in "${networks[@]}"; do
  IFS=: read -r network chain_id rpc_variable <<<"$entry"
  network_hash2="$hash2"
  if [[ "$network" == bsc ]]; then network_hash2=-; fi
  if [[ "$hash1" == - && "$network_hash2" == - ]]; then continue; fi

  previous_registry=""
  if [[ -f "$registry" ]]; then previous_registry="$(git hash-object -- "$registry")"; fi
  if [[ -f "$registry" && "${FORCE:-0}" != 1 ]]; then
    outdated="$(node - "$registry" "$network" "$chain_id" "$hash1" "$network_hash2" <<'NODE'
const fs = require('node:fs');
const [path, network, chain, hash1, hash2] = process.argv.slice(2);
const entry = JSON.parse(fs.readFileSync(path, 'utf8'))[network];
const outdated = [hash1, hash2].some((hash, index) => hash !== '-' &&
  (entry?.chainId !== Number(chain) || entry[`prodReader${index + 1}BytecodeHash`] !== hash));
process.stdout.write(outdated ? 'yes' : 'no');
NODE
)"
    if [[ "$outdated" == no ]]; then echo "Readers already up to date on $network."; continue; fi
  fi

  if [[ -z "${!rpc_variable:-}" ]]; then echo "Missing $rpc_variable for $network" >&2; exit 1; fi
  TANGEM_UPSTREAM_RPC="${!rpc_variable}" node script/tangem/run.mjs "$chain_id" deploy-readers "$network" "$hash1" "$network_hash2"
  if [[ "$(git hash-object -- "$registry")" != "$previous_registry" ]]; then
    git add -- "$registry"
  fi
done
