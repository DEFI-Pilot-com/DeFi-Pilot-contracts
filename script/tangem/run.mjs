// SPDX-License-Identifier: BUSL-1.1

import { spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { closeSync, openSync, writeSync } from 'node:fs';
import { mkdir, mkdtemp, readdir, readFile, rename, rmdir, writeFile, unlink } from 'node:fs/promises';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { SignClient } from '@walletconnect/sign-client';
import qrcode from 'qrcode-terminal';
import { addressPattern, dataPattern, factoryAddress, factoryCode, quantityPattern, startSigningRpc, upstreamRpc } from './rpc.mjs';
import { deployReaders, registeredLibraries } from './readers.mjs';
import { validateSignedBatch } from './signed-batch.mjs';

const [chainArgument, mode, ...args] = process.argv.slice(2);
const deployer = process.env.DEPLOYER_ADDRESS?.toLowerCase();
const projectId = process.env.WALLETCONNECT_PROJECT_ID;
const rpcUrl = process.env.TANGEM_UPSTREAM_RPC || process.env.RPC_URL;
const lock = 'deployments/.tangem-lock';
const registryFile = 'public/v2/reader-addresses.json';
const interrupted = new AbortController();
let client;
let session;
let bridge;
let lockHeld = false;
let outputDirectory;
let child;
let terminal;

for (const signal of ['SIGINT', 'SIGTERM']) {
  process.once(signal, () => {
    child?.kill(signal);
    interrupted.abort(new Error(`Tangem command interrupted by ${signal}`));
  });
}

function writeSigningPrompt(message) {
  if (terminal !== undefined) writeSync(terminal, message);
  else if (!process.stderr.isTTY && process.stdout.isTTY) process.stdout.write(message);
  else process.stderr.write(message);
}

async function connect(chainId, method = 'eth_sendTransaction', metadata = {}) {
  if (session) return;
  if (terminal === undefined && !process.stderr.isTTY && !process.stdout.isTTY) {
    throw new Error('Run this command in a terminal to scan the WalletConnect QR');
  }

  const storage = new Map();
  client = await SignClient.init({
    projectId,
    customStoragePrefix: randomBytes(16).toString('hex'),
    metadata: {
      name: 'Protector V2 Deploy',
      description: 'Local transaction signing for Protector V2',
      url: 'http://localhost',
      icons: [],
      ...metadata,
    },
    storage: {
      async getKeys() { return Array.from(storage.keys()); },
      async getEntries() { return Array.from(storage.entries()); },
      async getItem(key) { return storage.get(key); },
      async setItem(key, value) { storage.set(key, value); },
      async removeItem(key) { storage.delete(key); },
    },
    logger: 'silent',
    telemetryEnabled: false,
  });

  const { uri, approval } = await client.connect({
    optionalNamespaces: {
      eip155: { chains: [chainId], methods: [method], events: [] },
    },
  });
  if (!uri) throw new Error('WalletConnect did not provide a pairing QR');
  const target = metadata.name ? `${metadata.name} (${deployer})` : `${deployer} on ${chainId}`;
  qrcode.generate(uri, { small: true }, (qr) => writeSigningPrompt(`Scan this QR in Tangem for ${target}\n${qr}`));
  session = await approval();
  const requiredAccount = `${chainId}:${deployer}`;
  const permitted = Object.values(session.namespaces).some(({ accounts, methods }) =>
    methods.includes(method) && accounts.some((account) => account.toLowerCase() === requiredAccount),
  );
  if (!permitted) throw new Error(`Tangem did not approve ${method} for ${deployer} on ${chainId}`);
}

async function disconnectWallet() {
  const currentClient = client;
  const currentSession = session;
  client = undefined;
  session = undefined;
  if (!currentClient) return;
  await Promise.race([
    (async () => {
      try {
        if (currentSession) {
          await currentClient.disconnect({ topic: currentSession.topic, reason: { code: 6000, message: 'Signing command closed' } });
        }
      } finally {
        await currentClient.core.relayer.transportClose();
      }
    })().catch(() => {}),
    delay(2_000),
  ]);
}

async function runChild(command, arguments_, env = process.env) {
  interrupted.signal.throwIfAborted();
  child = spawn(command, arguments_, {
    env: { ...env, PRIVATE_KEY: '' },
    stdio: ['inherit', 'inherit', command === 'forge' ? 'pipe' : 'inherit'],
  });
  child.stderr?.pipe(process.stderr, { end: false });
  try {
    const [code, signal] = await once(child, 'close');
    if (code !== 0) throw new Error(`${command} exited with ${signal || code}`);
  } finally {
    child = undefined;
  }
}

async function run() {
  if (!/^\d+$/.test(chainArgument) || !['deploy', 'deploy-readers', 'send', 'connect'].includes(mode)) {
    throw new Error('Usage: run.mjs CHAIN_ID deploy SCRIPT [READER_SCRIPT NETWORK BYTECODE_HASH] | deploy-readers NETWORK HASH1 HASH2 | send TO DATA [HEX_VALUE] | connect');
  }
  if (!addressPattern.test(deployer) || /^0x0{40}$/.test(deployer)) throw new Error('Set DEPLOYER_ADDRESS to your Tangem address');
  if (!/^[0-9a-f]{32}$/i.test(projectId)) throw new Error('Set WALLETCONNECT_PROJECT_ID from the WalletConnect Dashboard');
  if (!rpcUrl) throw new Error('Set RPC_URL to the RPC of the selected network');

  const [first, second, third, fourth] = args;
  const batchDeployment = mode === 'deploy-readers';
  if (batchDeployment && (args.length !== 3 || !/^[a-z]+$/.test(first) ||
      ![second, third].every((hash) => hash === '-' || /^0x[0-9a-f]{64}$/.test(hash)) || (second === '-' && third === '-'))) {
    throw new Error('Pass a network key and both reader hashes. Use - to omit a reader.');
  }
  const readerNumber = /^script\/deploy\/DeployProdReader([12])\.s\.sol:DeployProdReader\1$/.exec(second)?.[1];
  if (mode === 'deploy' && (!/^script\/deploy\/\w+\.s\.sol:\w+$/.test(first) ||
      (args.length !== 1 && (args.length !== 4 || !readerNumber || !/^[a-z]+$/.test(third) || !/^0x[0-9a-f]{64}$/i.test(fourth))))) {
    throw new Error('Pass a deployment script or both reader scripts, the network key and the bytecode hash');
  }
  if (mode === 'send' && (args.length < 2 || args.length > 3 || !addressPattern.test(first) || !dataPattern.test(second) ||
      (third != null && !quantityPattern.test(third)))) {
    throw new Error('Pass destination, hex calldata and optional hex value in wei');
  }

  const rpc = upstreamRpc(rpcUrl);
  const chainId = BigInt(await rpc('eth_chainId'));
  if (chainId === 0n || (BigInt(chainArgument) !== 0n && chainId !== BigInt(chainArgument))) {
    throw new Error(`RPC chain ID ${chainId} does not match ${chainArgument}`);
  }
  const walletChain = `eip155:${chainId}`;
  interrupted.signal.throwIfAborted();
  if (mode === 'connect') {
    await Promise.race([
      connect(walletChain),
      once(interrupted.signal, 'abort').then(() => { throw interrupted.signal.reason; }),
    ]);
    console.error(`Tangem connected for ${deployer} on ${walletChain}`);
    return;
  }
  await mkdir('deployments', { recursive: true });
  try {
    await mkdir(lock);
  } catch (error) {
    if (error.code === 'EEXIST') throw new Error(`Another signing command holds ${lock}. Check ${lock}/pid`);
    throw error;
  }
  lockHeld = true;
  await writeFile(join(lock, 'pid'), `${process.pid}\n`);

  let registry;
  if (readerNumber) {
    const registryContents = await readFile(registryFile, 'utf8').catch((error) => {
      if (error.code === 'ENOENT') return '{}';
      throw error;
    });
    registry = JSON.parse(registryContents);
    if (!registry || typeof registry !== 'object' || Array.isArray(registry)) throw new Error('Invalid reader address registry');
    const existing = registry[third];
    if (process.env.FORCE !== '1' && existing?.chainId === Number(chainId) &&
        existing[`prodReader${readerNumber}BytecodeHash`] === fourth) {
      console.error(`ProdReader${readerNumber} on ${third} is already up to date`);
      return;
    }
  }
  if ((mode === 'deploy' || batchDeployment) && (await rpc('eth_getCode', [factoryAddress, 'latest'])).toLowerCase() !== factoryCode) {
    throw new Error(`Unexpected CREATE2 factory code on ${walletChain}`);
  }

  let deploymentStage = first.split(':').at(-1);
  let deploymentTransactionCount = 0;
  bridge = await startSigningRpc({
    rpc, deployer, chainId, deploying: mode === 'deploy', readOnly: batchDeployment,
    async sendToWallet(transaction) {
      interrupted.signal.throwIfAborted();
      await connect(walletChain);
      interrupted.signal.throwIfAborted();
      const destination = mode === 'deploy'
        ? `${deploymentStage} transaction ${++deploymentTransactionCount}`
        : transaction.to;
      console.error(`Confirm ${destination} in Tangem on ${walletChain} (nonce ${BigInt(transaction.nonce)})`);
      return client.request({
        topic: session.topic,
        chainId: walletChain,
        request: { method: 'eth_sendTransaction', params: [transaction] },
        expiry: 300,
      });
    },
  });

  if (batchDeployment) {
    await deployReaders({
      rpc, deployer, chainId, network: first, hashes: { 1: second, 2: third }, signal: interrupted.signal,
      runForge: (name, env, libraryOptions) => runChild('forge', [
        'script', `script/deploy/${name}.s.sol:${name}`, '--rpc-url', bridge.url, '--sender', deployer,
        '--create2-deployer', factoryAddress, '--always-use-create-2-factory', '--gas-estimate-multiplier', '130', ...libraryOptions,
      ], env),
      async signBatch(transaction, batch) {
        interrupted.signal.throwIfAborted();
        try {
          if (!process.stderr.isTTY && !process.stdout.isTTY) terminal ??= openSync('/dev/tty', 'w');
        } catch {
          throw new Error('Run git commit or the reader deployment command in a terminal to scan the Tangem QR.');
        }
        const method = 'eth_signTransaction';
        const waiting = new AbortController();
        let raw;
        try {
          raw = await Promise.race([
            (async () => {
              await connect(walletChain, method, { name: `Protector V2 · ${batch.label}`, description: batch.description });
              interrupted.signal.throwIfAborted();
              writeSigningPrompt(`Sign ${batch.label} in Tangem (nonce ${BigInt(transaction.nonce)}).\n`);
              return client.request({
                topic: session.topic, chainId: walletChain,
                request: { method, params: [transaction] }, expiry: 300,
              });
            })(),
            once(interrupted.signal, 'abort', { signal: waiting.signal }).then(() => { throw interrupted.signal.reason; }),
          ]);
        } finally {
          waiting.abort();
          await disconnectWallet();
        }
        interrupted.signal.throwIfAborted();
        return validateSignedBatch(raw, transaction);
      },
    });
    return;
  }

  if (mode === 'send') {
    await runChild('cast', [
      'send', first, second, '--value', BigInt(third || '0x0').toString(), '--from', deployer, '--unlocked', '--async', '--rpc-url', bridge.url,
    ]);
    return;
  }

  outputDirectory = await mkdtemp('deployments/.tangem-');
  const deployEnvironment = {
    ...process.env,
    DEPLOYER_ADDRESS: deployer,
    DEPLOYMENT_OUTPUT_DIR: outputDirectory,
    DEPLOYMENT_SALT: `0x${randomBytes(32).toString('hex')}`,
  };
  const forgeOptions = [
    '--rpc-url', bridge.url, '--sender', deployer, '--broadcast', '--unlocked', '--slow',
    '--create2-deployer', factoryAddress, '--always-use-create-2-factory',
  ];
  await runChild('forge', ['script', first, ...forgeOptions], deployEnvironment);
  let updatedRegistry;
  if (second) {
    const libraryFile = `prod-reader-${readerNumber}-libraries.txt`;
    const libraryOutput = await readFile(join(outputDirectory, libraryFile), 'utf8');
    const libraryList = /^LIBRARIES=(.+)$/m.exec(libraryOutput)?.[1];
    if (!libraryList) throw new Error('Confirmed library deployment did not write linking addresses');
    const libraryEntries = libraryList.split(',');
    const libraryOptions = libraryEntries.flatMap((library) => ['--libraries', library]);
    deploymentStage = second.split(':').at(-1);
    console.error(`Libraries confirmed on ${walletChain}. Preparing ${deploymentStage}.`);
    await runChild('forge', ['script', second, ...forgeOptions, ...libraryOptions], deployEnvironment);

    const readerReport = (await readdir(outputDirectory)).find((file) => file.endsWith(`-prod-reader-${readerNumber}.txt`));
    if (!readerReport) throw new Error('Confirmed deployment did not write the reader report');
    const readerOutput = await readFile(join(outputDirectory, readerReport), 'utf8');
    const readerAddress = new RegExp(`^ProdReader${readerNumber}: (0x[0-9a-fA-F]{40})$`, 'm').exec(readerOutput)?.[1];
    if (!readerAddress) throw new Error('Confirmed deployment did not write the reader address');
    const entries = {
      chainId: Number(chainId),
      [`prodReader${readerNumber}`]: readerAddress,
      [`prodReader${readerNumber}BytecodeHash`]: fourth,
    };
    for (const [contract, field] of Object.entries(registeredLibraries[readerNumber])) {
      const library = libraryEntries.find((entry) => entry.split(':').at(-2) === contract);
      const address = library?.split(':').at(-1);
      if (!addressPattern.test(address)) throw new Error(`Missing confirmed address for ${contract}`);
      entries[field] = address;
    }
    registry[third] = { ...registry[third], ...entries };
    updatedRegistry = `${JSON.stringify(registry, null, 2)}\n`;
  }

  const files = await readdir(outputDirectory);
  if (files.length !== (second ? 2 : 1)) throw new Error('Deployment did not produce the expected result files');
  interrupted.signal.throwIfAborted();
  if (updatedRegistry) {
    await mkdir('public/v2', { recursive: true });
    await writeFile(join(outputDirectory, 'reader-addresses.json'), updatedRegistry);
  }
  for (const file of files) await rename(join(outputDirectory, file), join('deployments', file));
  if (updatedRegistry) await rename(join(outputDirectory, 'reader-addresses.json'), registryFile);
  await rmdir(outputDirectory);
  outputDirectory = undefined;
  console.error(`Deployment complete on ${walletChain}. Confirmed ${deploymentTransactionCount} transactions.`);
}

let exitCode = 0;
try {
  await run();
} catch (error) {
  console.error(`Tangem: ${error.message}`);
  if (outputDirectory) console.error(`Deployment outputs retained at ${outputDirectory}. Check Tangem history and broadcast receipts before retrying.`);
  exitCode = 1;
} finally {
  bridge?.close();
  await disconnectWallet();
  if (terminal !== undefined) closeSync(terminal);
  if (lockHeld) {
    await unlink(join(lock, 'pid')).catch(() => {});
    await rmdir(lock);
  }
}
await new Promise((flush) => process.stderr.write('', flush));
process.exit(exitCode);
