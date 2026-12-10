/// <reference lib="dom" />
import { expect, test } from '@playwright/test';
import { login } from './helpers';

test('écran de contrôle utilisable sur smartphone', async ({ page }) => {
  await login(page, 'checkin_agent');
  await expect(page.getByRole('heading', { name: 'Contrôle des entrées' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Démarrer la caméra' })).toBeVisible();
  await page.getByRole('tab', { name: 'Rechercher' }).click();
  await expect(page.getByLabel(/Nom, référence/)).toBeFocused();
  // Pas de débordement horizontal
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(1);
});
