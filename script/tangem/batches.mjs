// SPDX-License-Identifier: BUSL-1.1

import { createHash } from 'node:crypto';
import { factoryAddress } from './rpc.mjs';

export const multicallAddress = '0xca11bde05977b3631167028862be2a173976ca11';
const multicallCodeHash = '2756d7c52baee85cacb504f6ee1df7aad6809ac8d94a4a111d76991f90d36d6e';
const gasCaps = { 10: 16_777_216, 56: 16_777_216, 137: 32_000_000, 4663: 32_000_000, 8453: 16_777_216, 42161: 32_000_000 };
const walletConnectCalldataLimit = 38_500;

function word(number) {
  return number.toString(16).padStart(64, '0');
}

function encodeBatch(calls) {
  let offset = calls.length * 32;
  let offsets = '';
  let tuples = '';
  for (const call of calls) {
    const calldata = call.data.slice(2);
    const padded = calldata.padEnd(Math.ceil(calldata.length / 64) * 64, '0');
    offsets += word(offset);
    tuples += factoryAddress.slice(2).padStart(64, '0') + word(0) + word(96) + word(calldata.length / 2) + padded;
    offset += 128 + padded.length / 2;
  }
  return '0x82ad56cb' + word(32) + word(calls.length) + offsets + tuples;
}

export async function planBatches(rpc, deployer, chainId, calls, readerLibraries) {
  const code = await rpc('eth_getCode', [multicallAddress, 'latest']);
  if (createHash('sha256').update(Buffer.from(code.slice(2), 'hex')).digest('hex') !== multicallCodeHash) {
    throw new Error(`Unexpected Multicall3 runtime on chain ${chainId}`);
  }
  if (!calls.length) return [];

  const { gasLimit } = await rpc('eth_getBlockByNumber', ['latest', false]);
  const gasCap = Math.min(Number(BigInt(gasLimit)), gasCaps[Number(chainId)]);
  const availableBytes = walletConnectCalldataLimit - 68;
  const jobs = calls.map((call) => ({
    call,
    bytes: 160 + Math.ceil((call.data.length - 2) / 64) * 32,
    gas: call.estimatedGas,
  }));
  const totalBytes = jobs.reduce((sum, job) => sum + job.bytes, 0);
  const totalGas = jobs.reduce((sum, job) => sum + job.gas, 0);
  const load = ({ bytes, gas }) => Math.max(bytes / availableBytes, gas / gasCap);
  jobs.sort((first, second) => load(second) - load(first));
  const readerJobs = jobs.filter((job) => /^ProdReader[12]$/.test(job.call.name));
  const libraryJobs = jobs.filter((job) => !readerJobs.includes(job));
  const readerOrders = readerJobs.length < 2 ? [readerJobs] : [readerJobs, [...readerJobs].reverse()];
  const fits = (batch, job) => batch.bytes + job.bytes <= availableBytes && batch.gas + job.gas <= gasCap;

  let lastFailure;
  for (let count = Math.max(1, Math.ceil(totalBytes / availableBytes), Math.ceil(totalGas / gasCap)); count <= jobs.length; count++) {
    for (const readerOrder of readerOrders) {
      const batches = Array.from({ length: count }, () => ({ libraries: [], readers: [], bytes: 0, gas: 0 }));
      const readerSlots = [];
      for (const job of readerOrder) {
        const index = batches.findLastIndex((batch) => fits(batch, job));
        if (index === -1) break;
        const batch = batches[index];
        batch.bytes += job.bytes;
        batch.gas += job.gas;
        batch.readers.push(job.call);
        readerSlots.push({ index, libraries: readerLibraries.get(job.call.name) });
      }
      if (readerSlots.length !== readerJobs.length) continue;

      for (const job of libraryJobs) {
        const address = job.call.address.toLowerCase();
        let lastIndex = count - 1;
        for (const reader of readerSlots) {
          if (reader.libraries.has(address)) lastIndex = Math.min(lastIndex, reader.index);
        }
        const batch = batches.slice(0, lastIndex + 1).sort((first, second) => load(second) - load(first))
          .find((candidate) => fits(candidate, job));
        if (!batch) break;
        batch.bytes += job.bytes;
        batch.gas += job.gas;
        batch.libraries.push(job.call);
      }
      const groups = batches.map((batch) => [...batch.libraries, ...batch.readers]).filter((group) => group.length);
      if (groups.reduce((sum, group) => sum + group.length, 0) !== jobs.length) continue;

      try {
        return await Promise.all(groups.map(async (group) => {
          const data = encodeBatch(group);
          const estimate = Number(BigInt(await rpc('eth_estimateGas', [{ from: deployer, to: multicallAddress, data, value: '0x0' }])));
          if (!Number.isSafeInteger(estimate) || estimate <= 0 || estimate > gasCap) {
            throw new Error(`Batch estimate ${estimate} exceeds transaction limit ${gasCap}`);
          }
          return { calls: group, data, gas: Math.min(gasCap, Math.ceil(estimate * 1.05)) };
        }));
      } catch (error) {
        lastFailure = error;
      }
    }
  }
  throw new Error(`Cannot fit deployment on chain ${chainId}${lastFailure ? `. ${lastFailure.message}` : ''}`);
}
