// SPDX-License-Identifier: BUSL-1.1

import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { setTimeout as delay } from 'node:timers/promises';
import { WebSocketServer } from 'ws';

export const factoryAddress = '0x4e59b44847b379578588920ca78fbf26c0b4956c';
export const factoryCode = '0x7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe03601600081602082378035828234f58015156039578182fd5b8082525050506014600cf3';
export const addressPattern = /^0x[0-9a-f]{40}$/i;
export const dataPattern = /^0x(?:[0-9a-f]{2})*$/i;
export const quantityPattern = /^0x[0-9a-f]+$/i;

const readMethods = new Set([
  'net_version', 'web3_clientVersion', 'eth_chainId', 'eth_blockNumber', 'eth_call',
  'eth_estimateGas', 'eth_feeHistory', 'eth_gasPrice', 'eth_maxPriorityFeePerGas',
  'eth_getBalance', 'eth_getBlockByHash', 'eth_getBlockByNumber', 'eth_getBlockReceipts',
  'eth_getCode', 'eth_getLogs', 'eth_getProof', 'eth_getStorageAt',
  'eth_getTransactionByHash', 'eth_getTransactionCount', 'eth_getTransactionReceipt',
]);

export function upstreamRpc(url) {
  if (!/^https?:$/.test(new URL(url).protocol)) throw new Error('Use an HTTP(S) RPC URL');

  return async (method, params = []) => {
    let result;
    try {
      const response = await fetch(url, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
        redirect: 'error',
        signal: AbortSignal.timeout(25_000),
      });
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      result = await response.json();
    } catch {
      throw new Error(`Upstream RPC unavailable for ${method}`);
    }
    if (result.error) throw Object.assign(new Error(result.error.message), { rpcError: result.error });
    if (!Object.hasOwn(result, 'result')) throw new Error(`Invalid upstream RPC response for ${method}`);
    return result.result;
  };
}

export async function startSigningRpc({ rpc, deployer, chainId, deploying, readOnly, sendToWallet }) {
  const path = `/${randomBytes(24).toString('hex')}`;
  const server = new WebSocketServer({
    host: '127.0.0.1', port: 0, path, maxPayload: 512 * 1024,
    verifyClient: ({ origin }) => !origin,
  });
  let signing = false;
  const requestedNonces = new Set();
  const deploymentHashes = new Set();

  async function handle({ method, params, id }) {
    try {
      let result;
      if (method === 'eth_sendTransaction') {
        if (readOnly) throw new Error('Deployment bridge only exposes reads over WebSocket');
        if (signing) throw new Error('A Tangem request is already pending');
        signing = true;
        try {
          const [request] = params;
          const { from, to, nonce, gas, gasPrice, maxFeePerGas, maxPriorityFeePerGas } = request;
          const data = request.input ?? request.data ?? '0x';
          const value = request.value ?? '0x0';
          if (params.length !== 1 || from?.toLowerCase() !== deployer || !addressPattern.test(to) ||
              !dataPattern.test(data) || !quantityPattern.test(value) ||
              (request.chainId != null && BigInt(request.chainId) !== chainId) ||
              (request.data != null && request.input != null && request.data !== request.input) ||
              request.authorizationList != null || request.accessList?.length ||
              (request.type != null && BigInt(request.type) > 2n)) {
            throw new Error('Invalid Tangem transaction, sender, or chain');
          }
          if (deploying && (to.toLowerCase() !== factoryAddress || data.length <= 66 || BigInt(value) !== 0n)) {
            throw new Error('Deployment must call the verified CREATE2 factory');
          }
          if (BigInt(await rpc('eth_chainId')) !== chainId) throw new Error('RPC network changed');
          const pendingNonce = BigInt(await rpc('eth_getTransactionCount', [deployer, 'pending']));
          if (nonce != null && BigInt(nonce) !== pendingNonce) throw new Error('Sender nonce changed. Check pending transactions');
          if (requestedNonces.has(pendingNonce)) throw new Error('This nonce was already requested. Check Tangem history');
          requestedNonces.add(pendingNonce);

          const transaction = {
            from: deployer, to, data, value, nonce: `0x${pendingNonce.toString(16)}`,
            chainId: `0x${chainId.toString(16)}`, gas, gasPrice, maxFeePerGas, maxPriorityFeePerGas,
          };
          result = await sendToWallet(transaction);
          if (!/^0x[0-9a-f]{64}$/i.test(result)) throw new Error('Tangem returned an invalid transaction hash');
          console.error(`Tangem submitted ${result}. Waiting for confirmation on chain ${chainId}.`);

          let submitted;
          for (let attempt = 0; attempt < 20; attempt++) {
            submitted = await rpc('eth_getTransactionByHash', [result]);
            if (submitted) break;
            await delay(1_000);
          }
          if (!submitted || submitted.from?.toLowerCase() !== deployer ||
              submitted.to?.toLowerCase() !== to.toLowerCase() || submitted.input?.toLowerCase() !== data.toLowerCase() ||
              BigInt(submitted.value) !== BigInt(value) || BigInt(submitted.nonce) !== pendingNonce) {
            throw new Error(`Check ${result} on chain ${chainId}. RPC did not confirm the requested transaction`);
          }
          if (deploying) {
            deploymentHashes.add(result.toLowerCase());
          } else {
            let receipt;
            for (let attempt = 0; attempt < 60; attempt++) {
              receipt = await rpc('eth_getTransactionReceipt', [result]);
              if (receipt) break;
              await delay(1_000);
            }
            if (!receipt) throw new Error(`Check ${result} on chain ${chainId}. Receipt is pending`);
            if (BigInt(receipt.status) !== 1n) throw new Error(`Transaction ${result} reverted on chain ${chainId}`);
            console.error(`Tangem confirmed ${result} in block ${BigInt(receipt.blockNumber)}`);
          }
        } finally {
          signing = false;
        }
      } else if (readMethods.has(method)) {
        result = await rpc(method, params);
        if (method === 'eth_getTransactionReceipt' && typeof params?.[0] === 'string' &&
            quantityPattern.test(result?.status) && quantityPattern.test(result?.blockNumber) &&
            deploymentHashes.delete(params[0].toLowerCase())) {
          const status = BigInt(result.status) === 1n ? 'confirmed' : 'reverted';
          console.error(`Tangem ${status} ${params[0]} in block ${BigInt(result.blockNumber)}`);
        }
      } else {
        throw Object.assign(new Error(`Unsupported RPC method ${method}`), { rpcError: { code: -32601, message: `Unsupported RPC method ${method}` } });
      }
      return { jsonrpc: '2.0', id, result };
    } catch (error) {
      return { jsonrpc: '2.0', id, error: error.rpcError ?? { code: -32000, message: error.message } };
    }
  }

  server.on('connection', (socket) => {
    socket.on('error', () => socket.terminate());
    socket.on('message', async (message) => {
      if (socket.readyState !== socket.OPEN) return;
      let response;
      try {
        const request = JSON.parse(message.toString());
        response = Array.isArray(request) ? await Promise.all(request.map((item) => handle(item))) : await handle(request);
      } catch {
        response = { jsonrpc: '2.0', id: null, error: { code: -32600, message: 'Invalid request' } };
      }
      if (socket.readyState === socket.OPEN) socket.send(JSON.stringify(response));
    });
  });

  await once(server, 'listening');
  return {
    url: `ws://127.0.0.1:${server.address().port}${path}`,
    close() {
      for (const socket of server.clients) socket.terminate();
      server.close();
    },
  };
}
