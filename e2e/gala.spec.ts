import fs from 'node:fs';
import { expect, test } from './fixtures';
import { bookPublic, login, uniqueEmail } from './helpers';

test.describe.serial('parcours complet : réservation → paiement → billet → entrée', () => {
  let reference = '';
  let trackingHref = '';
  let ticketToken = '';

  test('un étudiant réserve un pass Solo sans choisir de siège', async ({ page }) => {
    await page.goto('/reserver');
    // Aucun sélecteur de siège, de table ou de salle n'est proposé au participant
    await expect(page.getByText(/choisir (votre|un) siège/i)).toHaveCount(0);
    ({ reference, trackingHref } = await bookPublic(page, { pass: 'Pass Solo', email: uniqueEmail('e2e.solo') }));
    await expect(page.getByRole('heading', { name: 'Réservation enregistrée' })).toBeVisible();
    await expect(page.getByText(/réservées temporairement/).first()).toBeVisible();
    // Paiement sur place : rien à payer en ligne, aucune coordonnée bancaire affichée
    await expect(page.getByText(/Rien à payer en ligne/).first()).toBeVisible();
    await expect(page.getByText(/FR76/)).toHaveCount(0);
  });

  test('sans QR code, le profil est demandé dans le formulaire', async ({ browser }) => {
    const ctx = await browser.newContext();
    const page = await ctx.newPage();
    await page.goto('/reserver');
    await expect(page.getByRole('radio', { name: 'Étudiant' })).toHaveCount(1);
    await ctx.close();
  });

  test('le suivi affiche la réservation en attente sans billet', async ({ page }) => {
    await page.goto(trackingHref);
    await expect(page.getByText(reference).first()).toBeVisible();
    await expect(page.getByRole('link', { name: /Afficher le billet/ })).toHaveCount(0);
    await expect(page.getByRole('heading', { name: /Préparez votre paiement/ })).toBeVisible();
    await expect(page.getByText(/justificatif/i)).toHaveCount(0);
  });

  test('l’encadreur encaisse sur place : billet émis', async ({ page }) => {
    await login(page, 'finance_manager');
    await page.goto('/admin/encaissement');
    await page.getByLabel('Rechercher un participant').fill(reference);
    const row = page.getByTestId('collection-row').filter({ hasText: reference });
    await expect(row).toHaveCount(1);
    await expect(row).toContainText('Virement bancaire');
    await row.getByRole('button', { name: 'Encaissé' }).click();
    await page.getByRole('button', { name: 'Valider l’encaissement' }).click();
    await expect(page.getByText('Paiement encaissé : billets envoyés.')).toBeVisible();
    await expect(page.getByTestId('collection-row').filter({ hasText: reference })).toHaveCount(0);
    await page.goto(`/admin/reservations?q=${reference}`);
    await page.getByText(reference).first().click();
    await expect(page.getByText('Confirmée').first()).toBeVisible();
  });

  test('le billet est disponible dans le suivi', async ({ page }) => {
    await page.goto(trackingHref);
    // Plan de salle personnel : la place attribuée est mise en évidence
    await expect(page.getByText('Votre place dans la salle').first()).toBeVisible();
    await expect(page.getByRole('img', { name: /Plan de la Salle \d{3}.*table .*place \d+/i }).first()).toBeVisible();
    const link = page.getByRole('link', { name: /Afficher le billet/ }).first();
    await expect(link).toBeVisible();
    ticketToken = decodeURIComponent((await link.getAttribute('href'))!.split('/billet/')[1]);
    await link.click();
    await expect(page.getByRole('img', { name: /QR code/i }).first()).toBeVisible();
  });

  test('les billets se téléchargent en PDF', async ({ page }) => {
    await page.goto(trackingHref);
    const [download] = await Promise.all([
      page.waitForEvent('download'),
      page.getByRole('button', { name: /Tout télécharger \(PDF\)/ }).click(),
    ]);
    expect(download.suggestedFilename()).toMatch(/^billets-GALA-[A-Z0-9]{6}\.pdf$/);
    const head = await new Promise<string>((resolve, reject) => {
      download.createReadStream().then((stream) => {
        stream.once('data', (chunk: Buffer) => { resolve(chunk.subarray(0, 5).toString('latin1')); stream.destroy(); });
        stream.once('error', reject);
      }, reject);
    });
    expect(head).toBe('%PDF-');
  });

  test('l’agent d’accueil valide l’entrée une seule fois', async ({ page }) => {
    await login(page, 'checkin_agent');
    await expect(page).toHaveURL(/\/admin\/controle/);
    await page.getByLabel('Code du billet').fill(`MBNT1.${ticketToken}`);
    await page.getByRole('button', { name: 'Vérifier' }).click();
    await expect(page.getByText('Entrée validée').first()).toBeVisible();
    // Le placement attribué est affiché en grand pour orienter la personne
    await expect(page.getByRole('alert').getByText(/Salle \d{3}/)).toBeVisible();
    await page.getByRole('button', { name: 'Contrôle suivant' }).click();
    await page.getByLabel('Code du billet').fill(ticketToken);
    await page.getByRole('button', { name: 'Vérifier' }).click();
    await expect(page.getByText('Billet déjà utilisé').first()).toBeVisible();
  });
});

test.describe('sécurité et droits', () => {
  test('un QR code inconnu est refusé', async ({ page }) => {
    await login(page, 'checkin_agent');
    await page.getByLabel('Code du billet').fill('MBNT1.inexistant-0000000000000000000');
    await page.getByRole('button', { name: 'Vérifier' }).click();
    await expect(page.getByText('Billet inconnu').first()).toBeVisible();
  });

  test('un observateur ne voit ni les paiements ni la gestion des utilisateurs', async ({ page }) => {
    await login(page, 'observer');
    await expect(page.getByRole('link', { name: 'Paiements' })).toHaveCount(0);
    await expect(page.getByRole('link', { name: 'Encaissement sur place' })).toHaveCount(0);
    await page.goto('/admin/utilisateurs');
    await expect(page.getByText(/accès refusé|pas l’autorisation|non autorisé/i).first()).toBeVisible();
  });

  test('un mauvais mot de passe est refusé sans révéler si le compte existe', async ({ page }) => {
    await page.goto('/admin/connexion');
    await page.getByLabel(/Adresse e-mail/).fill('inconnu@example.test');
    await page.getByLabel(/Mot de passe/).fill('mauvais-mot-de-passe-1');
    await page.getByRole('button', { name: 'Se connecter' }).click();
    await expect(page.getByText(/identifiants incorrects|e-mail ou mot de passe/i).first()).toBeVisible();
    await expect(page).toHaveURL(/\/admin\/connexion/);
  });

  test('l’agent d’accueil ne peut pas valider de paiement', async ({ page }) => {
    await login(page, 'checkin_agent');
    await page.goto('/admin/paiements');
    await expect(page.getByRole('button', { name: /^Valider$/ })).toHaveCount(0);
  });
});

test.describe('rapports', () => {
  test('le responsable financier exporte un rapport en CSV, Excel et PDF', async ({ page }) => {
    await login(page, 'finance_manager');
    await page.goto('/admin/rapports?rapport=financial');
    await expect(page.getByRole('heading', { name: /Rapport financier/ }).first()).toBeVisible();
    const signatures: Record<string, string> = { CSV: '', Excel: 'PK', PDF: '%PDF-' };
    for (const [label, magic] of Object.entries(signatures)) {
      const [download] = await Promise.all([
        page.waitForEvent('download'),
        page.getByRole('button', { name: label, exact: true }).click(),
      ]);
      const file = await download.path();
      const bytes = fs.readFileSync(file);
      expect(bytes.length, `${label} non vide`).toBeGreaterThan(100);
      if (magic) expect(bytes.subarray(0, magic.length).toString('latin1')).toBe(magic);
      else expect(bytes.toString('utf8')).toMatch(/;/);
    }
  });

  test('un agent d’accueil n’accède pas aux rapports', async ({ page }) => {
    await login(page, 'checkin_agent');
    await expect(page.getByRole('link', { name: 'Rapports' })).toHaveCount(0);
    await page.goto('/admin/rapports');
    await expect(page.getByText(/accès refusé|pas l’autorisation|non autorisé/i).first()).toBeVisible();
  });
});
