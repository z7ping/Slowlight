import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, readdirSync, rmSync, existsSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

const dir = resolve(process.argv[2] ?? '../cli-package');
const archives = readdirSync(dir).filter(name => name.endsWith('.tgz'));
assert.equal(archives.length, 1, 'expected exactly one npm tarball');
const tarball = join(dir, archives[0]);
const npm = process.env.npm_execpath;
assert.ok(npm, 'invoke via npm run smoke:package');
const workspace = mkdtempSync(join(tmpdir(), 'slowlight-cli-smoke-'));
const expected = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8'));

function run(...args) {
  const result = spawnSync(process.execPath, [npm, ...args], {
    cwd: workspace, encoding: 'utf8', timeout: 180_000,
    env: {...process.env, npm_config_registry: 'https://registry.npmjs.org/'},
  });
  if (result.error) throw result.error;
  assert.equal(result.status, 0, result.stderr || result.stdout);
  return result.stdout.trim();
}
try {
  writeFileSync(join(workspace, 'package.json'), '{"name":"slowlight-smoke","version":"1.0.0","private":true}');
  run('install', '--no-audit', '--no-fund', tarball);
  const installed = join(workspace, 'node_modules', '@z7ping', 'slowlight-cli');
  const actual = JSON.parse(readFileSync(join(installed, 'package.json'), 'utf8'));
  assert.equal(actual.name, expected.name);
  assert.equal(actual.version, expected.version);
  assert.equal(actual.bin['slowlight-cli'], 'dist/index.js');
  for (const file of ['dist/index.js','dist/mcp.js','dist/LICENSE','README.md']) {
    assert.ok(existsSync(join(installed, file)), 'missing package file: ' + file);
  }
  for (const dir of ['src','test','scripts']) {
    assert.ok(!existsSync(join(installed, dir)), 'unexpected source directory: ' + dir);
  }
  assert.equal(run('exec', '--offline', '--', 'slowlight-cli', '--version'), expected.version);
  assert.match(run('exec', '--offline', '--', 'slowlight-cli', '--help'), /slowlight-cli/);
  assert.match(run('exec', '--offline', '--', 'slowlight-cli', 'mcp', 'serve', '--help'), /stdio/);
  assert.ok(Array.isArray(JSON.parse(run('exec', '--offline', '--', 'slowlight-cli', 'api', 'list', '--json'))));
  console.log('Installed package smoke passed: ' + actual.name + '@' + actual.version);
} finally {
  rmSync(workspace, {recursive: true, force: true});
}
