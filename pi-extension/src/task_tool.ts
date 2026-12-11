/**
 * `task` — Pi has no subagents, where claude has `Task`.
 *
 * Each call runs a separate `pi --mode json` process with its own context window and returns the
 * text of its final answer. The parameters are claude's (`description`, `prompt`, `subagent_type`)
 * so `pi_tool_vocabulary` can map the name to `Task` and a user's `Task` rules apply.
 *
 * **The child is gated by the same bridge.** It is started with this extension's own bundle, and it
 * inherits the environment the bridge reads, so every tool the child calls reaches
 * `bin/hooks/pre-tool-use.sh` exactly as the parent's do. A child without the bridge would be an
 * ungated Pi, which is what the bridge exists to prevent. `VIBING_PI_SUBAGENT` keeps the child
 * from registering `task` and `todo_write`, so subagents cannot nest.
 */

import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

export const SUBAGENT_VAR = 'VIBING_PI_SUBAGENT';
const BIN_VAR = 'VIBING_PI_BIN';
const ENABLE_VAR = 'VIBING_PI_ENABLE_TOOLS';
const BRIDGE_BUNDLE = fileURLToPath(new URL('./index.js', import.meta.url));

const EXPLORE_TOOLS = 'read,grep,find,ls,web_fetch,web_search';
const SUBAGENT_TYPES = ['general', 'explore'] as const;
type SubagentType = (typeof SUBAGENT_TYPES)[number];

interface TaskParams {
  description: string;
  prompt: string;
  subagent_type?: SubagentType;
}

interface ModelRef {
  provider?: string;
  id?: string;
}

type Update = (partial: { content: { type: 'text'; text: string }[]; details: unknown }) => void;

export function isSubagent(): boolean {
  return process.env[SUBAGENT_VAR] === '1';
}

export function childArgs(params: TaskParams, model: ModelRef | undefined): string[] {
  const args = ['--mode', 'json', '--no-session', '--extension', BRIDGE_BUNDLE];
  if (model?.provider && model.id) args.push('--provider', model.provider, '--model', model.id);
  if (params.subagent_type === 'explore') args.push('--tools', EXPLORE_TOOLS);
  args.push('--', params.prompt);
  return args;
}

export function childEnv(base: NodeJS.ProcessEnv): NodeJS.ProcessEnv {
  const enabled = (base[ENABLE_VAR] ?? '')
    .split(',')
    .filter((name) => name && name !== 'task' && name !== 'todo_write')
    .join(',');
  return { ...base, [SUBAGENT_VAR]: '1', [ENABLE_VAR]: enabled, VIBING_PI_MCP_SERVERS: '' };
}

function assistantText(message: any): string {
  if (!Array.isArray(message?.content)) return '';
  return message.content
    .filter((block: any) => block?.type === 'text' && typeof block.text === 'string')
    .map((block: any) => block.text)
    .join('');
}

/** Folds the child's JSONL stream into its last assistant text and a count of tool calls. */
export class ChildStream {
  finalText = '';
  toolCalls = 0;
  failure = '';
  private buffer = '';

  push(chunk: string): void {
    this.buffer += chunk;
    let newline: number;
    while ((newline = this.buffer.indexOf('\n')) >= 0) {
      this.line(this.buffer.slice(0, newline));
      this.buffer = this.buffer.slice(newline + 1);
    }
  }

  private line(raw: string): void {
    let event: any;
    try {
      event = JSON.parse(raw);
    } catch {
      return;
    }
    if (event.type === 'tool_execution_start') this.toolCalls += 1;
    if (event.type === 'message_end' && event.message?.role === 'assistant') {
      const text = assistantText(event.message);
      if (text) this.finalText = text;
      this.failure =
        event.message.stopReason === 'error' ? String(event.message.errorMessage ?? 'error') : '';
    }
  }
}

function runChild(
  params: TaskParams,
  model: ModelRef | undefined,
  signal?: AbortSignal,
  onUpdate?: Update
) {
  return new Promise<{ stream: ChildStream; code: number | null; stderr: string }>(
    (resolve, reject) => {
      const stream = new ChildStream();
      let stderr = '';
      const child = spawn(process.env[BIN_VAR] || 'pi', childArgs(params, model), {
        env: childEnv(process.env),
        stdio: ['ignore', 'pipe', 'pipe'],
      });
      const stop = () => child.kill('SIGTERM');
      signal?.addEventListener('abort', stop, { once: true });
      child.stdout.on('data', (chunk) => {
        const before = stream.toolCalls;
        stream.push(String(chunk));
        if (stream.toolCalls !== before) {
          onUpdate?.({
            content: [
              { type: 'text', text: `${params.description}: ${stream.toolCalls} tool calls` },
            ],
            details: { toolCalls: stream.toolCalls },
          });
        }
      });
      child.stderr.on('data', (chunk) => {
        stderr += String(chunk);
      });
      child.on('error', reject);
      const finish = (code: number | null) => {
        signal?.removeEventListener('abort', stop);
        resolve({ stream, code, stderr });
      };
      child.on('close', finish);
      // A grandchild (a tool's shell) can keep the pipes open after the child is gone; an abort must
      // not wait for it.
      child.on('exit', (code) => {
        if (signal?.aborted) finish(code);
      });
    }
  );
}

export const taskTool = {
  name: 'task',
  label: 'task',
  description:
    'Delegate a self-contained job to a subagent that runs in its own context window and returns ' +
    'only its final answer. Use it for broad searches or investigations whose intermediate output ' +
    'would clutter this conversation. The subagent knows nothing of this conversation, so the ' +
    'prompt must state the goal, the relevant paths and what the answer should contain. ' +
    '`explore` is read-only; `general` has the full tool set.',
  promptSnippet: 'Run a subagent in a separate context',
  promptGuidelines: [
    'Use task for open-ended searches across many files; do not use it for a lookup of one known file.',
  ],
  parameters: {
    type: 'object',
    properties: {
      description: { type: 'string', description: 'A short label, 3-5 words' },
      prompt: { type: 'string', description: 'The complete brief for the subagent' },
      subagent_type: {
        type: 'string',
        enum: [...SUBAGENT_TYPES],
        description: 'Defaults to general',
      },
    },
    required: ['description', 'prompt'],
  },
  async execute(
    _toolCallId: string,
    params: TaskParams,
    signal?: AbortSignal,
    onUpdate?: Update,
    ctx?: { model?: ModelRef }
  ) {
    const { stream, code, stderr } = await runChild(params, ctx?.model, signal, onUpdate);
    if (signal?.aborted) throw new Error('Cancelled');
    if (!stream.finalText) {
      throw new Error(
        stream.failure ||
          `subagent produced no answer (exit ${String(code)}): ${stderr.trim().slice(-500)}`
      );
    }
    return {
      content: [{ type: 'text' as const, text: stream.finalText }],
      details: { toolCalls: stream.toolCalls, subagent_type: params.subagent_type ?? 'general' },
    };
  },
};
