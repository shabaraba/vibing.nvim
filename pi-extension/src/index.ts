/**
 * vibing.nvim's Pi extension: the permission gate and the bundled MCP registration.
 *
 * Pi has no external-process hook, only in-process TypeScript handlers, so the gate that every
 * other backend gets from a CLI mechanism is installed here instead. It is also the one place
 * that registers the MCP servers vibing.nvim resolved for the session, because Pi 1.2.0 exposes
 * `registerMcpServer` only to extensions.
 *
 * @see ./permission_bridge.ts — the gate, and why Pi needs one at all
 * @see ./mcp_servers.ts — what is registered, and the variables passed to each server
 */

import { decide } from './permission_bridge.js';
import { registerMcpServers } from './mcp_servers.js';

const SUBAGENT_VAR = 'VIBING_PI_SUBAGENT';

interface PiApi {
  on: (event: string, handler: (event: any, ctx: any) => unknown) => void;
  registerMcpServer?: (name: string, config: unknown) => void;
}

export default function (pi: PiApi) {
  pi.on('tool_call', decide);

  if (process.env[SUBAGENT_VAR] !== '1') {
    registerMcpServers(pi);
  }
}
