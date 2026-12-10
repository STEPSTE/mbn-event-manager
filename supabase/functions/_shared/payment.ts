// Paiement sur place : le participant choisit seulement son mode de paiement ;
// un encadreur passe avec la liste des inscrits et encaisse devant lui.
// Les coordonnées éventuellement renseignées (numéro Wero, IBAN…) sont
// réservées aux encadreurs, qui les communiquent sur place : elles ne sont
// jamais affichées au public. Rien n'est inventé.
import type { PaymentInstructions, PaymentMethod } from './types.ts';

export const PAYMENT_METHOD_LABELS: Record<PaymentMethod, string> = {
  wero: 'Wero',
  paypal: 'PayPal',
  bank_transfer: 'Virement bancaire',
  cash: 'Espèces',
};

export interface InstructionLine {
  label: string;
  value: string;
  /** Valeur à copier en un clic (IBAN, numéro, adresse) */
  copyable?: boolean;
  /** Lien externe (PayPal.me) */
  href?: string;
}

const FIELDS: Record<PaymentMethod, Array<{ key: keyof PaymentInstructions; label: string; copyable?: boolean; link?: boolean }>> = {
  wero: [
    { key: 'beneficiary', label: 'Bénéficiaire' },
    { key: 'phone', label: 'Numéro Wero', copyable: true },
  ],
  paypal: [
    { key: 'email', label: 'Adresse PayPal', copyable: true },
    { key: 'link', label: 'Lien de paiement', link: true },
  ],
  bank_transfer: [
    { key: 'holder', label: 'Titulaire du compte' },
    { key: 'iban', label: 'IBAN', copyable: true },
    { key: 'bic', label: 'BIC', copyable: true },
    { key: 'bank_name', label: 'Banque' },
  ],
  cash: [
    { key: 'collector', label: 'Paiement remis à' },
    { key: 'location', label: 'Lieu' },
    { key: 'hours', label: 'Horaires' },
  ],
};

function isSafeHttpUrl(value: string): boolean {
  try {
    const u = new URL(value);
    return u.protocol === 'https:' || u.protocol === 'http:';
  } catch {
    return false;
  }
}

export function paymentInstructionLines(instr: PaymentInstructions | null | undefined): InstructionLine[] {
  if (!instr) return [];
  const method = (instr.method ?? (instr as { code?: PaymentMethod }).code) as PaymentMethod;
  const fields = FIELDS[method] ?? [];
  const lines: InstructionLine[] = [];
  for (const f of fields) {
    const raw = instr[f.key];
    const value = typeof raw === 'string' ? raw.trim() : '';
    if (!value) continue;
    if (f.link) {
      if (isSafeHttpUrl(value)) lines.push({ label: f.label, value, href: value });
      continue;
    }
    lines.push({ label: f.label, value, copyable: f.copyable });
  }
  return lines;
}

export function hasPaymentDetails(instr: PaymentInstructions | null | undefined): boolean {
  return paymentInstructionLines(instr).length > 0;
}

/** Rappel affiché sous les coordonnées : la référence doit accompagner le paiement. */
export function referenceReminder(method: PaymentMethod | undefined, reference: string): string {
  switch (method) {
    case 'cash':
      return `Présentez votre référence ${reference} lors du paiement en espèces.`;
    case 'bank_transfer':
      return `Indiquez impérativement la référence ${reference} dans le libellé du virement.`;
    default:
      return `Indiquez impérativement la référence ${reference} dans le message de votre paiement.`;
  }
}

/** Message commun : aucun paiement en ligne. */
export const ON_SITE_PAYMENT_MESSAGE =
  "Rien à payer en ligne. Un encadreur passe avec la liste des inscrits et encaisse le paiement devant vous ; votre billet arrive ensuite par e-mail.";

/** Ce que le participant prépare pour le passage de l'encadreur, selon le mode choisi. */
export function onSitePreparation(method: PaymentMethod | undefined, amount: string): string {
  switch (method) {
    case 'wero':
      return `Vous payez ${amount} par Wero devant l'encadreur, au moment de son passage. Il vous indique le numéro sur place.`;
    case 'paypal':
      return `Vous payez ${amount} par PayPal devant l'encadreur, au moment de son passage. Il vous indique l'adresse sur place.`;
    case 'bank_transfer':
      return `Vous faites le virement de ${amount} pendant le passage de l'encadreur. Il vous donne les coordonnées sur place.`;
    case 'cash':
      return `Préparez ${amount} en espèces pour le passage de l'encadreur. Un reçu vous est remis.`;
    default:
      return `Vous réglez ${amount} directement à l'encadreur lors de son passage.`;
  }
}
