#!/usr/bin/env node
// Every prerelease a repository pins (pr-gate's `pins` step, AR-D14): each dependency in every package.json (none
// under node_modules or common/temp) and Rush's common-versions.json whose version has a prerelease, one line each:
//
//   <file>\t<package>\t<spec>\t<prerelease id>
//
// The prerelease id is the first identifier after the `-` (`0.3.2-review.1` → `review`). `workspace:`, `file:`,
// `link:`, git and URL specs are not versions and are skipped; `npm:<name>@<version>` is read as its version.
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

/** The prerelease id of a version spec, or undefined when it pins no prerelease. */
function prereleaseId(spec) {
  let s = String(spec).trim();
  if (/^(workspace|file|link|git|git\+[a-z]+|https?|github):/.test(s) || s.includes('/') && !s.startsWith('npm:')) return undefined;
  if (s.startsWith('npm:')) s = s.slice(s.lastIndexOf('@') + 1);
  const m = /(?:^|[\s^~=<>v])(\d+)\.(\d+)\.(\d+)-([0-9A-Za-z-]+)/.exec(` ${s}`);
  return m ? m[4] : undefined;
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
  const id = prereleaseId(spec);
  if (id) lines.push([path.relative(root, file), name, spec, id].join('\t'));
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
if (lines.length) process.stdout.write(`${lines.join('\n')}\n`);
