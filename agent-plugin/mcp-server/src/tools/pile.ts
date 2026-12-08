import type { Tool } from '@modelcontextprotocol/sdk/types.js';
import { withRpcPort } from './common.js';

export const pileTools: Tool[] = [
  {
    name: 'nvim_pile_groups',
    description:
      "Read pile.nvim's sidebar groups: one per tab, then the unassigned group when it has " +
      'buffers, in the sidebar order and with the sidebar names (label, name, and each ' +
      "buffer's display_name / alias). Windows are coloured by pile; see pile_color in " +
      'nvim_list_windows. Fails with a reason when pile.nvim is not installed or is too old.',
    inputSchema: {
      type: 'object' as const,
      properties: withRpcPort({}),
      required: [],
    },
  },
  {
    name: 'nvim_pile_set_group',
    description:
      'Make the pile.nvim group (a tab) called `name` hold exactly `paths`, in that order. ' +
      'Creates the group, as a new last tab, when none has that name; otherwise updates it ' +
      'in place, so calling it again with a changed list does not open another tab. ' +
      'Focus stays where it is unless `focus` is true. Fails with a reason when pile.nvim is ' +
      'not installed or is too old.',
    inputSchema: {
      type: 'object' as const,
      properties: withRpcPort({
        name: { type: 'string' as const, description: 'Group (tab) name.' },
        paths: {
          type: 'array' as const,
          description:
            'Existing files, absolute or relative to the Neovim cwd, in display order. Must not be empty.',
          items: { type: 'string' as const },
        },
        focus: {
          type: 'boolean' as const,
          description: "Move to the group's tab. Default false.",
        },
      }),
      required: ['name', 'paths'],
    },
  },
];
