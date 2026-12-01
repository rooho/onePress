import { test as base, expect } from '@playwright/test';
import { mkdir, writeFile } from 'node:fs/promises';
import { dirname } from 'node:path';
import { installReadonlyGuard, loadConfig, restoreReadonlyGuard, disableApiRequestAccess, createContextCapability, createBrowserCapability, createPageCapability, startCapabilityProxy } from '../../scripts/onepress-otest.mjs';

async function saveAuthState(context: { storageState(options: { path: string; indexedDB?: boolean; opfs?: boolean }): Promise<void> }, path = process.env.OTEST_STORAGE_STATE) {
  if (!path) return;
  const include = process.env.OTEST_AUTH_INCLUDE ? JSON.parse(process.env.OTEST_AUTH_INCLUDE) : {};
  await mkdir(dirname(path), { recursive: true });
  await context.storageState({ path, indexedDB: include.indexedDB === true, opfs: include.opfs === true });
}

export const test = base.extend({
  browser: async ({ browser }, use) => { await use(createBrowserCapability(browser)); },
  page: async ({ page, context }, use) => { await use(createPageCapability(page, context)); },
  request: async () => { throw new Error('request fixture is disabled by readonly guard'); },
  context: async ({ context }, use, testInfo) => {
    const config = await loadConfig(process.cwd(), process.env.OTEST_CONFIG_PATH);
    if (process.env.OTEST_ENV) config.target.environment = process.env.OTEST_ENV;
    const state = { blockedWrites: 0, events: [] };
    const stateDir = process.env.OTEST_GUARD_STATE;
    const worker = process.env.TEST_WORKER_INDEX || '0';
    const testKey = testInfo.testId.replace(/[^A-Za-z0-9_-]/g, '_');
    const statePath = stateDir ? `${stateDir}/guard-state.${worker}.${testKey}.json` : undefined;
    await installReadonlyGuard(context, config, state, statePath);
    const guardedContext = createContextCapability(context);
    try { await use(guardedContext); } finally { restoreReadonlyGuard(state); }
    if (statePath) await writeFile(statePath, JSON.stringify(state));
  },
  authState: async ({ context }, use) => {
    await use((path?: string) => saveAuthState(context, path));
  }
});

export { saveAuthState };

export { expect };

test.beforeEach(async ({ context }) => { startCapabilityProxy(context); disableApiRequestAccess(context); });
