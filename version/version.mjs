#!/usr/bin/env node
// A repository's next version, from its change files (R1 of the beplus Ecosystem, R1-D1 to R1-D5, R1-D20).
//
//   node version.mjs --mode plan|apply [--force patch|minor|major]        (in the repository's root)
//
// The target shape: one lockstep version policy that every published project names, with no `nextBump` and no
// `mainProject` in the committed file. There, the release's type is the highest type among the change files:
//
//   none    nothing that ships changed: no release; the files wait for the next real one
//   patch   x.y.(z+1)
//   minor   x.(y+1).0, a contract change below 1.0
//   major   refused below 1.0 (the estate cuts 1.0.0 at once, MP-D17); from 1.0 up, a contract change
//
// A policy still on a prerelease (0.1.0-next.7) graduates with it: semver's own step, to 0.1.0.
//
// `plan` prints one JSON object and changes nothing:
//   { shape: "target" | "legacy", reasons, policy, type, from, to, packages: [{ name, folder }], files }
// Any other shape is "legacy", with the reasons, and its type and versions are null: library-publish.yml and
// library-ci.yml then do what they did before R1, until that repository's own migration (R1-D17).
//
// `apply` makes the release in this checkout, and checks it. Why it writes `nextBump` for the time of one command
// (tested on Rush 5.182.1, test/version/run.sh): without it, `rush version --bump` applies the change files' types to
// a lockstep policy's projects and then refuses the result ("Invalid version 0.5.0"); with it, Rush bumps the policy
// by `--override-bump` and still writes each changelog entry under its change's own type.
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const TYPES = ['none', 'patch', 'minor', 'major'];
const POLICIES = 'common/config/rush/version-policies.json';
const CHANGES = 'common/changes';

export class VersionError extends Error {}

/** JSON with comments and trailing commas, as Rush writes it. Strings are matched first, so a URL is no comment. */
export function parseJsonc(text) {
  const keepStrings = (match) => (match[0] === '"' ? match : '');
  return JSON.parse(
    text
      .replace(/"(?:[^"\\]|\\.)*"|\/\/[^\n]*|\/\*[\s\S]*?\*\//g, keepStrings)
      .replace(/"(?:[^"\\]|\\.)*"|,(?=\s*[}\]])/g, keepStrings),
  );
}

const SEMVER = /^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?$/;

/** semver's own increment, a prerelease included: 0.1.0-next.7 by a patch, or by a minor, is 0.1.0. */
export function increment(version, type) {
  const m = SEMVER.exec(version);
  if (!m) throw new VersionError(`"${version}" is not a version x.y.z.`);
  const [x, y, z] = [Number(m[1]), Number(m[2]), Number(m[3])];
  const pre = m[4] !== undefined;
  if (type === 'patch') return pre ? `${x}.${y}.${z}` : `${x}.${y}.${z + 1}`;
  if (type === 'minor') return pre && z === 0 ? `${x}.${y}.0` : `${x}.${y + 1}.0`;
  if (type === 'major') return pre && y === 0 && z === 0 ? `${x}.0.0` : `${x + 1}.0.0`;
  return version;
}

/** The change files of the checkout: `{ file, changes: [{ packageName, type, comment, customFields }] }`. */
export function readChangeFiles(root = '.') {
  const dir = path.join(root, CHANGES);
  if (!fs.existsSync(dir)) return [];
  return fs
    .readdirSync(dir, { recursive: true })
    .map(String)
    .filter((name) => name.endsWith('.json'))
    .sort()
    .map((name) => {
      const file = path.posix.join(CHANGES, name.split(path.sep).join('/'));
      const { changes = [] } = JSON.parse(fs.readFileSync(path.join(root, file), 'utf8'));
      return { file, changes: changes.filter((change) => change?.packageName).map((change) => ({ ...change, type: change.type ?? 'none' })) };
    });
}

/** The repository's published projects and its policy, and why it is not in the target shape, if it is not. */
export function readRepository(root = '.') {
  const read = (file) => fs.readFileSync(path.join(root, file), 'utf8');
  if (!fs.existsSync(path.join(root, 'rush.json'))) throw new VersionError('There is no rush.json here: run it in the repository root.');
  const rush = parseJsonc(read('rush.json'));
  const policies = fs.existsSync(path.join(root, POLICIES)) ? parseJsonc(read(POLICIES)) : [];
  // What Rush publishes: `shouldPublish`, or a version policy (Rush ignores `shouldPublish` beside one), never private.
  const published = (rush.projects ?? [])
    .filter((project) => project.shouldPublish || project.versionPolicyName)
    .map((project) => ({ ...project, pkg: JSON.parse(read(`${project.projectFolder}/package.json`)) }))
    .filter((project) => !project.pkg.private);

  const reasons = [];
  const policy = policies[0];
  if (policies.length !== 1) reasons.push(`it has ${policies.length} version policies, not one`);
  if (policy && policy.definitionName !== 'lockStepVersion') reasons.push(`its policy ${policy.policyName} is ${policy.definitionName}, not lockStepVersion`);
  if (policies.some((p) => p.nextBump)) reasons.push('a committed `nextBump` makes Rush ignore the change files\' types');
  if (policies.some((p) => p.mainProject)) reasons.push('a `mainProject` keeps the changelog in one package');
  for (const { packageName, versionPolicyName } of published) {
    if (policies.length === 1 && versionPolicyName !== policy.policyName) reasons.push(`${packageName} does not name the policy ${policy.policyName}`);
  }
  if (!reasons.length) {
    for (const { packageName, pkg } of published) {
      if (pkg.version !== policy.version) throw new VersionError(`${packageName} is at ${pkg.version}, its policy ${policy.policyName} at ${policy.version}: run \`rush version --ensure-version-policy\`.`);
    }
  }
  return { published, policy, reasons };
}

const highest = (types) => types.reduce((a, b) => (TYPES.indexOf(b) > TYPES.indexOf(a) ? b : a), 'none');

export function plan({ root = '.', force } = {}) {
  const { published, policy, reasons } = readRepository(root);
  const files = readChangeFiles(root);
  if (reasons.length) return { shape: 'legacy', reasons, policy: null, type: null, from: null, to: null, packages: [], files: files.map((f) => f.file) };

  const members = new Set(published.map((project) => project.packageName));
  const types = files.flatMap((f) =>
    f.changes
      .filter((change) => members.has(change.packageName))
      .map((change) => {
        if (!TYPES.includes(change.type)) throw new VersionError(`${f.file}: the type "${change.type}" is not none, patch, minor or major.`);
        return change.type;
      }),
  );
  const type = highest([...types, ...(force ? [force] : [])]);
  const from = policy.version;
  if (type === 'major' && Number(from.split('.')[0]) < 1) {
    const at = files.filter((f) => f.changes.some((c) => c.type === 'major' && members.has(c.packageName))).map((f) => f.file);
    throw new VersionError(`A major is refused below 1.0: the estate cuts 1.0.0 at once (MP-D17). Below 1.0 a contract change is a minor.${at.length ? ` In ${at.join(', ')}.` : ''}`);
  }
  if (type !== 'none' && /^[1-9]\d*\.0\.0-/.test(from)) {
    throw new VersionError(`${from} would graduate to ${increment(from, type)}, and a repository does not cut a major on its own: the estate cuts 1.0.0 at once (MP-D17). Set the policy to the 0.Y.0-next.0 it restarts at.`);
  }
  if (published.length === 0 && type !== 'none') throw new VersionError('Change files ask for a release, but rush.json publishes no project.');
  return {
    shape: 'target',
    reasons: [],
    policy: policy.policyName,
    type,
    from,
    to: increment(from, type),
    packages: published.map((project) => ({ name: project.packageName, folder: project.projectFolder })),
    files: files.map((f) => f.file),
  };
}

/**
 * Rush refuses to version without a Git email, and a pull request's machine may have none (library-ci.yml's
 * `configure-git: false`). There, one for that command alone, by Git's own environment; a set identity is left alone.
 */
function gitIdentity(root) {
  const email = spawnSync('git', ['config', 'user.email'], { cwd: root, encoding: 'utf8' }).stdout?.trim();
  if (email) return {};
  const at = Number(process.env.GIT_CONFIG_COUNT) || 0;
  return {
    GIT_CONFIG_COUNT: String(at + 2),
    [`GIT_CONFIG_KEY_${at}`]: 'user.email',
    [`GIT_CONFIG_VALUE_${at}`]: 'github-actions[bot]@users.noreply.github.com',
    [`GIT_CONFIG_KEY_${at + 1}`]: 'user.name',
    [`GIT_CONFIG_VALUE_${at + 1}`]: 'github-actions[bot]',
  };
}

/** The offset just after the value of `"<key>": <value>`, outside comments. */
function findProperty(text, key) {
  for (const match of text.matchAll(/"(?:[^"\\]|\\.)*"|\/\/[^\n]*|\/\*[\s\S]*?\*\//g)) {
    if (match[0] !== `"${key}"`) continue;
    const value = /^\s*:\s*"((?:[^"\\]|\\.)*)"/.exec(text.slice(match.index + match[0].length));
    if (!value) continue;
    const end = match.index + match[0].length + value[0].length;
    return { end, valueStart: end - 1 - value[1].length, valueEnd: end - 1 };
  }
  throw new VersionError(`${POLICIES} has no "${key}".`);
}

export function apply({ root = '.', force, log = console.error } = {}) {
  const planned = plan({ root, force });
  if (planned.shape !== 'target') throw new VersionError(`This repository is not in the target shape: ${planned.reasons.join('; ')}.`);
  if (planned.type === 'none') return planned;

  const policiesFile = path.join(root, POLICIES);
  const committed = fs.readFileSync(policiesFile, 'utf8');
  if (force && !planned.files.length) {
    // Rush bumps only what a change file names.
    const [first] = planned.packages;
    const file = path.join(root, CHANGES, 'forced-release.json');
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, `${JSON.stringify({ changes: [{ packageName: first.name, comment: 'Forced release', type: force }], packageName: first.name }, null, 2)}\n`);
  }

  const at = findProperty(committed, 'policyName').end;
  fs.writeFileSync(policiesFile, `${committed.slice(0, at)},\n    "nextBump": "${planned.type}"${committed.slice(at)}`);
  const run = spawnSync(process.execPath, ['common/scripts/install-run-rush.js', 'version', '--bump', '--override-bump', planned.type], { cwd: root, encoding: 'utf8', env: { ...process.env, ...gitIdentity(root) } });
  log(`${run.stdout ?? ''}${run.stderr ?? ''}`.trimEnd());

  // The committed file again, its comments and layout with it, at the version Rush gave the policy.
  let bumped;
  try {
    bumped = parseJsonc(fs.readFileSync(policiesFile, 'utf8'))[0]?.version;
  } finally {
    fs.writeFileSync(policiesFile, committed);
  }
  if (run.status !== 0) throw new VersionError(`rush version failed (exit ${run.status}); its output is above.`);
  const { valueStart, valueEnd } = findProperty(committed, 'version');
  fs.writeFileSync(policiesFile, committed.slice(0, valueStart) + bumped + committed.slice(valueEnd));

  // Never trust the exit code alone: the bump leans on how Rush reads `nextBump`, and an upgrade could change that.
  const wrong = [];
  if (bumped !== planned.to) wrong.push(`the policy is at ${bumped}`);
  for (const { name, folder } of planned.packages) {
    const { version } = JSON.parse(fs.readFileSync(path.join(root, folder, 'package.json'), 'utf8'));
    if (version !== planned.to) wrong.push(`${name} is at ${version}`);
  }
  const members = new Set(planned.packages.map((p) => p.name));
  const left = readChangeFiles(root).filter((f) => f.changes.some((c) => members.has(c.packageName)));
  if (left.length) wrong.push(`change files are left: ${left.map((f) => f.file).join(', ')}`);
  if (wrong.length) throw new VersionError(`Rush did not make the release planned (${planned.from} → ${planned.to}): ${wrong.join('; ')}.`);
  return planned;
}

function main(argv) {
  const flag = (name) => {
    const i = argv.indexOf(`--${name}`);
    return i >= 0 ? argv[i + 1] : undefined;
  };
  const mode = flag('mode');
  const force = flag('force') || undefined;
  if (mode !== 'plan' && mode !== 'apply') throw new VersionError('usage: node version.mjs --mode plan|apply [--force patch|minor|major]');
  if (force && !['patch', 'minor', 'major'].includes(force)) throw new VersionError(`A forced release is a patch, a minor or a major, not "${force}".`);
  const said = mode === 'plan' ? plan({ force }) : apply({ force });
  process.stdout.write(`${JSON.stringify(said)}\n`);
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    main(process.argv.slice(2));
  } catch (error) {
    if (!(error instanceof VersionError)) throw error;
    console.error(`::error title=Version::${error.message}`);
    process.exit(1);
  }
}
