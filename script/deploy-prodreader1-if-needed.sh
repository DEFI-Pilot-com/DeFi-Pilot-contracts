#!/usr/bin/env bash
# SPDX-License-Identifier: BUSL-1.1

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

WATCHED_SOURCES=(
  "src/protocolReaders/ProdReader1.sol"
  "src/protocolReaders/aaveLibrary.sol"
  "src/protocolReaders/aerodromeLibrary.sol"
  "src/protocolReaders/aerodromeSwapLibrary.sol"
  "src/protocolReaders/compoundCometLibrary.sol"
  "src/protocolReaders/compoundRewardsLibrary.sol"
  "src/protocolReaders/lifiLibrary.sol"
  "src/protocolReaders/merklLibrary.sol"
  "src/protocolReaders/morphoEarnLibrary.sol"
  "src/protocolReaders/morphoMarketLibrary.sol"
  "src/protocolReaders/pancakeLibrary.sol"
  "src/protocolReaders/pancakeSwapLibrary.sol"
  "src/protocolReaders/uniswapSwapLibrary.sol"
  "src/protocolReaders/uniswapV2Pool.sol"
  "src/protocolReaders/uniswapV3PoolLibrary.sol"
  "src/protocolReaders/uniswapV4PoolLibrary.sol"
)

compute_bytecode_hash() {
  node - "${WATCHED_SOURCES[@]}" <<'NODE'
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

// The hash answers one question: would a fresh build produce different bytecode than the
// one already deployed? It is computed from sources and compiler settings only, never
// from out/. Artifacts there carry solc metadata recording settings.libraries, and
// `forge script --libraries` rewrites that on every deploy, so hashing out/ made each
// deploy trigger the next one.

const roots = process.argv.slice(2);
const CONFIG_FILE = 'foundry.toml';

// Settings that change emitted bytecode without changing a single source byte.
const CONFIG_KEYS = [
  'solc',
  'evm_version',
  'via_ir',
  'optimizer',
  'optimizer_runs',
  'bytecode_hash',
  'cbor_metadata',
];

const IMPORT_PATTERN = /^\s*import\s+(?:[^;"']*?\bfrom\s+)?["']([^"']+)["']/gm;

function fail(message) {
  process.stderr.write(`prodreader1 deploy: ${message}\n`);
  process.exit(1);
}

function readDefaultProfile() {
  const toml = fs.readFileSync(CONFIG_FILE, 'utf8');
  const section = toml.split(/^\[/m).find((part) => part.startsWith('profile.default]'));
  if (!section) {
    fail(`${CONFIG_FILE} has no [profile.default] section`);
  }
  return section;
}

function configValue(section, key) {
  const match = section.match(new RegExp(`^\\s*${key}\\s*=\\s*(.+)$`, 'm'));
  // An absent key is recorded as well, so that adding it later moves the hash.
  return match ? match[1].trim() : '<unset>';
}

function readRemappings(section) {
  const match = section.match(/^\s*remappings\s*=\s*\[([\s\S]*?)\]/m);
  if (!match) return [];

  return [...match[1].matchAll(/"([^"]+)"/g)]
    .map((entry) => entry[1])
    .map((entry) => {
      const separator = entry.indexOf('=');
      if (separator < 0) fail(`malformed remapping ${entry}`);
      return [entry.slice(0, separator), entry.slice(separator + 1)];
    })
    // Longest prefix wins, so "@openzeppelin/contracts/" beats "@openzeppelin/".
    .sort((a, b) => b[0].length - a[0].length);
}

// Comments go first so a commented-out import never enters the graph.
function stripComments(source) {
  return source.replace(/\/\*[\s\S]*?\*\//g, '').replace(/\/\/[^\n]*/g, '');
}

function resolveImport(spec, importer, remappings) {
  if (spec.startsWith('.')) {
    const resolved = path.normalize(path.join(path.dirname(importer), spec));
    return fs.existsSync(resolved) ? resolved : null;
  }

  for (const [prefix, target] of remappings) {
    if (!spec.startsWith(prefix)) continue;
    const resolved = path.normalize(target + spec.slice(prefix.length));
    if (fs.existsSync(resolved)) return resolved;
  }

  // Nested package: lib/v4-periphery imports "permit2/..." out of its own lib/ directory.
  let dir = path.dirname(importer);
  while (dir !== '.' && dir !== path.sep) {
    const resolved = path.join(dir, 'lib', spec);
    if (fs.existsSync(resolved)) return resolved;
    dir = path.dirname(dir);
  }

  const resolved = path.join('lib', spec);
  return fs.existsSync(resolved) ? resolved : null;
}

// Transitive import closure of the watched sources: interfaces and lib/ dependencies
// change the bytecode too, so the watched list is a set of roots, not the whole set.
function collectSources(remappings) {
  const seen = new Set();
  const queue = [...roots];

  while (queue.length > 0) {
    const file = queue.pop();
    if (seen.has(file)) continue;
    seen.add(file);

    if (!fs.existsSync(file)) {
      fail(`missing source ${file}`);
    }

    const source = stripComments(fs.readFileSync(file, 'utf8'));
    for (const match of source.matchAll(IMPORT_PATTERN)) {
      const resolved = resolveImport(match[1], file, remappings);
      // Never skip silently: an unhashed file is a blind spot in a mainnet deploy gate.
      if (!resolved) {
        fail(`cannot resolve import "${match[1]}" from ${file}`);
      }
      queue.push(resolved);
    }
  }

  return [...seen].sort();
}

const section = readDefaultProfile();
const remappings = readRemappings(section);

const parts = CONFIG_KEYS.map((key) => `${key}=${configValue(section, key)}`);
parts.push(`remappings=${remappings.map(([prefix, target]) => `${prefix}=${target}`).join(',')}`);

for (const file of collectSources(remappings)) {
  parts.push(`${file}:${crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex')}`);
}

process.stdout.write(`0x${crypto.createHash('sha256').update(parts.join('\n')).digest('hex')}`);
NODE
}

if [[ "${PRINT_HASH:-0}" == "1" ]]; then
  compute_bytecode_hash
  echo
else
  exec bash script/deploy-readers-if-needed.sh 1
fi
