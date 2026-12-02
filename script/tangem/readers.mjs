// SPDX-License-Identifier: BUSL-1.1

import { createHash, randomBytes } from 'node:crypto';
import { mkdir, open, readFile, readdir, rename, unlink, writeFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { multicallAddress, planBatches } from './batches.mjs';
import { availableNonce, checkBatchReceipt, confirmReaderSubmission, transactionHashPattern } from './reader-submission.mjs';
import { findReusableLibraries } from './reusable-libraries.mjs';
import { addressPattern, dataPattern, factoryAddress, quantityPattern } from './rpc.mjs';

export const registeredLibraries = {
  1: { MorphoEarnLibrary: 'morphoEarnLibrary', MorphoMarketLibrary: 'morphoMarketLibrary' },
  2: { EulerEarnLibrary: 'eulerEarnLibrary', EulerLendLibrary: 'eulerLendLibrary', CurveLibrary: 'curveLibrary' },
};

async function readIfExists(file) {
  return readFile(file, 'utf8').catch((error) => {
    if (error.code !== 'ENOENT') throw error;
  });
}

async function saveRecoveryFile(file, value) {
  await writeFile(`${file}.tmp`, JSON.stringify(value), { mode: 0o600, flush: true });
  await rename(`${file}.tmp`, file);
  const directory = await open(dirname(file), 'r');
  try {
    await directory.sync();
  } finally {
    await directory.close();
  }
}

function readerPlanId(chainId, deployer, readers) {
  return createHash('sha256').update(JSON.stringify([chainId.toString(), deployer, readers])).digest('hex');
}

export async function deployReaders({ rpc, deployer, chainId, network, hashes, runForge, signBatch, signal }) {
  const registryFile = 'public/v2/reader-addresses.json';
  const registry = JSON.parse(await readIfExists(registryFile) ?? '{}');
  const remaining = Object.entries(hashes).filter(([number, hash]) => hash !== '-' &&
    (process.env.FORCE === '1' || registry[network]?.chainId !== Number(chainId) ||
      registry[network]?.[`prodReader${number}BytecodeHash`] !== hash),
  );
  if (!remaining.length) {
    console.error(`Readers already up to date on ${network}.`);
    return;
  }

  const planPrefix = `.tangem-readers-${network}-`;
  const directory = join('deployments', planPrefix + readerPlanId(chainId, deployer, remaining));
  const planFile = join(directory, 'plan.json');
  const submissionFile = `deployments/.tangem-reader-submission-${chainId}-${deployer}.json`;
  const savedSubmission = await readIfExists(submissionFile);
  let submission = savedSubmission === undefined ? undefined : JSON.parse(savedSubmission);
  let confirmedAt;
  if (submission) {
    confirmedAt = await confirmReaderSubmission({ rpc, deployer, chainId, submission, signal, resume: true });
  }

  const savedDirectories = (await readdir('deployments', { withFileTypes: true }))
    .filter((entry) => entry.isDirectory() && entry.name.startsWith(planPrefix))
    .map((entry) => join('deployments', entry.name));
  for (const savedDirectory of savedDirectories) {
    const legacyFile = join(savedDirectory, 'submitted.txt');
    const hash = await readIfExists(legacyFile);
    if (hash === undefined) continue;
    if (!transactionHashPattern.test(hash)) throw new Error(`Invalid saved batch hash in ${legacyFile}`);
    const block = await checkBatchReceipt({ rpc, hash, signal });
    if (block && (!confirmedAt || BigInt(block) > BigInt(confirmedAt))) confirmedAt = block;
    await unlink(legacyFile);
  }

  const stateBlock = confirmedAt ?? 'latest';
  const planText = await readIfExists(planFile);
  let plan = planText && JSON.parse(planText);
  for (const savedDirectory of savedDirectories) {
    if (savedDirectory === directory) continue;
    const savedText = await readIfExists(join(savedDirectory, 'plan.json'));
    if (!savedText) continue;
    const saved = JSON.parse(savedText);
    const savedReaders = [1, 2].flatMap((number) => {
      const hash = saved.entries[`prodReader${number}BytecodeHash`];
      return hash ? [[String(number), hash]] : [];
    });
    if (savedDirectory !== join('deployments', planPrefix + readerPlanId(chainId, deployer, savedReaders)) ||
        !remaining.some(([number, hash]) => saved.entries[`prodReader${number}BytecodeHash`] === hash)) continue;
    for (const call of saved.calls) {
      if (await rpc('eth_getCode', [call.address, stateBlock]) !== '0x') {
        throw new Error(`Reader deployment already started on ${network}. Resume its original reader selection and source version using ${savedDirectory}/plan.json.`);
      }
    }
  }
  if (!plan) {
    await mkdir(directory, { recursive: true });
    plan = { calls: [], reports: {}, entries: {}, reused: {} };
    for (const [number, hash] of remaining) {
      const reader = `ProdReader${number}`;
      const env = {
        ...process.env,
        DEPLOYER_ADDRESS: deployer,
        DEPLOYMENT_OUTPUT_DIR: directory,
        DEPLOYMENT_SALT: `0x${randomBytes(32).toString('hex')}`,
        FOUNDRY_BROADCAST: resolve(directory, 'broadcast'),
      };
      const librariesFile = `prod-reader-${number}-libraries.txt`;
      console.error(`Preparing ${reader} and libraries on ${network}.`);
      await runForge(`Deploy${reader}Libraries`, env, []);
      const libraries = await readFile(join(directory, librariesFile), 'utf8');
      const list = /^LIBRARIES=(.+)$/m.exec(libraries)?.[1];
      if (!list) throw new Error(`Missing ${reader} library links`);
      const links = list.split(',');
      const reusable = await findReusableLibraries({ rpc, chainId, reader, links });
      const finalLinks = links.map((link) => {
        const name = link.split(':').at(-2);
        const library = reusable.get(name);
        if (!library) return link;
        plan.reused[library.address] = library.codeHash;
        return link.slice(0, link.lastIndexOf(':') + 1) + library.address;
      });
      if (reusable.size) console.error(`Reusing ${reusable.size} verified ${reader} libraries on ${network}.`);
      await runForge(`Deploy${reader}`, env, finalLinks.flatMap((link) => ['--libraries', link]));

      const namesAndAddresses = new Map(links.map((link) => link.split(':').slice(-2)));
      const readerReport = (await readdir(directory)).find((file) => file.endsWith(`-prod-reader-${number}.txt`));
      if (!readerReport) throw new Error(`Missing ${reader} report`);
      const report = await readFile(join(directory, readerReport), 'utf8');
      const readerAddress = new RegExp(`^${reader}: (0x[0-9a-fA-F]{40})$`, 'm').exec(report)?.[1];
      namesAndAddresses.set(reader, readerAddress);

      for (const name of [`Deploy${reader}Libraries`, `Deploy${reader}`]) {
        const dryRun = JSON.parse(await readFile(join(directory, 'broadcast', `${name}.s.sol`, chainId.toString(), 'dry-run', 'run-latest.json'), 'utf8'));
        if (name === `Deploy${reader}`) {
          const linkAddress = (link) => link.split(':').slice(-2).join(':').toLowerCase();
          const simulatedLinks = new Set(dryRun.libraries?.map(linkAddress));
          if (simulatedLinks.size !== finalLinks.length || !finalLinks.every((link) => simulatedLinks.has(linkAddress(link)))) {
            throw new Error(`Forge linked unexpected libraries for ${reader}`);
          }
        }
        for (const entry of dryRun.transactions) {
          const transaction = entry.transaction;
          const data = transaction.input ?? transaction.data;
          const address = namesAndAddresses.get(entry.contractName);
          if (entry.transactionType !== 'CREATE2' || transaction.to?.toLowerCase() !== factoryAddress ||
              transaction.from?.toLowerCase() !== deployer || BigInt(transaction.value ?? '0x0') !== 0n ||
              !dataPattern.test(data) || data.length <= 66 || !addressPattern.test(address) ||
              address.toLowerCase() !== entry.contractAddress?.toLowerCase() || !quantityPattern.test(transaction.gas)) {
            throw new Error(`Unexpected ${name} transaction for ${entry.contractName}`);
          }
          namesAndAddresses.delete(entry.contractName);
          if (reusable.has(entry.contractName)) continue;
          plan.calls.push({ name: entry.contractName, address, data, estimatedGas: Math.ceil(Number(BigInt(transaction.gas)) / 1.30) });
        }
      }
      if (namesAndAddresses.size) throw new Error(`Incomplete ${reader} deployment plan`);
      plan.reports[librariesFile] = libraries.replace(list, finalLinks.join(','));
      plan.reports[readerReport] = report;
      plan.entries[`prodReader${number}`] = readerAddress;
      plan.entries[`prodReader${number}BytecodeHash`] = hash;
      for (const [name, field] of Object.entries(registeredLibraries[number])) {
        const library = reusable.get(name) ?? plan.calls.find((call) => call.name === name);
        if (!library) throw new Error(`Missing ${name} in ${reader} deployment plan`);
        plan.entries[field] = library.address;
      }
    }
    await saveRecoveryFile(planFile, plan);
  }
  console.error(`Deployment plan: ${planFile}`);

  for (const [address, hash] of Object.entries(plan.reused ?? {})) {
    const code = await rpc('eth_getCode', [address, stateBlock]);
    if (!dataPattern.test(code) || createHash('sha256').update(Buffer.from(code.slice(2), 'hex')).digest('hex') !== hash) {
      throw new Error(`A reused reader library changed at ${address} on ${network}`);
    }
  }

  const pending = [];
  for (const call of plan.calls) {
    const code = await rpc('eth_getCode', [call.address, stateBlock]);
    if (!dataPattern.test(code)) throw new Error(`Invalid RPC code response for ${call.address} on ${network}`);
    if (code === '0x') pending.push(call);
  }
  const readerLibraries = new Map();
  for (const call of pending) {
    const readerNumber = /^ProdReader([12])$/.exec(call.name)?.[1];
    if (!readerNumber) continue;
    const report = plan.reports[`prod-reader-${readerNumber}-libraries.txt`];
    const links = /^LIBRARIES=(.+)$/m.exec(report)?.[1];
    if (!links) throw new Error(`Missing library links in the saved plan for ${call.name}`);
    const addresses = links.split(',').map((link) => link.split(':').at(-1).toLowerCase());
    if (!addresses.every((address) => addressPattern.test(address))) {
      throw new Error(`Invalid library links in the saved plan for ${call.name}`);
    }
    readerLibraries.set(call.name, new Set(addresses));
  }
  const batches = await planBatches(rpc, deployer, chainId, pending, readerLibraries);
  console.error(`${network}: ${pending.length} contracts in ${batches.length} Tangem transactions.`);
  for (const [index, batch] of batches.entries()) {
    const label = `${network} ${index + 1}/${batches.length}`;
    const contracts = batch.calls.map((call) => call.name).join(', ');
    console.error(`Batch ${label} (gas limit ${batch.gas}, ${(batch.data.length - 2) / 2} bytes): ${contracts}`);
    const nonceOptions = { minimumNonce: submission ? BigInt(submission.nonce) + 1n : 0n, signal };
    const nonce = await availableNonce(rpc, deployer, chainId, nonceOptions);
    const transaction = {
      from: deployer, to: multicallAddress, data: batch.data.toLowerCase(), value: '0x0', nonce,
      chainId: `0x${chainId.toString(16)}`, gas: `0x${batch.gas.toString(16)}`,
    };
    const [estimate, suggestedGasPrice] = await Promise.all([
      rpc('eth_estimateGas', [transaction]),
      rpc('eth_gasPrice').catch(() => undefined),
    ]);
    if (!quantityPattern.test(estimate) || BigInt(estimate) > BigInt(batch.gas)) {
      throw new Error(`Gas estimate changed for batch ${label}. Retry to recalculate the deployment plan.`);
    }
    const gasPrice = quantityPattern.test(suggestedGasPrice) && BigInt(suggestedGasPrice) > 0n ? suggestedGasPrice : undefined;
    const { hash, raw, gas } = await signBatch({ ...transaction, gasPrice }, {
      label, description: `Deploy ${batch.calls.length} reader contracts`,
    });
    if (BigInt(gas) < BigInt(transaction.gas)) {
      const signedEstimate = await rpc('eth_estimateGas', [{ ...transaction, gas }]).catch((error) => {
        throw new Error(`Could not verify Tangem gas limit ${BigInt(gas)} for batch ${label} (prepared ${batch.gas}): ${error.message}. The script did not broadcast the batch.`);
      });
      if (!quantityPattern.test(signedEstimate) || BigInt(signedEstimate) === 0n || BigInt(signedEstimate) > BigInt(gas)) {
        throw new Error(`Tangem gas limit ${BigInt(gas)} is below the RPC estimate for batch ${label}. The script did not broadcast the batch.`);
      }
      console.error(`Tangem gas limit ${BigInt(gas)} passes the RPC estimate for batch ${label} (prepared maximum ${batch.gas}).`);
    }
    if (await availableNonce(rpc, deployer, chainId, nonceOptions) !== nonce) {
      throw new Error(`Deployer nonce changed after signing batch ${label}. Nothing was sent.`);
    }
    signal.throwIfAborted();
    submission = { hash, raw, nonce, addresses: batch.calls.map((call) => call.address) };
    await saveRecoveryFile(submissionFile, submission);
    if (!await confirmReaderSubmission({ rpc, deployer, chainId, submission, signal })) {
      throw new Error(`Reader batch ${hash} reverted. Restart the deployment to retry it.`);
    }
  }

  registry[network] = { ...registry[network], chainId: Number(chainId), ...plan.entries };
  for (const [file, content] of Object.entries(plan.reports)) {
    const temporaryFile = join(directory, `${file}.confirmed`);
    await writeFile(temporaryFile, content);
    await rename(temporaryFile, join('deployments', file));
  }
  await mkdir('public/v2', { recursive: true });
  await writeFile(join(directory, 'reader-addresses.json'), `${JSON.stringify(registry, null, 2)}\n`);
  await rename(join(directory, 'reader-addresses.json'), registryFile);
  await rename(planFile, join(directory, 'completed.json'));
  if (submission?.addresses.every((address) => plan.calls.some((call) => call.address === address))) {
    await unlink(submissionFile);
  }
  console.error(`Reader deployment complete on ${network}.`);
}
