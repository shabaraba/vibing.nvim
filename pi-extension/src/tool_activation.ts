/**
 * Pi starts with `read`, `bash`, `edit` and `write` active. `grep`, `find` and `ls` are built in
 * and registered but inactive (measured on Pi 0.87.1 and 1.9.0), so a chat could not search a
 * repository except through `bash`. `VIBING_PI_ENABLE_TOOLS` names what this run adds.
 *
 * It is done here rather than with `--tools +name` because that spelling is a different feature on
 * older Pi (an allowlist there), while `setActiveTools` has meant the same thing throughout. A run
 * that carries a `--tools` allowlist (plan mode, a missing gate) sets no variable and is left as
 * that list says.
 */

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
