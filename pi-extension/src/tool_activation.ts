const ENABLE_VAR = 'VIBING_PI_ENABLE_TOOLS';

interface ToolApi {
  getActiveTools: () => string[];
  getAllTools: () => { name: string }[];
  setActiveTools: (names: string[]) => void;
}

export function wantedTools(): string[] {
  return (process.env[ENABLE_VAR] ?? '')
    .split(',')
    .map((name) => name.trim())
    .filter(Boolean);
}

export function activateTools(pi: ToolApi): void {
  const wanted = wantedTools();
  if (wanted.length === 0) return;
  const registered = new Set(pi.getAllTools().map((tool) => tool.name));
  const active = new Set(pi.getActiveTools());
  for (const name of wanted) {
    if (registered.has(name)) active.add(name);
  }
  pi.setActiveTools([...active]);
}
