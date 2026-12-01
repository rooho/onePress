import { test, expect } from '../fixtures';

test('smoke @otest', async ({ page }) => {
  const response = await page.goto('/');
  expect(response?.status()).toBeLessThan(400);
  await expect(page.getByRole('main')).toBeVisible();
});
