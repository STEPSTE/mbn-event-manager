import { describe, expect, it } from 'vitest';
import { PDFDocument } from 'pdf-lib';
import {
  buildVariables, htmlToText, renderEmail, renderTemplateString, shouldSkip, unknownPlaceholders,
} from '@shared/email-render.ts';
import { formatCents, formatDateTime, formatTime, placementLabel } from '@shared/format.ts';
import { paymentInstructionLines, hasPaymentDetails } from '@shared/payment.ts';
import { buildTicketsPdf, ticketQrPayload, toWinAnsi } from '@shared/ticket-pdf.ts';
import type { EmailContext, TicketDocument } from '@shared/types.ts';

const event = {
  name: 'Gala de Noël MBN',
  organization_name: 'MBN Global Education',
  starts_at: '2026-12-19T18:30:00Z',
  doors_open_at: '2026-12-19T18:00:00Z',
  timezone: 'Europe/Paris',
  venue_name: 'Lieu de test',
  address: '1 rue de Test, 75000 Paris',
  contact_email: 'contact@example.test',
  is_demo: true,
};

function context(overrides: Partial<EmailContext> = {}): EmailContext {
  return {
    job: {
      id: 'job-1', template_code: 'booking_confirmation', to_email: 'alice@example.test', to_name: 'Alice Martin',
      payload: { scope: 'booking' },
    },
    template: {
      subject: 'Votre réservation {{reference}} — {{event_name}}',
      body_html: '<h1>Merci {{first_name}} !</h1><p>Total : {{total}}</p>{{{participants_block}}}{{{payment_instructions_block}}}{{{tracking_button}}}{{{evil_block}}}',
      attach_tickets: false,
      is_active: true,
    },
    event,
    booking: {
      id: 'b-1', reference: 'GALA-ABC123', tracking_token: 'secret-token', status: 'pending', payment_status: 'unpaid',
      total_cents: 800, amount_paid_cents: 0, amount_due_cents: 800, currency: 'EUR', payment_method: 'wero',
      payment_method_label: 'Wero', pass_name: 'Pass Couple', category_label: 'Étudiant', seats_count: 2,
      expires_at: '2026-12-12T10:00:00Z',
    },
    participants: [
      { participant_id: 'p1', first_name: 'Alice', last_name: 'Martin', email: 'alice@example.test', position: 1, category_label: 'Étudiant' },
      { participant_id: 'p2', first_name: 'Bruno', last_name: '<script>x</script>', email: null, position: 2, category_label: 'Invité(e)' },
    ],
    payment_instructions: { method: 'wero', label: 'Wero', beneficiary: 'Association Test', phone: '+33 6 00 00 00 00', instructions: '' },
    tickets: [],
    ...overrides,
  };
}

describe('mise en forme', () => {
  it('formate les montants en euros', () => {
    expect(formatCents(800)).toBe('8,00 €');
    expect(formatCents(1000)).toBe('10,00 €');
  });
  it('formate les dates dans le fuseau de l’événement', () => {
    expect(formatTime('2026-12-19T18:30:00Z')).toBe('19 h 30');
    expect(formatDateTime('2026-12-19T18:30:00Z')).toBe('samedi 19 décembre 2026 à 19 h 30');
    expect(formatDateTime(null)).toBeNull();
  });
  it('construit le libellé de placement', () => {
    expect(placementLabel({ room_name: 'Salle 204', table_label: 'T03', seat_number: 5 })).toBe('Salle 204 · Table T03 · Place 5');
    expect(placementLabel({ room_name: null })).toBeNull();
  });
});

describe('instructions de paiement', () => {
  it("n'affiche que les coordonnées renseignées", () => {
    const lines = paymentInstructionLines({ method: 'bank_transfer', label: 'Virement', holder: 'Titulaire', iban: '', bic: 'BIC' });
    expect(lines.map((l) => l.label)).toEqual(['Titulaire du compte', 'BIC']);
  });
  it('refuse les liens non http(s)', () => {
    const lines = paymentInstructionLines({ method: 'paypal', label: 'PayPal', link: 'javascript:alert(1)', email: '' });
    expect(lines).toEqual([]);
    expect(hasPaymentDetails({ method: 'paypal', label: 'PayPal' })).toBe(false);
  });
});

describe('rendu des e-mails', () => {
  it('remplace les variables et échappe les valeurs', () => {
    const out = renderTemplateString('<p>{{first_name}}</p>{{{raw}}}', { first_name: '<b>Al</b>' }, { raw: '<i>x</i>' }, 'html');
    expect(out).toBe('<p>&lt;b&gt;Al&lt;/b&gt;</p>');
  });

  it('produit un e-mail complet avec lien de suivi et paiement sur place', () => {
    const email = renderEmail(context(), { siteUrl: 'https://gala.example.test/' });
    expect(email.subject).toBe('Votre réservation GALA-ABC123 — Gala de Noël MBN');
    expect(email.html).toContain('Merci Alice !');
    expect(email.html).toContain('8,00');
    expect(email.html).toContain('https://gala.example.test/suivi/GALA-ABC123#t=secret-token');
    expect(email.html).toContain('Paiement sur place · Wero · 8,00');
    expect(email.html).toContain('Rien à payer en ligne');
    // Les coordonnées restent réservées aux encadreurs
    expect(email.html).not.toContain('Association Test');
    expect(email.html).not.toContain('+33 6 00 00 00 00');
    expect(email.html).toContain('Message de démonstration');
    // Le nom piégé du second participant est échappé
    expect(email.html).not.toContain('<script>');
    expect(email.html).toContain('&lt;script&gt;');
    // Bloc inconnu ignoré
    expect(email.html).not.toContain('evil_block');
    expect(email.text).toContain('Merci Alice !');
    expect(email.text).not.toMatch(/<(p|h1|table|a)[ >]/);
  });

  it('explique quoi préparer selon le mode choisi', () => {
    const ctx = context({ payment_instructions: { method: 'cash', label: 'Espèces', instructions: 'Passages prévus le [DATE].' } });
    ctx.booking!.payment_method = 'cash';
    ctx.booking!.payment_method_label = 'Espèces';
    const email = renderEmail(ctx, { siteUrl: 'https://x.test' });
    expect(email.html).toContain('Préparez 8,00');
    expect(email.html).toContain('Passages prévus le [DATE].');
  });

  it('ne donne pas le lien de suivi au second participant', () => {
    const ctx = context();
    ctx.job!.payload = { scope: 'participant', participant_ids: ['p2'] };
    ctx.job!.to_email = 'bruno@example.test';
    const email = renderEmail(ctx, { siteUrl: 'https://x.test' });
    expect(email.html).not.toContain('secret-token');
  });

  it('remplace les champs manquants de l’événement par « à confirmer »', () => {
    const vars = buildVariables(context({ event: { name: 'Gala' } }));
    expect(vars.event_date).toBe('date à confirmer');
    expect(vars.venue).toBe('lieu à confirmer');
  });

  it('ignore les messages devenus sans objet', () => {
    const ctx = context();
    ctx.job!.template_code = 'payment_reminder';
    ctx.booking!.status = 'cancelled';
    expect(shouldSkip(ctx)?.skipped).toBe(true);
    const inactive = context({ template: { subject: 's', body_html: 'b', attach_tickets: false, is_active: false } });
    expect(shouldSkip(inactive)?.reason).toMatch(/désactivé/);
    expect(shouldSkip(context())).toBeNull();
  });

  it('signale un billet manquant comme une erreur', () => {
    const ctx = context();
    ctx.job!.template_code = 'payment_validated';
    ctx.booking!.status = 'confirmed';
    ctx.template!.attach_tickets = true;
    const decision = shouldSkip(ctx);
    expect(decision?.skipped).toBe(false);
  });

  it('détecte les champs inconnus', () => {
    expect(unknownPlaceholders('{{first_name}} {{prenom}} {{{tickets_block}}} {{{x}}}')).toEqual(['{{prenom}}', '{{{x}}}']);
  });

  it('convertit le HTML en texte lisible', () => {
    expect(htmlToText('<p>Bonjour&nbsp;<strong>Alice</strong></p><a href="https://a.test">Lien</a>')).toBe('Bonjour Alice\n\nLien : https://a.test');
  });
});

describe('billets PDF', () => {
  const ticket: TicketDocument = {
    token: 'tok_abcdefghijklmnopqrstuvwxyz012345',
    reference: 'TKT-ABCD1234',
    version: 2,
    status: 'active',
    booking_reference: 'GALA-ABC123',
    snapshot: {
      participant_name: 'Łukasz Nowak-Ødegård', category_label: 'Étudiant', pass_name: 'Pass Couple',
      room_name: 'Salle 204', table_label: 'T03', table_kind: 'round', seat_number: 5, seat_code: 'S204-T03-P05',
    },
    event,
  };

  it('préfixe le contenu du QR code', () => {
    expect(ticketQrPayload('abc')).toBe('MBNT1.abc');
  });

  it('translittère les caractères hors WinAnsi', () => {
    expect(toWinAnsi('Łukasz Ødegård 中')).toBe('Lukasz Ødegård ?');
  });

  it('génère un PDF valide, une page par billet', async () => {
    const bytes = await buildTicketsPdf([ticket, { ...ticket, reference: 'TKT-EFGH5678', status: 'revoked', token: null }], {
      siteUrl: 'https://gala.example.test',
    });
    expect(new TextDecoder().decode(bytes.slice(0, 5))).toBe('%PDF-');
    const doc = await PDFDocument.load(bytes);
    expect(doc.getPageCount()).toBe(2);
  });
});
