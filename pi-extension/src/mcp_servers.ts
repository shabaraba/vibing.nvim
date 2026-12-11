/**
 * Registers the MCP servers vibing.nvim resolved for this run (the bundled `vibing-nvim` server
 * and any plugin's) with Pi's built-in MCP client, for this session only. The user's own
 * `mcp.json` is never written, and a server of the same name there takes precedence.
 *
 * `pi.registerMcpServer` exists from Pi 1.2.0; on older Pi there is no MCP client and this does
 * nothing. The variables binding a server to the Neovim that launched the chat are passed
 * explicitly, because an MCP client is free to hand a stdio server a reduced environment.
 */

const SERVERS_VAR = 'VIBING_PI_MCP_SERVERS';

const BOUND_VARS = [
  'VIBING_NVIM_RPC_PORT',
  'VIBING_NVIM_CONTEXT',
  'VIBING_PROCESS_ID',
  'VIBING_HOOK_COMM_DIR',
];

interface McpApi {
  registerMcpServer?: (name: string, config: unknown) => void;
}

type ServerSpec = { command?: string; args?: string[]; env?: Record<string, string>; url?: string };

export function parseServers(raw: string | undefined): Record<string, ServerSpec> {
  if (!raw) return {};
  try {
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === 'object' ? parsed : {};
  } catch {
    return {};
  }
}

function boundEnvironment(): Record<string, string> {
  const bound: Record<string, string> = {};
  for (const name of BOUND_VARS) {
    const value = process.env[name];
    if (value) bound[name] = value;
  }
  return bound;
}

export function registerMcpServers(pi: McpApi): string[] {
  if (typeof pi.registerMcpServer !== 'function') return [];
  const registered: string[] = [];
  for (const [name, spec] of Object.entries(parseServers(process.env[SERVERS_VAR]))) {
    const config = spec.command
      ? {
          command: spec.command,
          args: spec.args ?? [],
          env: { ...spec.env, ...boundEnvironment() },
        }
      : { url: spec.url };
    pi.registerMcpServer(name, config);
    registered.push(name);
  }
  return registered;
}
