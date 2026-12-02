// SPDX-License-Identifier: BUSL-1.1

import { createHash } from 'node:crypto';
import { readFile, readdir } from 'node:fs/promises';
import { basename, join } from 'node:path';
import { addressPattern, dataPattern } from './rpc.mjs';

const solidityMetadataDigest = /(?<=a2646970667358221220)[0-9a-f]{64}(?=64736f6c6343[0-9a-f]{6}0033$)/;
const zeroMetadataDigest = '0'.repeat(64);

async function readOptionalJson(path) {
  try {
    return JSON.parse(await readFile(path, 'utf8'));
  } catch (error) {
    if (['ENOENT', 'ENOTDIR', 'EISDIR'].includes(error.code) || error instanceof SyntaxError) return undefined;
    throw error;
  }
}

export async function findReusableLibraries({ rpc, chainId, reader, links }) {
  const readerNumber = /^ProdReader([12])$/.exec(reader)?.[1];
  if (!readerNumber) throw new Error(`Unknown library set for ${reader}`);

  const [registry, broadcast] = await Promise.all([
    readOptionalJson('public/v2/reader-addresses.json'),
    readOptionalJson(join('broadcast', `Deploy${reader}Libraries.s.sol`, chainId.toString(), 'run-latest.json')),
  ]);
  const [network, registered] = Object.entries(registry ?? {}).find(([, entry]) => entry?.chainId === Number(chainId)) ?? [];
  const registeredReader = registered?.[`prodReader${readerNumber}`];
  const recordedLinks = new Map();
  if (typeof registeredReader === 'string' && addressPattern.test(registeredReader)) {
    const directories = await readdir('deployments').catch((error) => {
      if (error.code === 'ENOENT') return [];
      throw error;
    });
    const planPrefix = `.tangem-readers-${network}-`;
    for (const directory of directories) {
      if (!directory.startsWith(planPrefix) || !/^[0-9a-f]{64}$/.test(directory.slice(planPrefix.length))) continue;
      const plan = await readOptionalJson(join('deployments', directory, 'completed.json'));
      if (typeof plan?.entries?.[`prodReader${readerNumber}`] !== 'string' ||
          plan.entries[`prodReader${readerNumber}`].toLowerCase() !== registeredReader.toLowerCase()) continue;
      const report = plan?.reports?.[`prod-reader-${readerNumber}-libraries.txt`];
      const list = typeof report === 'string' && /^LIBRARIES=(.+)$/m.exec(report)?.[1];
      if (!list) continue;
      for (const link of list.split(',')) {
        const [, name, address] = link.split(':');
        if (addressPattern.test(address)) recordedLinks.set(name, address);
      }
      break;
    }
  }

  const broadcastLinks = new Map();
  if (Array.isArray(broadcast?.transactions)) {
    for (const entry of broadcast.transactions) {
      if (typeof entry?.contractAddress === 'string' && addressPattern.test(entry.contractAddress)) {
        broadcastLinks.set(entry.contractName, entry.contractAddress);
      }
    }
  }

  const reusable = new Map();
  for (const link of links) {
    if (typeof link !== 'string') continue;
    const [source, name] = link.split(':');
    if (!name || !/^[a-zA-Z_$][\w$]*$/.test(name) || !source.endsWith('.sol')) continue;
    const registryField = name.charAt(0).toLowerCase() + name.slice(1);
    const candidates = new Set([recordedLinks.get(name), registered?.[registryField], broadcastLinks.get(name)]
      .filter((address) => typeof address === 'string' && addressPattern.test(address)).map((address) => address.toLowerCase()));
    if (!candidates.size) continue;

    const artifact = await readOptionalJson(join('out', basename(source), `${name}.json`));
    const runtime = artifact?.deployedBytecode;
    if (typeof runtime?.object !== 'string' || !dataPattern.test(runtime.object) || runtime.object.length <= 2) continue;
    if ([runtime.linkReferences, runtime.immutableReferences].some((references) => references != null &&
        (typeof references !== 'object' || Array.isArray(references) || Object.keys(references).length))) continue;
    const expected = runtime.object.toLowerCase().replace(solidityMetadataDigest, zeroMetadataDigest);
    for (const address of candidates) {
      const code = await rpc('eth_getCode', [address, 'latest']);
      if (typeof code !== 'string' || !dataPattern.test(code) ||
          code.toLowerCase().replace(solidityMetadataDigest, zeroMetadataDigest) !== expected) continue;
      const codeHash = createHash('sha256').update(Buffer.from(code.slice(2), 'hex')).digest('hex');
      reusable.set(name, { address, codeHash });
      break;
    }
  }
  return reusable;
}
