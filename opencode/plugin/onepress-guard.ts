// onePress 五载体统一硬护栏：OpenCode 适配层（零依赖，调用 onepress-hook-guard.mjs）。
import { spawnSync } from 'node:child_process';

const GUARD = 'scripts/onepress-hook-guard.mjs';

function runGuard(payload: unknown): string | null {
  const result = spawnSync(process.execPath, [GUARD, 'opencode'], {
    input: JSON.stringify(payload ?? {}),
    encoding: 'utf8',
  });
  if (result.status === 2) return (result.stderr || 'blocked by onepress-hook-guard').trim();
  return null;
}

export const OnePressGuard = async () => ({
  'tool.execute.before': async (input: any, output: any) => {
    const message = runGuard({
      tool: input?.tool,
      tool_input: output?.args,
      args: output?.args,
    });
    if (message) throw new Error(`[onePress hook-guard] ${message}`);
  },
  'tool.execute.after': async (input: any, output: any) => {
    const message = runGuard({
      tool: input?.tool,
      tool_input: output?.args,
      args: output?.args,
    });
    if (message) throw new Error(`[onePress hook-guard] ${message}`);
  },
  'session.idle': async () => {
    runGuard({ event: 'session.idle' });
  },
});
