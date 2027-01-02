import { withRpcPort } from './common.js';

const fromBufnr = {
  type: 'integer' as const,
  description: 'Your own "Current vibing.nvim chat buffer number".',
};

const text = (description: string) => ({ type: 'string' as const, description });

export const projectTools = [
  {
    name: 'nvim_project_plan',
    description:
      "Coordinator only: add tasks to this chat's vibing.nvim project, or cancel some. The harness " +
      'starts a worker chat per task by itself, in dependency order and up to the configured ' +
      'parallelism, each in a git worktree. End your turn after calling it: you are woken when a ' +
      'task needs you or everything has settled.',
    inputSchema: {
      type: 'object' as const,
      properties: withRpcPort({
        from_bufnr: fromBufnr,
        tasks: {
          type: 'array' as const,
          items: {
            type: 'object' as const,
            properties: {
              id: text('Short unique slug starting with a letter, e.g. "session-store".'),
              title: text('One line, shown in the overview.'),
              brief: text(
                'The whole task for a worker that knows nothing else: goal, checked facts, constraints, what done means.'
              ),
              depends_on: {
                type: 'array' as const,
                items: { type: 'string' as const },
                description: 'Ids of tasks that must be done first.',
              },
              workspace: text(
                'Worktree name (default: the id). Tasks naming the same one run one at a time and see each other’s uncommitted changes; different ones run in parallel.'
              ),
              repo: text('Repository path relative to the Neovim git root (default ".").'),
              read_only: {
                type: 'boolean' as const,
                description:
                  'Research only: runs in the checkout itself, without a worktree. Cannot be combined with workspace.',
              },
              base: text('Git revision a new worktree starts from (default HEAD).'),
              agent: text('CLI backend, e.g. "claude" or "codex".'),
              model: text('Model for the worker.'),
              effort: text('Reasoning effort for the worker.'),
              profile: text('Worker profile, as in nvim_chat_create.'),
            },
            required: ['id', 'title', 'brief'],
          },
        },
        cancel: {
          type: 'array' as const,
          items: { type: 'string' as const },
          description: 'Ids to cancel, with every unfinished task that depends on them.',
        },
      }),
      required: ['from_bufnr'],
    },
  },
  {
    name: 'nvim_project_status',
    description:
      "Read this chat's vibing.nvim project: goal, instructions, memory index, and every task with its status, chat and summary.",
    inputSchema: {
      type: 'object' as const,
      properties: withRpcPort({ from_bufnr: fromBufnr }),
      required: ['from_bufnr'],
    },
  },
  {
    name: 'nvim_project_report',
    description:
      'Worker only: report the project task this chat was started for, as its last action. ' +
      'Tasks that depend on it start from this report. It can be called again after more work.',
    inputSchema: {
      type: 'object' as const,
      properties: withRpcPort({
        from_bufnr: fromBufnr,
        status: {
          type: 'string' as const,
          enum: ['done', 'blocked', 'failed'],
          description:
            'done: the goal holds and you checked it. blocked: a decision or access is missing. failed: it cannot be done as described.',
        },
        summary: text(
          'A few lines: the outcome, what dependent tasks must know, and what is unresolved.'
        ),
      }),
      required: ['from_bufnr', 'status', 'summary'],
    },
  },
];
