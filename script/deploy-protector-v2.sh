#!/usr/bin/env bash
# SPDX-License-Identifier: BUSL-1.1

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

PROTECTOR_DEPLOY_SCRIPT="script/deploy/DeployProtectorV2Enhanced.s.sol:DeployProtectorV2Enhanced"

env_file="${ENV_FILE:-.env}"
if [[ -f "$env_file" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$env_file"
  set +a
fi
unset PRIVATE_KEY

network="${1:-${NETWORK:-}}"
case "$network" in
  ethereum) chain_id=1; network_rpc_url="${ALCHEMY_ETHEREUM_URL:-}" ;;
  arbitrum) chain_id=42161; network_rpc_url="${ALCHEMY_ARBITRUM_URL:-}" ;;
  base) chain_id=8453; network_rpc_url="${ALCHEMY_BASE_URL:-}" ;;
  optimism) chain_id=10; network_rpc_url="${ALCHEMY_OP_URL:-}" ;;
  polygon) chain_id=137; network_rpc_url="${ALCHEMY_POLYGON_URL:-}" ;;
  bsc) chain_id=56; network_rpc_url="${ALCHEMY_BSC_URL:-}" ;;
  robinhood) chain_id=4663; network_rpc_url="${ALCHEMY_ROBINHOOD_URL:-}" ;;
  "") chain_id=0; network_rpc_url="" ;;
  *)
    echo "protector deploy: pass ethereum|arbitrum|base|optimism|polygon|bsc|robinhood" >&2
    exit 1
    ;;
esac
rpc_url="${RPC_URL:-$network_rpc_url}"

if [[ -z "$rpc_url" ]]; then
  echo "protector deploy: RPC URL is empty" >&2
  exit 1
fi

echo "protector deploy: deploying ProtectorV2 with Tangem"
TANGEM_UPSTREAM_RPC="$rpc_url" PROTECTOR_CHAIN_ID="$chain_id" \
  node script/tangem/run.mjs "$chain_id" deploy "$PROTECTOR_DEPLOY_SCRIPT"
