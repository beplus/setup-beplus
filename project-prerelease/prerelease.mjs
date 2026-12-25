#!/usr/bin/env node
// A project branch's prerelease versions (plan "Agents review agents", AR-D14): every package the change files
// release gets `x.y.z-<slug>.<n>`, x.y.z the version they would release (R1-D9), written into its package.json in this checkout only. Nothing is committed, and
// `rush version --bump` never runs, so the change files stay for the real release on dev.
//
//   node prerelease.mjs --slug <slug> [--userconfig <npmrc>] [--dry-run]
//
// In the target shape (one lockstep policy: ../version/version.mjs) that is version.mjs's plan: every package, at its
// `to`, so a project with a contract change previews 0.5.0-<slug>.1. Only `none` files, no prerelease. What follows is
// for a repository not in that shape yet.
//
// Which packages: Rush's own rule for a release, read from common/changes. A lock-step policy moves when any of its
// projects has a change file (all its projects, one version); any other project when it has a patch, minor or major
// change. Only projects Rush publishes (`shouldPublish`, or a version policy), never a private one.
//
// The version: x.y.z+1 from the package's own version (a lock-step policy's from the policy). A version that is a
// prerelease already (0.1.0-next.3) keeps its x.y.z: its real release is that x.y.z. Then `-<slug>.<n>`: n is one
// past the highest `-<slug>.<n>` of that x.y.z any of these packages has in the registry (`npm view … versions`), so
// every push to the project's branch publishes a new one, and a lock-step policy's packages share it. 0 the first time.
//
// It prints one JSON object: { slug, n, packages: [{ name, folder, version }] }.
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { plan as planVersion } from '../version/version.mjs';

const args = process.argv.slice(2);
const flag = (name) => {
  const i = args.indexOf(`--${name}`);
  return i >= 0 ? args[i + 1] : undefined;
};
const dryRun = args.includes('--dry-run');
const slug = flag('slug') ?? '';
const userconfig = flag('userconfig');

/**
 * Words a project's slug may not be: npm's and this pipeline's own dist-tags, and the prerelease lines a library may
 * release from dev. pr-gate/prerelease-pins.mjs and library-publish.yml's promotion hold the same list.
 */
const RESERVED = ['latest', 'dev', 'stage', 'prod', 'next', 'catch-up', 'alpha', 'beta', 'rc', 'canary'];

function fail(message) {
  console.error(`::error title=Project prerelease::${message}`);
  process.exit(1);
}

// A slug is a dist-tag and a prerelease identifier: lower-case letters, digits and dashes, a letter in it (npm refuses
// a dist-tag that reads as a version range, `1` or `v2`), at most 40.
if (!/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/.test(slug) || slug.length > 40 || !/[a-z]/.test(slug) || /^v\d/.test(slug)) {
  fail(`"${slug}" is not a project's slug: lower-case letters, digits and dashes, with a letter, at most 40 (effort/<slug>).`);
}
if (RESERVED.includes(slug)) fail(`"${slug}" is a dist-tag or a prerelease line of the libraries' own: name the project otherwise.`);

const readJsonc = (file) => {
  const keepStrings = (match) => (match[0] === '"' ? match : '');
  const text = fs
    .readFileSync(file, 'utf8')
    .replace(/"(?:[^"\\]|\\.)*"|\/\/[^\n]*|\/\*[\s\S]*?\*\//g, keepStrings)
    .replace(/"(?:[^"\\]|\\.)*"|,(?=\s*[}\]])/g, keepStrings);
  return JSON.parse(text);
};

if (!fs.existsSync('rush.json')) fail('There is no rush.json here: run it in the repository root.');
const rush = readJsonc('rush.json');
let planned;
try {
  planned = planVersion();
} catch (error) {
  fail(error.message);
}
const policiesFile = 'common/config/rush/version-policies.json';
const policies = fs.existsSync(policiesFile) ? readJsonc(policiesFile) : [];
const policyOf = (name) => policies.find((p) => p.policyName === name);

// Every change, by package.
const changes = [];
const changesDir = 'common/changes';
if (fs.existsSync(changesDir)) {
  for (const entry of fs.readdirSync(changesDir, { recursive: true })) {
    const file = path.join(changesDir, String(entry));
    if (!file.endsWith('.json') || !fs.statSync(file).isFile()) continue;
    for (const change of JSON.parse(fs.readFileSync(file, 'utf8')).changes ?? []) {
      if (change?.packageName) changes.push({ packageName: change.packageName, type: change.type ?? 'none' });
    }
  }
}
const anyChange = new Set(changes.map((c) => c.packageName));
const bumping = new Set(changes.filter((c) => ['patch', 'minor', 'major'].includes(c.type)).map((c) => c.packageName));

const projects = rush.projects
  .filter((p) => p.shouldPublish || p.versionPolicyName)
  .map((p) => {
    const file = path.join(p.projectFolder, 'package.json');
    return { ...p, file, pkg: JSON.parse(fs.readFileSync(file, 'utf8')) };
  })
  .filter((p) => !p.pkg.private);

const lockStepMoves = new Set(
  policies
    .filter((policy) => policy.definitionName === 'lockStepVersion')
    .filter((policy) => projects.some((p) => p.versionPolicyName === policy.policyName && anyChange.has(p.packageName)))
    .map((policy) => policy.policyName)
);

const targets = projects.filter((p) => {
  if (planned.shape === 'target') return planned.type !== 'none';
  const policy = policyOf(p.versionPolicyName);
  if (policy?.definitionName === 'lockStepVersion') return lockStepMoves.has(policy.policyName);
  return bumping.has(p.packageName);
});

const semver = /^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$/;
function baseOf(version, where) {
  const m = semver.exec(String(version));
  if (!m) fail(`${where}'s version "${version}" is not x.y.z.`);
  const [, x, y, z, pre] = m;
  return pre ? `${x}.${y}.${z}` : `${x}.${y}.${Number(z) + 1}`;
}

for (const t of targets) {
  const policy = policyOf(t.versionPolicyName);
  if (planned.shape === 'target') {
    t.base = planned.to;
    continue;
  }
  t.base = policy?.definitionName === 'lockStepVersion' && policy.version ? baseOf(policy.version, `the policy ${policy.policyName}`) : baseOf(t.pkg.version, t.packageName);
}

/** The versions the registry has of a package: none when it has never been published. */
function versionsOf(name) {
  let out;
  try {
    out = execFileSync('npm', ['view', name, 'versions', '--json', ...(userconfig ? ['--userconfig', userconfig] : [])], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  } catch (error) {
    const said = `${error.stdout ?? ''}${error.stderr ?? ''}`;
    if (/E404|404 Not Found|is not in this registry/.test(said)) return [];
    fail(`Cannot tell which versions of ${name} are published: ${said.trim().slice(0, 300)}`);
  }
  const parsed = out.trim() ? JSON.parse(out) : [];
  return Array.isArray(parsed) ? parsed : [parsed];
}

const escape = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
let highest = -1;
for (const t of targets) {
  const mine = new RegExp(`^${escape(t.base)}-${escape(slug)}\\.(\\d+)$`);
  for (const v of versionsOf(t.packageName)) {
    const m = mine.exec(v);
    if (m) highest = Math.max(highest, Number(m[1]));
  }
}
const n = highest + 1;

const packages = targets.map((t) => ({ name: t.packageName, folder: t.projectFolder, version: `${t.base}-${slug}.${n}` }));
if (!dryRun) {
  for (const t of targets) {
    t.pkg.version = `${t.base}-${slug}.${n}`;
    fs.writeFileSync(t.file, `${JSON.stringify(t.pkg, null, 2)}\n`);
  }
  // A lock-step policy's own version follows its projects', in this checkout only.
  if (lockStepMoves.size || planned.shape === 'target') {
    for (const policy of policies) {
      if (planned.shape !== 'target' && !lockStepMoves.has(policy.policyName)) continue;
      const member = targets.find((t) => t.versionPolicyName === policy.policyName);
      if (member) policy.version = member.pkg.version;
    }
    fs.writeFileSync(policiesFile, `${JSON.stringify(policies, null, 2)}\n`);
  }
}
process.stdout.write(`${JSON.stringify({ slug, n, packages })}\n`);
