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

type ServerSpec = {
  command?: string;
  args?: string[];
  env?: Record<string, string>;
  url?: string;
  exposure?: string;
};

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
    const connection = spec.command
      ? {
          command: spec.command,
          args: spec.args ?? [],
          env: { ...spec.env, ...boundEnvironment() },
        }
      : { url: spec.url };
    pi.registerMcpServer(
      name,
      spec.exposure ? { ...connection, exposure: spec.exposure } : connection
    );
    registered.push(name);
  }
  return registered;
}
