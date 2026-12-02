// SPDX-License-Identifier: BUSL-1.1

import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { dataPattern, quantityPattern } from './rpc.mjs';

export async function validateSignedBatch(raw, expected) {
  if (typeof raw !== 'string' || !dataPattern.test(raw) || raw.length <= expected.data.length ||
      raw.length > expected.data.length + 1024) {
    throw new Error('Tangem did not return a raw signed deployment transaction');
  }

  const decoder = spawn('cast', ['decode-transaction', '--json'], { stdio: ['pipe', 'pipe', 'ignore'] });
  decoder.stdin.on('error', () => {});
  let response = '';
  decoder.stdout.setEncoding('utf8');
  decoder.stdout.on('data', (chunk) => { response += chunk; });
  decoder.stdin.end(raw);
  const [code] = await once(decoder, 'close');
  if (code !== 0) throw new Error('Unable to decode the transaction signed by Tangem');

  const signed = JSON.parse(response);
  const mismatches = [];
  if (!['0x0', '0x1', '0x2'].includes(signed.type)) mismatches.push('transaction type');
  if (signed.signer?.toLowerCase() !== expected.from) mismatches.push('signer');
  if (signed.to?.toLowerCase() !== expected.to) mismatches.push('destination');
  if (signed.input?.toLowerCase() !== expected.data) mismatches.push('calldata');
  if (signed.accessList?.length) mismatches.push('access list');
  for (const field of ['chainId', 'nonce', 'value']) {
    if (!quantityPattern.test(signed[field]) || BigInt(signed[field]) !== BigInt(expected[field])) {
      mismatches.push(field);
    }
  }
  if (!quantityPattern.test(signed.gas) || BigInt(signed.gas) === 0n) {
    mismatches.push('invalid gas limit');
  } else if (BigInt(signed.gas) > BigInt(expected.gas)) {
    mismatches.push(`gas limit ${BigInt(signed.gas)} exceeds prepared maximum ${BigInt(expected.gas)}`);
  }
  if (!/^0x[0-9a-f]{64}$/i.test(signed.hash)) mismatches.push('transaction hash');
  if (mismatches.length) {
    throw new Error(`Tangem signature failed validation (${mismatches.join(', ')}). The script did not broadcast the batch.`);
  }
  return { raw, hash: signed.hash.toLowerCase(), gas: signed.gas };
}
