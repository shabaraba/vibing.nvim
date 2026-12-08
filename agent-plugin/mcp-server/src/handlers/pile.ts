import { z } from 'zod';
import { callNeovim } from '../rpc.js';
import { validateFilePath } from '../validation/schema.js';

const setGroupArgsSchema = z.object({
  name: z.string().min(1),
  paths: z.array(z.string().min(1)).min(1),
  focus: z.boolean().optional(),
  rpc_port: z.number().optional(),
});

export async function handlePileGroups(args: any) {
  const result = await callNeovim('pile_groups', {}, args?.rpc_port);
  return {
    content: [{ type: 'text', text: JSON.stringify(result, null, 2) }],
  };
}

/**
 * Only the path shape is checked here; existence is decided in Neovim, whose cwd a relative path
 * resolves against.
 */
export async function handlePileSetGroup(args: any) {
  const { name, paths, focus, rpc_port } = setGroupArgsSchema.parse(args);

  for (const filepath of paths) {
    validateFilePath({ filepath });
  }

  const result = await callNeovim('pile_set_group', { name, paths, focus }, rpc_port);
  const verb = result.created ? 'Created' : 'Updated';

  return {
    content: [
      {
        type: 'text',
        text: `${verb} pile group "${result.name}" with ${result.count} file(s).`,
      },
    ],
    _meta: result,
  };
}
