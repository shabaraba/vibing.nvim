import assert from 'node:assert/strict';
import test, { before, afterEach } from 'node:test';
import { execFileSync } from 'node:child_process';
import { chmodSync, mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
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
  'VIBING_PI_ENABLE_TOOLS',
  'VIBING_PI_MCP_SERVERS',
  'VIBING_PI_SUBAGENT',
  'VIBING_PI_BIN',
  'VIBING_PI_BRIDGE',
  'VIBING_NVIM_RPC_PORT',
  'VIBING_PROCESS_ID',
];
afterEach(() => {
  for (const name of VARS) delete process.env[name];
});

function fakePi() {
  const calls = { active: null, tools: [], servers: {}, handlers: {} };
  return {
    calls,
    on: (event, handler) => (calls.handlers[event] = handler),
    registerTool: (tool) => calls.tools.push(tool.name),
    registerMcpServer: (name, config) => (calls.servers[name] = config),
    getActiveTools: () => ['read', 'bash', 'edit', 'write'],
    getAllTools: () =>
      ['read', 'bash', 'edit', 'write', 'grep', 'find', 'ls', 'todo_write'].map((name) => ({
        name,
      })),
    setActiveTools: (names) => (calls.active = names),
  };
}

test('tool activation adds the named tools that exist and keeps the defaults', async () => {
  const { activateTools } = await load('tool_activation.js');
  process.env.VIBING_PI_ENABLE_TOOLS = 'grep,find,ls,task,nonsense';
  const pi = fakePi();
  activateTools(pi);
  assert.deepEqual(pi.calls.active.sort(), ['bash', 'edit', 'find', 'grep', 'ls', 'read', 'write']);
});

test('tool activation does nothing when the run carries its own allowlist', async () => {
  const { activateTools } = await load('tool_activation.js');
  const pi = fakePi();
  activateTools(pi);
  assert.equal(pi.calls.active, null);
});

test('todo_write replaces the list, defaults activeForm and rejects a bad status', async () => {
  const { todoWriteTool } = await load('todo_tool.js');
  const result = await todoWriteTool.execute('1', {
    todos: [
      { content: 'Write tests', status: 'in_progress', activeForm: 'Writing tests' },
      { content: 'Ship', status: 'pending' },
    ],
  });
  assert.equal(result.details.todos[1].activeForm, 'Ship');
  assert.match(result.content[0].text, /\[~\] Write tests\n\[ \] Ship/);
  await assert.rejects(
    todoWriteTool.execute('2', { todos: [{ content: 'x', status: 'done', activeForm: 'x' }] }),
    /status must be one of/
  );
});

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

test('the extension registers todo_write and task, but a subagent registers neither', async () => {
  const { default: extension } = await load('index.js');
  const parent = fakePi();
  extension(parent);
  assert.ok(parent.calls.tools.includes('todo_write') && parent.calls.tools.includes('task'));
  assert.equal(typeof parent.calls.handlers.session_start, 'function');
  assert.equal(typeof parent.calls.handlers.tool_call, 'function');

  process.env.VIBING_PI_SUBAGENT = '1';
  const child = fakePi();
  extension(child);
  assert.ok(!child.calls.tools.includes('task') && !child.calls.tools.includes('todo_write'));
  assert.ok(child.calls.tools.includes('web_fetch'));
  assert.equal(typeof child.calls.handlers.tool_call, 'function');
});

test('a subagent is started with the bridge, the parent model, and no way to nest', async () => {
  const { childArgs, childEnv } = await load('task_tool.js');
  const args = childArgs(
    { description: 'd', prompt: 'find it', subagent_type: 'explore' },
    { provider: 'p', id: 'm' }
  );
  assert.ok(args.includes('--extension'));
  assert.ok(args[args.indexOf('--extension') + 1].endsWith('index.js'));
  assert.deepEqual(args.slice(args.indexOf('--provider'), args.indexOf('--provider') + 4), [
    '--provider',
    'p',
    '--model',
    'm',
  ]);
  assert.ok(args[args.indexOf('--tools') + 1].startsWith('read,grep,find,ls'));
  assert.deepEqual(args.slice(-2), ['--', 'find it']);
  assert.ok(!childArgs({ description: 'd', prompt: 'x' }, undefined).includes('--tools'));

  const env = childEnv({ VIBING_PI_ENABLE_TOOLS: 'grep,task,todo_write,ls', KEEP: '1' });
  assert.equal(env.VIBING_PI_SUBAGENT, '1');
  assert.equal(env.VIBING_PI_ENABLE_TOOLS, 'grep,ls');
  assert.equal(env.KEEP, '1');
});

test('a subagent uses the bridge path the parent published', async () => {
  const { childArgs } = await load('task_tool.js');
  process.env.VIBING_PI_BRIDGE = '/published/pi-extension/dist/index.js';
  const args = childArgs({ description: 'd', prompt: 'x' }, undefined);
  assert.equal(args[args.indexOf('--extension') + 1], '/published/pi-extension/dist/index.js');
});

function stubPi(script) {
  const path = join(mkdtempSync(join(tmpdir(), 'vibing-pi-stub-')), 'pi');
  writeFileSync(path, `#!/bin/sh\n${script}\n`);
  chmodSync(path, 0o755);
  return path;
}

test('task returns the last assistant text of the child and counts its tool calls', async () => {
  const { taskTool } = await load('task_tool.js');
  process.env.VIBING_PI_BIN = stubPi(`cat <<'EOF'
{"type":"tool_execution_start","toolCallId":"1","toolName":"grep"}
{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"draft"}]}}
{"type":"tool_execution_start","toolCallId":"2","toolName":"read"}
{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"the answer"}]}}
EOF`);
  const updates = [];
  const result = await taskTool.execute(
    't',
    { description: 'look', prompt: 'p' },
    undefined,
    (u) => updates.push(u),
    {}
  );
  assert.equal(result.content[0].text, 'the answer');
  assert.equal(result.details.toolCalls, 2);
  assert.ok(updates.length >= 1);
});

test('task reports the child failure instead of an empty answer', async () => {
  const { taskTool } = await load('task_tool.js');
  process.env.VIBING_PI_BIN = stubPi('echo "no key" >&2; exit 3');
  await assert.rejects(
    taskTool.execute('t', { description: 'd', prompt: 'p' }, undefined, undefined, {}),
    /exit 3.*no key/s
  );
});

test('task kills the child when the call is aborted', async () => {
  const { taskTool } = await load('task_tool.js');
  process.env.VIBING_PI_BIN = stubPi('sleep 30');
  const controller = new AbortController();
  const pending = taskTool.execute(
    't',
    { description: 'd', prompt: 'p' },
    controller.signal,
    undefined,
    {}
  );
  setTimeout(() => controller.abort(), 100);
  await assert.rejects(pending, /Cancelled/);
});
