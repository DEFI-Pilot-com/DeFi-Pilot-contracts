// SPDX-License-Identifier: BUSL-1.1

import { setTimeout as delay } from 'node:timers/promises';
import { addressPattern, dataPattern, quantityPattern } from './rpc.mjs';

export const transactionHashPattern = /^0x[0-9a-f]{64}$/i;
const confirmationWaitMs = 60_000;

export async function availableNonce(rpc, deployer, chainId, { minimumNonce = 0n, signal } = {}) {
  const deadline = Date.now() + confirmationWaitMs;
  let waiting = false;
  while (true) {
    signal?.throwIfAborted();
    const [network, latest, pending] = await Promise.all([
      rpc('eth_chainId'),
      rpc('eth_getTransactionCount', [deployer, 'latest']).then(BigInt),
      rpc('eth_getTransactionCount', [deployer, 'pending']).then(BigInt),
    ]);
    if (BigInt(network) !== chainId) throw new Error('RPC network changed');
    if (latest >= minimumNonce && pending >= latest) {
      if (latest !== pending) throw new Error('Deployer has a pending transaction on this network');
      return `0x${pending.toString(16)}`;
    }
    if (Date.now() >= deadline) throw new Error('RPC has not exposed a consistent deployer nonce. Retry the same command to resume.');
    if (!waiting) {
      console.error('Waiting for the RPC to expose a consistent deployer nonce.');
      waiting = true;
    }
    await delay(1_000, undefined, { signal });
  }
}

export async function checkBatchReceipt({ rpc, hash, initialReceipt, addresses = [], signal }) {
  const deadline = Date.now() + confirmationWaitMs;
  const read = (method, params) => rpc(method, params).catch(() => undefined);
  let receipt = initialReceipt;
  let waitingForState = false;
  while (Date.now() < deadline) {
    signal.throwIfAborted();
    receipt ??= await read('eth_getTransactionReceipt', [hash]);
    if (receipt) {
      if (!transactionHashPattern.test(receipt.transactionHash) || receipt.transactionHash.toLowerCase() !== hash.toLowerCase() ||
          (receipt.blockNumber != null && !quantityPattern.test(receipt.blockNumber)) ||
          (receipt.status != null && (!quantityPattern.test(receipt.status) || ![0n, 1n].includes(BigInt(receipt.status))))) {
        throw new Error(`Invalid receipt for reader batch ${hash}`);
      }
      if (receipt.blockNumber != null && receipt.status != null && transactionHashPattern.test(receipt.blockHash)) {
        const head = await read('eth_blockNumber');
        if (quantityPattern.test(head) && BigInt(head) >= BigInt(receipt.blockNumber)) {
          const block = await read('eth_getBlockByNumber', [receipt.blockNumber, false]);
          if (transactionHashPattern.test(block?.hash) && block.hash.toLowerCase() === receipt.blockHash.toLowerCase()) {
            if (BigInt(receipt.status) === 0n) {
              if (process.env.TANGEM_RETRY_REVERTED === hash) return;
              throw new Error(`Reader batch ${hash} reverted. To authorize a new attempt, set TANGEM_RETRY_REVERTED=${hash}.`);
            }
            const codes = await Promise.all(addresses.map((address) => read('eth_getCode', [address, head])));
            if (codes.every((code) => dataPattern.test(code) && code !== '0x')) {
              console.error(`Reader batch ${hash} confirmed in block ${BigInt(receipt.blockNumber)}.`);
              return head;
            }
          }
        }
      }
      if (!waitingForState) {
        console.error(`Receipt seen for reader batch ${hash}. Waiting for the RPC to expose its confirmed block and state.`);
        waitingForState = true;
      }
    }
    receipt = undefined;
    await delay(1_000, undefined, { signal });
  }
  const detail = waitingForState ? 'Confirmed block or deployed state is not available from the RPC' : 'Receipt is still pending';
  throw new Error(`${detail} for reader batch ${hash}. Retry the same command to resume.`);
}

export async function confirmReaderSubmission({ rpc, deployer, chainId, submission, signal, resume }) {
  const { hash, raw, nonce, addresses } = submission;
  if (!transactionHashPattern.test(hash) || !dataPattern.test(raw) || raw === '0x' ||
      !quantityPattern.test(nonce) || !Array.isArray(addresses) || !addresses.length ||
      !addresses.every((address) => addressPattern.test(address))) {
    throw new Error('Invalid saved reader submission');
  }

  let receipt = resume ? await rpc('eth_getTransactionReceipt', [hash]).catch(() => undefined) : null;
  if (receipt === null && (!resume || await rpc('eth_getTransactionByHash', [hash]).catch(() => undefined) === null)) {
    if (resume && await availableNonce(rpc, deployer, chainId) !== nonce) {
      throw new Error(`Deployer nonce changed while reader batch ${hash} was unresolved. Check that hash before continuing.`);
    }
    signal.throwIfAborted();
    console.error(`${resume ? 'Resuming' : 'Submitting'} signed reader batch ${hash} (nonce ${BigInt(nonce)}).`);
    let result;
    try {
      result = await rpc('eth_sendRawTransaction', [raw]);
    } catch (error) {
      console.error(`Broadcast of ${hash} was not acknowledged: ${error.message}`);
      receipt = await rpc('eth_getTransactionReceipt', [hash]).catch(() => undefined);
      if (receipt === null && await rpc('eth_getTransactionByHash', [hash]).catch(() => undefined) === null) {
        throw new Error(`Reader batch ${hash} remains saved. Retry the same command to check its status.`);
      }
    }
    if (result !== undefined && (!transactionHashPattern.test(result) || result.toLowerCase() !== hash)) {
      throw new Error(`RPC returned a different hash for signed reader batch ${hash}`);
    }
  }

  if (!receipt) console.error(`Waiting for confirmation of ${hash} on chain ${chainId}.`);
  return checkBatchReceipt({ rpc, hash, initialReceipt: receipt, addresses, signal });
}
