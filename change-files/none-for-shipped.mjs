#!/usr/bin/env node
/**
 * Refuses a Rush change file of type "none" for a package whose shipped files the PR changes.
 * ---------------------------------------------------------------------------------------------
 * Rush holds a "none" change until a real bump releases it. A "none" change file for code that
 * ships means the change is never released by the push that merges it: on dev, `rush version`
 * writes nothing, and Publish has nothing to commit (beplus/auth#72, beplus/uix#259, beplus/cdk#27,
 * beplus/cms#143, beplus/saas#18 on 2026-12-14). "none" stays right for what does not ship: docs,
 * tests, a README, devDependencies and scripts.
 *
 *   node none-for-shipped.mjs <base ref>      (from the repository's root, e.g. origin/dev)
 *
 * Reads only the change files the PR adds or changes, and only the files it changes under each
 * package's folder, measured from where the PR left <base ref>.
 *
 * In the target shape (one lockstep policy, no `nextBump`: version/version.mjs) the change files' types decide the
 * release, so a lockstep package is held to the same rule. In a repository not there yet, a lock-step package is
 * skipped: its policy, not the change type, decides its bump.
 *
 * Exits 1 with a `::error` per change file it refuses, 0 otherwise.
 */
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';

const base = process.argv[2];
if (!base) {
  console.error('usage: node none-for-shipped.mjs <base ref>');
  process.exit(2);
}

const git = (...args) => execFileSync('git', args, { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });

// rush.json and version-policies.json are JSONC.
const parseJsonc = (text) => {
  const keepStrings = (match) => (match[0] === '"' ? match : '');
  return JSON.parse(
    text
      .replace(/"(?:[^"\\]|\\.)*"|\/\/[^\n]*|\/\*[\s\S]*?\*\//g, keepStrings)
      .replace(/"(?:[^"\\]|\\.)*"|,(?=\s*[}\]])/g, keepStrings),
  );
};

const rush = parseJsonc(readFileSync('rush.json', 'utf8'));
const policiesFile = 'common/config/rush/version-policies.json';
const policies = existsSync(policiesFile) ? parseJsonc(readFileSync(policiesFile, 'utf8')) : [];
// The one question asked of version.mjs's shape here: do the change files' types decide this policy's bump?
const typesDecide = policies.length === 1 && !policies[0].nextBump;
const lockStep = new Set(
  policies
    .filter((policy) => policy.definitionName === 'lockStepVersion' && !typesDecide)
    .map((policy) => policy.policyName),
);
const projects = new Map((rush.projects ?? []).map((project) => [project.packageName, project]));

const mergeBase = git('merge-base', base, 'HEAD').trim();
// -z: without it git quotes and escapes a name that is not plain ASCII, and it is under no package's folder then.
const changed = git('diff', '--name-only', '-z', '--diff-filter=ACMRD', `${mergeBase}...HEAD`).split('\0').filter(Boolean);

// A path inside a package that never reaches its consumers through the published tarball.
const NOT_SHIPPED = [
  /^(README|CHANGELOG|LICENSE)(\.[^/]*)?$/i,
  /^docs\//,
  /(^|\/)(__tests__|__mocks__|__fixtures__|test|tests|e2e|fixtures|stories)\//,
  /\.(test|spec|stories)\.[cm]?[jt]sx?$/,
  /^(\.eslintrc[^/]*|eslint\.config\.[^/]+|vitest\.config\.[^/]+|vitest\.workspace\.[^/]+|jest\.config\.[^/]+|\.prettierrc[^/]*|prettier\.config\.[^/]+|tsconfig\.test\.json|\.gitignore)$/,
  /^config\/(rush-project|heft|jest\.config)\.json$/,
];

// package.json ships, except what only the package's own developers read.
const DEV_ONLY_KEYS = ['devDependencies', 'scripts'];
const show = (ref, path) => {
  try {
    return git('show', `${ref}:${path}`);
  } catch {
    return undefined;
  }
};
const packageJsonShips = (path) => {
  const before = show(mergeBase, path);
  const after = show('HEAD', path);
  if (before === undefined || after === undefined) return true;
  const strip = (text) => {
    const json = JSON.parse(text);
    for (const key of DEV_ONLY_KEYS) delete json[key];
    return JSON.stringify(json);
  };
  try {
    return strip(before) !== strip(after);
  } catch {
    return true;
  }
};

const shippedFiles = (folder) => {
  const prefix = `${folder.replace(/\/+$/, '')}/`;
  return changed
    .filter((file) => file.startsWith(prefix))
    .filter((file) => {
      const inside = file.slice(prefix.length);
      if (inside === 'package.json') return packageJsonShips(file);
      return !NOT_SHIPPED.some((pattern) => pattern.test(inside));
    });
};

const changeFiles = changed.filter(
  (file) => file.startsWith('common/changes/') && file.endsWith('.json') && existsSync(file),
);

let refused = 0;
for (const file of changeFiles) {
  let changeFile;
  try {
    changeFile = JSON.parse(readFileSync(file, 'utf8'));
  } catch {
    continue; // `rush change --verify` reports a broken change file.
  }
  for (const change of changeFile.changes ?? []) {
    if (change.type !== 'none') continue;
    const project = projects.get(change.packageName);
    if (!project) continue;
    if (project.versionPolicyName && lockStep.has(project.versionPolicyName)) {
      console.log(`${change.packageName}: lock-step (${project.versionPolicyName}), its policy decides the bump.`);
      continue;
    }
    const shipped = shippedFiles(project.projectFolder);
    if (!shipped.length) {
      console.log(`${change.packageName}: "none" is right, nothing this PR changes in it ships.`);
      continue;
    }
    refused += 1;
    const list = shipped.slice(0, 10).join(', ') + (shipped.length > 10 ? `, and ${shipped.length - 10} more` : '');
    console.log(
      `::error file=${file},title=A "none" change file for a change that ships::` +
        `${change.packageName} is "none", but this PR changes what it publishes (${list}). ` +
        `Rush holds a "none" change until a real bump, so merging this releases nothing and dev's Publish fails. ` +
        `Make it "patch" (or "minor", "major").`,
    );
  }
}

if (refused) {
  console.log(`\n${refused} "none" change(s) for a change that ships. "none" is for docs, tests, devDependencies and scripts only.`);
  process.exit(1);
}
console.log(`No "none" change file for a change that ships (${changeFiles.length} change file(s) read).`);
