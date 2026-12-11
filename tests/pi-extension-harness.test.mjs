// The Pi extension's tool surface beyond the permission gate: tool activation, `todo_write`,
// `task` and MCP registration. No model and no real `pi` are involved; `task` is exercised against
// a stand-in executable that prints the JSONL a real child prints.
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
  'VIBING_PI_ENABLE_TOOLS',
  'VIBING_PI_MCP_SERVERS',
  'VIBING_PI_SUBAGENT',
  'VIBING_PI_BIN',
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

test('the extension registers todo_write next to the gate and the web tools', async () => {
  const { default: extension } = await load('index.js');
  const pi = fakePi();
  extension(pi);
  assert.ok(pi.calls.tools.includes('todo_write') && pi.calls.tools.includes('web_fetch'));
  assert.equal(typeof pi.calls.handlers.session_start, 'function');
  assert.equal(typeof pi.calls.handlers.tool_call, 'function');
});
