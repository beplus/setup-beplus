#!/usr/bin/env node
// Every prerelease a repository pins (pr-gate's `pins` step, AR-D14): each dependency in every package.json (none
// under node_modules or common/temp), in Rush's common-versions.json and in pnpm-config.json's globalOverrides whose
// version has a prerelease, one line each:
//
//   <file>\t<package>\t<spec>\t<prerelease id>
//
// The prerelease id is the first identifier after the `-` (`0.3.2-review.1` → `review`); a range that names several
// versions (`0.1.0-next.0 || 0.3.2-review.1`) gets a line for each id. A dist-tag (`review`) is its own id: an effort
// publishes under the dist-tag of its slug. `workspace:`, `file:`, `link:`, git and URL specs are not versions and are
// skipped; `npm:<name>@<version>` is read as its version. Not read: .pnpmfile.cjs, which is code, and the lockfile.
//
//   node prerelease-pins.mjs [root]
import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(process.argv[2] ?? '.');
const SKIP = new Set(['node_modules', '.git', 'temp']);
const FIELDS = ['dependencies', 'devDependencies', 'peerDependencies', 'optionalDependencies'];

const readJsonc = (file) => {
  const keepStrings = (match) => (match[0] === '"' ? match : '');
  try {
    const text = fs
      .readFileSync(file, 'utf8')
      .replace(/"(?:[^"\\]|\\.)*"|\/\/[^\n]*|\/\*[\s\S]*?\*\//g, keepStrings)
      .replace(/"(?:[^"\\]|\\.)*"|,(?=\s*[}\]])/g, keepStrings);
    return JSON.parse(text);
  } catch {
    return undefined;
  }
};

/** Dist-tags no effort has: project-prerelease refuses them as a slug. */
const NOT_AN_EFFORT = new Set(['latest', 'dev', 'stage', 'prod', 'next', 'catch-up', 'alpha', 'beta', 'rc', 'canary']);

/** The prerelease ids of a version spec: none when it pins no prerelease. */
function prereleaseIds(spec) {
  let s = String(spec).trim();
  if (/^(workspace|file|link|git|git\+[a-z]+|https?|github):/.test(s) || s.includes('/') && !s.startsWith('npm:')) return [];
  if (s.startsWith('npm:')) s = s.slice(s.lastIndexOf('@') + 1);
  // A slug, as project-prerelease takes one: `x`, `1` and `v2` are ranges.
  if (/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/.test(s) && /[a-z]/.test(s) && s !== 'x' && !/^v\d/.test(s)) {
    return NOT_AN_EFFORT.has(s) ? [] : [s];
  }
  return [...new Set([...` ${s}`.matchAll(/[\s^~=<>v|]\d+\.\d+\.\d+-([0-9A-Za-z-]+)/g)].map((m) => m[1]))];
}

function* packageJsons(dir) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.isDirectory()) {
      if (SKIP.has(entry.name) && (entry.name !== 'temp' || path.basename(dir) === 'common')) continue;
      yield* packageJsons(path.join(dir, entry.name));
    } else if (entry.name === 'package.json') {
      yield path.join(dir, entry.name);
    }
  }
}

const lines = [];
const add = (file, name, spec) => {
  for (const id of prereleaseIds(spec)) lines.push([path.relative(root, file), name, spec, id].join('\t'));
};
for (const file of packageJsons(root)) {
  const pkg = readJsonc(file);
  if (!pkg) continue;
  for (const field of FIELDS) for (const [name, spec] of Object.entries(pkg[field] ?? {})) add(file, name, spec);
}
const common = path.join(root, 'common/config/rush/common-versions.json');
if (fs.existsSync(common)) {
  const versions = readJsonc(common) ?? {};
  for (const field of ['preferredVersions', 'allowedAlternativeVersions']) {
    for (const [name, value] of Object.entries(versions[field] ?? {})) for (const spec of [value].flat()) add(common, name, spec);
  }
}
const pnpm = path.join(root, 'common/config/rush/pnpm-config.json');
if (fs.existsSync(pnpm)) {
  for (const [name, spec] of Object.entries(readJsonc(pnpm)?.globalOverrides ?? {})) add(pnpm, name, spec);
}
if (lines.length) process.stdout.write(`${lines.join('\n')}\n`);
