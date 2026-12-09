import { test, expect } from '../fixtures';
import AxeBuilder from '@axe-core/playwright';
import { applyColorScheme } from '../../scripts/onepress-otest.mjs';

for (const colorScheme of ['light', 'dark'] as const) {
  test(`a11y ${colorScheme} @otest`, async ({ page }, testInfo) => {
    const config = (testInfo.project.metadata?.a11y || {}) as { enabled?: boolean; standard?: string; colorSchemes?: string[]; failOnImpact?: string[] };
    if (config.enabled === false || (config.colorSchemes && !config.colorSchemes.includes(colorScheme))) return;
    await page.emulateMedia({ colorScheme });
    await page.goto('/');

    // 显式应用相反主题与目标主题，比较可计算样式签名；仅模拟媒体查询无法覆盖
    // 使用 .dark class 或 data-theme 的主题实现。
    const opposite = colorScheme === 'dark' ? 'light' : 'dark';
    const oppositeSignature = await applyColorScheme(page, opposite);
    const appliedSignature = await applyColorScheme(page, colorScheme);

    // The emulated scheme must actually reach the page, otherwise the dark run
    // would silently re-test the light theme.
    const effectiveScheme = await page.evaluate(() =>
      window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light',
    );
    expect(effectiveScheme, `prefers-color-scheme should be ${colorScheme}`).toBe(colorScheme);
    expect(
      appliedSignature,
      `theme did not change for ${colorScheme}; check .dark class / data-theme / prefers-color-scheme wiring`,
    ).not.toBe(oppositeSignature);

    const tags = config.standard === 'wcag22aa'
      ? ['wcag2a', 'wcag2aa', 'wcag21aa', 'wcag22aa']
      : ['wcag2a', 'wcag2aa', 'wcag21aa'];
    const results = await new AxeBuilder({ page }).withTags(tags).analyze();

    // WCAG 2.2 AA includes the color-contrast rule; assert axe actually evaluated it
    // in both schemes instead of trusting an empty violation list.
    const evaluatedRules = [
      ...results.passes,
      ...results.incomplete,
      ...results.violations,
    ].map(result => result.id);
    expect(evaluatedRules, 'axe must evaluate color-contrast for WCAG 2.2 AA').toContain('color-contrast');

    const failures = results.violations.filter(v => (config.failOnImpact || ['critical', 'serious']).includes(v.impact || ''));
    await testInfo.attach('axe-violations', { body: JSON.stringify(failures), contentType: 'application/json' });
    expect(failures).toEqual([]);
  });
}
