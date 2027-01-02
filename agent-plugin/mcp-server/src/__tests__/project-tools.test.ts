import { beforeEach, describe, expect, it, vi } from 'vitest';
import { handlers } from '../handlers/index.js';
import { allTools } from '../tools/index.js';
import * as rpc from '../rpc.js';

vi.mock('../rpc.js', () => ({ callNeovim: vi.fn() }));

const task = { id: 'store', title: 'Session store', brief: 'Build it' };

describe('project tools', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.mocked(rpc.callNeovim).mockResolvedValue({ name: 'auth' });
  });

  it('registers every tool with a handler', () => {
    for (const name of ['nvim_project_plan', 'nvim_project_status', 'nvim_project_report']) {
      expect(allTools.find((tool) => tool.name === name)).toBeDefined();
      expect(typeof handlers[name]).toBe('function');
    }
  });

  it('forwards a plan without the port in its params', async () => {
    await handlers.nvim_project_plan({ from_bufnr: 3, tasks: [task], rpc_port: 9876 });
    expect(rpc.callNeovim).toHaveBeenCalledWith(
      'project_plan',
      { from_bufnr: 3, tasks: [task] },
      9876
    );
  });

  it('refuses an empty plan and a misspelled task field', async () => {
    await expect(handlers.nvim_project_plan({ from_bufnr: 3 })).rejects.toThrow();
    await expect(
      handlers.nvim_project_plan({ from_bufnr: 3, tasks: [{ ...task, dependsOn: ['x'] }] })
    ).rejects.toThrow();
    expect(rpc.callNeovim).not.toHaveBeenCalled();
  });

  it('refuses a report with an unknown status', async () => {
    await expect(
      handlers.nvim_project_report({ from_bufnr: 3, status: 'finished', summary: 'x' })
    ).rejects.toThrow();
    expect(rpc.callNeovim).not.toHaveBeenCalled();
  });
});
