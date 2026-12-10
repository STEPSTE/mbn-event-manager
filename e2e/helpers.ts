import fs from 'node:fs';
import path from 'node:path';
import { expect, type Page } from '@playwright/test';

export type Role = 'super_admin' | 'ticketing_manager' | 'finance_manager' | 'placement_manager' | 'checkin_agent' | 'observer';

/** Identifiants des comptes de test créés par la pile locale (mots de passe aléatoires). */
export function credentials(role: Role): { email: string; password: string } {
  const file = process.env.E2E_CREDENTIALS ?? path.resolve('.local-stack/credentials.json');
  if (!fs.existsSync(file)) throw new Error(`Identifiants de test introuvables (${file}) : lancez « npm run local:stack ».`);
  return JSON.parse(fs.readFileSync(file, 'utf8'))[role];
}

export async function login(page: Page, role: Role): Promise<void> {
  const { email, password } = credentials(role);
  await page.goto('/admin/connexion');
  await page.getByLabel(/Adresse e-mail/).fill(email);
  await page.getByLabel(/Mot de passe/).fill(password);
  await page.getByRole('button', { name: 'Se connecter' }).click();
  await page.waitForURL(/\/admin\/(?!connexion)/);
}

export function uniqueEmail(prefix: string): string {
  return `${prefix}.${Date.now().toString(36)}${Math.random().toString(36).slice(2, 6)}@example.test`;
}

/** Réservation publique complète (3 étapes). Renvoie la référence et l'URL de suivi. */
export async function bookPublic(page: Page, opts: { pass: 'Pass Solo' | 'Pass Couple'; email: string; method?: string }) {
  // Lien du QR code « Étudiants » : le profil est connu, il n'est pas demandé.
  await page.goto('/reserver?profil=etudiant');
  await expect(page.getByTestId('booking-profile')).toContainText('Étudiant');
  await expect(page.getByRole('radio', { name: 'Étudiant' })).toHaveCount(0);
  await page.getByRole('radio', { name: new RegExp(opts.pass) }).check({ force: true });
  await page.getByRole('button', { name: 'Continuer' }).click();
  await page.getByLabel(/^Prénom/).first().fill('Camille');
  await page.getByLabel(/^Nom/).first().fill('Essai');
  await page.getByLabel('Adresse e-mail', { exact: false }).first().fill(opts.email);
  await page.getByLabel('Confirmation de l’adresse e-mail').fill(opts.email);
  await page.getByLabel('Téléphone').fill('+33 6 12 34 56 78');
  await page.getByLabel('École ou établissement').first().fill('MBN Business School');
  await page.getByLabel('Classe ou formation').first().fill('Bachelor 2');
  if (opts.pass === 'Pass Couple') {
    await page.getByLabel(/^Prénom/).nth(1).fill('Noé');
    await page.getByLabel(/^Nom/).nth(1).fill('Essai');
  }
  await page.getByRole('button', { name: 'Continuer' }).click();
  await page.getByRole('radio', { name: opts.method ?? 'Virement bancaire' }).check({ force: true });
  await page.getByLabel(/J’accepte les/).check();
  // Délai minimal anti-robot imposé par le serveur
  await page.waitForTimeout(3200);
  await page.getByRole('button', { name: 'Confirmer ma réservation' }).click();
  await page.waitForURL('**/reservation/confirmee');
  const reference = (await page.getByTestId('booking-reference').textContent())!.trim();
  expect(reference).toMatch(/^GALA-[A-Z0-9]{6}$/);
  const trackingHref = await page.locator(`main a[href^="/suivi/${reference}"]`).first().getAttribute('href');
  return { reference, trackingHref: trackingHref! };
}
