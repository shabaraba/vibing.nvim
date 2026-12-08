import { describe, it, expect, vi, beforeEach } from 'vitest';
import { allTools } from '../tools/index.js';
import { handlers } from '../handlers/index.js';
import { READ_ONLY_METHODS } from '../read-only-methods.js';
import * as rpc from '../rpc.js';

vi.mock('../rpc.js', () => ({
  callNeovim: vi.fn(),
}));

describe('pile tools', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it('registers both tools with handlers', () => {
    for (const name of ['nvim_pile_groups', 'nvim_pile_set_group']) {
      expect(allTools.find((t) => t.name === name)).toBeDefined();
      expect(typeof handlers[name]).toBe('function');
    }
  });

  it('classifies the read as read-only and the write as not', () => {
    expect(READ_ONLY_METHODS.has('pile_groups')).toBe(true);
    expect(READ_ONLY_METHODS.has('pile_set_group')).toBe(false);
  });

  it('requires name and paths for the write tool', () => {
    const tool = allTools.find((t) => t.name === 'nvim_pile_set_group');
    expect((tool?.inputSchema as { required?: string[] }).required).toEqual(['name', 'paths']);
  });

  it('returns the groups as JSON', async () => {
    vi.mocked(rpc.callNeovim).mockResolvedValue({ groups: [{ label: 'Tab 1', buffers: [] }] });
    const result = await handlers.nvim_pile_groups({ rpc_port: 9876 });
    expect(rpc.callNeovim).toHaveBeenCalledWith('pile_groups', {}, 9876);
    expect(JSON.parse(result.content[0].text).groups[0].label).toBe('Tab 1');
  });

  it('forwards the write and reports created vs updated', async () => {
    vi.mocked(rpc.callNeovim).mockResolvedValue({ created: true, name: 'tour', count: 2 });
    const created = await handlers.nvim_pile_set_group({ name: 'tour', paths: ['a.lua', 'b.lua'] });
    expect(rpc.callNeovim).toHaveBeenCalledWith(
      'pile_set_group',
      { name: 'tour', paths: ['a.lua', 'b.lua'], focus: undefined },
      undefined
    );
    expect(created.content[0].text).toContain('Created');

    vi.mocked(rpc.callNeovim).mockResolvedValue({ created: false, name: 'tour', count: 1 });
    const updated = await handlers.nvim_pile_set_group({ name: 'tour', paths: ['a.lua'] });
    expect(updated.content[0].text).toContain('Updated');
  });

  it.each([
    ['an empty name', { name: '', paths: ['a.lua'] }],
    ['no paths', { name: 'tour', paths: [] }],
    ['a traversal path', { name: 'tour', paths: ['../../../etc/passwd'] }],
  ])('rejects %s before touching Neovim', async (_label, args) => {
    await expect(handlers.nvim_pile_set_group(args)).rejects.toThrow();
    expect(rpc.callNeovim).not.toHaveBeenCalled();
  });
});
