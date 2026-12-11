const STATUSES = ['pending', 'in_progress', 'completed'] as const;
type Status = (typeof STATUSES)[number];

interface TodoItem {
  content: string;
  status: Status;
  activeForm: string;
}

function validate(todos: unknown): TodoItem[] {
  if (!Array.isArray(todos)) throw new Error('todos must be an array');
  return todos.map((item, index) => {
    if (typeof item?.content !== 'string' || item.content === '') {
      throw new Error(`todos[${index}].content must be a non-empty string`);
    }
    if (!STATUSES.includes(item.status)) {
      throw new Error(`todos[${index}].status must be one of ${STATUSES.join(', ')}`);
    }
    return {
      content: item.content,
      status: item.status,
      activeForm:
        typeof item.activeForm === 'string' && item.activeForm ? item.activeForm : item.content,
    };
  });
}

const MARKS: Record<Status, string> = { pending: '[ ]', in_progress: '[~]', completed: '[x]' };

export const todoWriteTool = {
  name: 'todo_write',
  label: 'todo_write',
  description:
    'Create and update the task list for the current session. Each call replaces the whole list. ' +
    'Use it for work with three or more steps: keep exactly one item in_progress, mark an item ' +
    'completed as soon as it is done, and do not use it for a single trivial task.',
  promptSnippet: 'Keep a task list for multi-step work',
  promptGuidelines: [
    'Use todo_write to plan work with three or more steps and update it as each step finishes.',
  ],
  parameters: {
    type: 'object',
    properties: {
      todos: {
        type: 'array',
        description: 'The complete task list',
        items: {
          type: 'object',
          properties: {
            content: { type: 'string', description: 'The task, in the imperative' },
            status: { type: 'string', enum: [...STATUSES] },
            activeForm: { type: 'string', description: 'The task in the present continuous' },
          },
          required: ['content', 'status', 'activeForm'],
        },
      },
    },
    required: ['todos'],
  },
  async execute(
    _toolCallId: string,
    params: { todos: unknown }
  ): Promise<{ content: { type: 'text'; text: string }[]; details: { todos: TodoItem[] } }> {
    const todos = validate(params.todos);
    const lines = todos.map((todo) => `${MARKS[todo.status]} ${todo.content}`);
    return {
      content: [{ type: 'text', text: `Todos updated:\n${lines.join('\n')}` }],
      details: { todos },
    };
  },
};
