import { defineConfig } from '@playwright/test';
import { existsSync, readFileSync } from 'node:fs';

const quarantinePath = '.onepress/otest/quarantine.json';
const quarantine = existsSync(quarantinePath) ? JSON.parse(readFileSync(quarantinePath, 'utf8')) : { tests: {} };
const quarantineReporter = {
  preprocess: ({ suite, testRun }: { suite: { allTests: () => Array<{ title: string }> }; testRun: { skip(test: { title: string }): void } }) => {
    for (const test of suite.allTests()) {
      if (quarantine.tests[test.title]?.quarantined) testRun.skip(test);
    }
  },
  onBegin: () => {}
};
const a11y = process.env.OTEST_A11Y_CONFIG ? JSON.parse(process.env.OTEST_A11Y_CONFIG) : {};

export default defineConfig({
  testDir: './tests/otest',
  outputDir: process.env.OTEST_TRACE_DIR || '.onepress/otest-runs/traces',
  retries: Number(process.env.OTEST_RETRIES || 2),
  ...(process.env.OTEST_RETRY_STRATEGY === 'isolated' ? { retryStrategy: 'isolated' as const } : {}),
  // 终端 reporter 由 Otest CLI 以 --add-reporter=failures 追加；此处只保留全量报告。
  reporter: [['playwright-ctrf-json-reporter', { outputDir: process.env.OTEST_RUN_DIR || '.onepress/otest-runs', outputFile: 'ctrf-report.json' }], [quarantineReporter]],
  metadata: { a11y },
  use: {
    baseURL: process.env.OTEST_BASE_URL,
    trace: (process.env.OTEST_TRACE || 'on-first-retry') as 'on-first-retry' | 'retain-on-failure' | 'off',
    ...(process.env.OTEST_STORAGE_STATE ? { storageState: process.env.OTEST_STORAGE_STATE } : {}),
    serviceWorkers: 'block'
  }
});
