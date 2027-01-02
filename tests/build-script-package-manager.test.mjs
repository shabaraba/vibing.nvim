#!/usr/bin/env node
import { strict as assert } from 'assert';
import { test } from 'node:test';
import { spawnSync } from 'node:child_process';
import { mkdtemp, mkdir, copyFile, writeFile, chmod, rm } from 'fs/promises';
import { existsSync, readFileSync, realpathSync } from 'node:fs';
import { dirname, join } from 'path';
import { tmpdir } from 'os';
import { fileURLToPath } from 'url';

const repoRoot = join(dirname(fileURLToPath(import.meta.url)), '..');
const MCP_DIR = 'agent-plugin/mcp-server';

const FAKE_PNPM = `#!/bin/sh
case "$*" in
  *--ignore-workspace*) ;;
  *) if [ -n "$REJECTS_WORKSPACE_FILE" ]; then exit 1; fi ;;
esac
case "$*" in *--version) exit 0 ;; esac
printf '%s|%s\\n' "$(pwd -P)" "$*" >> "$CALL_LOG"
if [ "$1" = "run" ]; then mkdir -p dist && echo 'process.exit(0)' > dist/index.js; fi
`;

async function makeCheckout() {
  const dir = realpathSync(await mkdtemp(join(tmpdir(), 'vibing-build-')));
  await mkdir(join(dir, MCP_DIR, 'bin'), { recursive: true });
  await mkdir(join(dir, MCP_DIR, 'src'), { recursive: true });
  await mkdir(join(dir, 'fakebin'));
  await copyFile(join(repoRoot, 'build.sh'), join(dir, 'build.sh'));
  for (const file of ['write-fingerprint.mjs', 'build-fingerprint.mjs']) {
    await copyFile(join(repoRoot, MCP_DIR, 'bin', file), join(dir, MCP_DIR, 'bin', file));
  }
  await writeFile(join(dir, MCP_DIR, 'package.json'), '{ "name": "stub" }\n');
  await writeFile(join(dir, MCP_DIR, 'src/index.ts'), 'export const x = 1;\n');
  await writeFile(join(dir, 'fakebin/pnpm'), FAKE_PNPM);
  await chmod(join(dir, 'fakebin/pnpm'), 0o755);
  return dir;
}

async function runBuild(extraEnv) {
  const dir = await makeCheckout();
  const callLog = join(dir, 'calls.log');
  try {
    const result = spawnSync('bash', [join(dir, 'build.sh')], {
      encoding: 'utf8',
      env: {
        ...process.env,
        PATH: `${join(dir, 'fakebin')}:/usr/bin:/bin`,
        VIBING_NODE_EXECUTABLE: process.execPath,
        VIBING_REGISTER_GLOBAL: '',
        CALL_LOG: callLog,
        ...extraEnv,
      },
    });
    assert.equal(result.status, 0, result.stdout + result.stderr);
    assert.ok(existsSync(join(dir, MCP_DIR, 'dist/.build-fingerprint')));
    const calls = readFileSync(callLog, 'utf8').trim().split('\n');
    return calls.map((line) => {
      const [cwd, args] = line.split('|');
      return { inMcpDir: cwd === join(dir, MCP_DIR), args: args.split(' ') };
    });
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}

const ROOT_WORKSPACE_MODES = [
  { title: 'reads the root workspace settings', env: {}, rootFlags: [] },
  {
    title: 'leaves the lockfile alone when pnpm rejects the root workspace file',
    env: { REJECTS_WORKSPACE_FILE: '1' },
    rootFlags: ['--ignore-workspace', '--no-lockfile'],
  },
];

for (const { title, env, rootFlags } of ROOT_WORKSPACE_MODES) {
  test(`build.sh ${title}, and builds the MCP server outside the workspace`, async () => {
    const [rootInstall, mcpInstall, mcpBuild, ...rest] = await runBuild(env);

    assert.deepEqual(rest, []);
    assert.equal(rootInstall.inMcpDir, false);
    assert.equal(rootInstall.args[0], 'install');
    assert.deepEqual(
      rootInstall.args.filter((arg) => /workspace|lockfile/.test(arg)),
      rootFlags
    );

    assert.equal(mcpInstall.inMcpDir, true);
    assert.equal(mcpInstall.args[0], 'install');
    assert.ok(mcpInstall.args.includes('--ignore-workspace'));
    assert.ok(!mcpInstall.args.includes('--no-lockfile'));

    assert.equal(mcpBuild.inMcpDir, true);
    assert.deepEqual(mcpBuild.args, ['run', '--silent', '--ignore-workspace', 'build']);
  });
}
