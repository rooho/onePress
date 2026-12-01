import { test, expect } from './fixtures';

test('readonly guard blocks writes @otest', async ({ page }) => {
  const blocked = await page.evaluate(async () => {
    try {
      await fetch('/api/otest-guard-probe', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ probe: true }) });
      return false;
    } catch {
      return true;
    }
  });
  expect(blocked).toBe(true);
});
