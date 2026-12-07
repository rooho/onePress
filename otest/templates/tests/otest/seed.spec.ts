import { test, expect } from './fixtures';

test('seed @otest', async ({ page }) => {
  await page.goto('/');
  await expect(page.locator('body')).toBeVisible();
});

// Playwright 1.65 内置独占锁：仅当没有其他测试运行时执行。
test.describe('exclusive environment slot @otest', { lock: '-exclusive-' }, () => {
  test('exclusive lock slot @otest', async ({ page }) => {
    await page.goto('/');
    await expect(page.locator('body')).toBeVisible();
  });
});
