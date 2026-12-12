const THRESHOLD_VAR = 'VIBING_PI_COMPACT_AT';

interface CompactApi {
  on: (event: string, handler: (event: any, ctx: any) => unknown) => void;
}

export function compactThreshold(env: NodeJS.ProcessEnv = process.env): number | undefined {
  const raw = Number(env[THRESHOLD_VAR]);
  return Number.isFinite(raw) && raw > 0 ? raw : undefined;
}

export function exceedsThreshold(tokens: unknown, threshold: number | undefined): boolean {
  return threshold !== undefined && typeof tokens === 'number' && tokens >= threshold;
}

export function registerAutoCompact(pi: CompactApi): void {
  const threshold = compactThreshold();
  if (threshold === undefined) return;

  let compacting = false;
  pi.on('agent_end', (_event, ctx) => {
    if (compacting || !exceedsThreshold(ctx?.getContextUsage?.()?.tokens, threshold)) return;
    compacting = true;
    const release = () => {
      compacting = false;
    };
    ctx.compact({ onComplete: release, onError: release });
  });
}
