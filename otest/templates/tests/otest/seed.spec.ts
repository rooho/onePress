import { test, expect } from './fixtures';

test('seed @otest', async ({ page }) => {
  await page.goto('/');
  await expect(page.locator('body')).toBeVisible();
});
