import { test, expect } from '../fixtures';
import AxeBuilder from '@axe-core/playwright';

for (const colorScheme of ['light', 'dark'] as const) {
  test(`a11y ${colorScheme} @otest`, async ({ page }, testInfo) => {
    const config = (testInfo.project.metadata?.a11y || {}) as { enabled?: boolean; standard?: string; colorSchemes?: string[]; failOnImpact?: string[] };
    if (config.enabled === false || (config.colorSchemes && !config.colorSchemes.includes(colorScheme))) return;
    await page.emulateMedia({ colorScheme });
    await page.goto('/');
    const tags = config.standard === 'wcag22aa'
      ? ['wcag2a', 'wcag2aa', 'wcag21aa', 'wcag22aa']
      : ['wcag2a', 'wcag2aa', 'wcag21aa'];
    const results = await new AxeBuilder({ page }).withTags(tags).analyze();
    const failures = results.violations.filter(v => (config.failOnImpact || ['critical', 'serious']).includes(v.impact || ''));
    await testInfo.attach('axe-violations', { body: JSON.stringify(failures), contentType: 'application/json' });
    expect(failures).toEqual([]);
  });
}
