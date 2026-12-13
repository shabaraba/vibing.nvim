import assert from 'node:assert/strict';
import test, { before, afterEach } from 'node:test';
import { execFileSync } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const DIST = join(REPO_ROOT, 'pi-extension', 'dist');
const load = (name) => import(pathToFileURL(join(DIST, name)).href);

before(() => {
  execFileSync(join(REPO_ROOT, 'node_modules', '.bin', 'tsc'), ['-p', 'pi-extension'], {
    cwd: REPO_ROOT,
    stdio: 'pipe',
  });
});

const VARS = [
  'VIBING_PI_MCP_SERVERS',
  'VIBING_PI_SUBAGENT',
  'VIBING_NVIM_RPC_PORT',
  'VIBING_PROCESS_ID',
];
afterEach(() => {
  for (const name of VARS) delete process.env[name];
});

function fakePi() {
  const calls = { servers: {}, handlers: {} };
  return {
    calls,
    on: (event, handler) => (calls.handlers[event] = handler),
    registerMcpServer: (name, config) => (calls.servers[name] = config),
  };
}

test('MCP servers are registered with the binding variables added', async () => {
  const { registerMcpServers } = await load('mcp_servers.js');
  process.env.VIBING_PI_MCP_SERVERS = JSON.stringify({
    'vibing-nvim': { command: '/run.sh', args: ['a'], env: { KEEP: '1' } },
    remote: { url: 'https://example.com/mcp' },
  });
  process.env.VIBING_NVIM_RPC_PORT = '4242';
  process.env.VIBING_PROCESS_ID = 'p1';
  const pi = fakePi();
  assert.deepEqual(registerMcpServers(pi).sort(), ['remote', 'vibing-nvim']);
  assert.deepEqual(pi.calls.servers['vibing-nvim'], {
    command: '/run.sh',
    args: ['a'],
    env: { KEEP: '1', VIBING_NVIM_RPC_PORT: '4242', VIBING_PROCESS_ID: 'p1' },
  });
  assert.deepEqual(pi.calls.servers.remote, { url: 'https://example.com/mcp' });
});

test('a server exposure reaches Pi, and is absent when none was asked for', async () => {
  const { registerMcpServers } = await load('mcp_servers.js');
  process.env.VIBING_PI_MCP_SERVERS = JSON.stringify({
    a: { command: '/a.sh', exposure: 'direct' },
    b: { command: '/b.sh' },
  });
  const pi = fakePi();
  registerMcpServers(pi);
  assert.equal(pi.calls.servers.a.exposure, 'direct');
  assert.ok(!('exposure' in pi.calls.servers.b));
});

test('MCP registration is a no-op on a Pi without registerMcpServer, and on bad input', async () => {
  const { registerMcpServers, parseServers } = await load('mcp_servers.js');
  process.env.VIBING_PI_MCP_SERVERS = JSON.stringify({ a: { command: 'x' } });
  assert.deepEqual(registerMcpServers({}), []);
  assert.deepEqual(parseServers('{not json'), {});
  assert.deepEqual(parseServers(undefined), {});
});

test('the extension installs the gate and registers the resolved MCP servers', async () => {
  process.env.VIBING_PI_MCP_SERVERS = JSON.stringify({
    'vibing-nvim': { command: '/run.sh' },
  });
  const { default: extension } = await load('index.js');
  const pi = fakePi();
  extension(pi);
  assert.equal(typeof pi.calls.handlers.tool_call, 'function');
  assert.deepEqual(Object.keys(pi.calls.servers), ['vibing-nvim']);
});

test('a child pi started by the package keeps the gate but registers no MCP server', async () => {
  process.env.VIBING_PI_MCP_SERVERS = JSON.stringify({
    'vibing-nvim': { command: '/run.sh' },
  });
  process.env.VIBING_PI_SUBAGENT = '1';
  const { default: extension } = await load('index.js');
  const pi = fakePi();
  extension(pi);
  assert.equal(typeof pi.calls.handlers.tool_call, 'function');
  assert.deepEqual(pi.calls.servers, {});
});
